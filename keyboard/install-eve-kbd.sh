#!/usr/bin/env bash
# install-eve-kbd.sh
# Pixelbook (eve) keyboard backlight on Zorin / GNOME, done the GNOME way.
# Run as your normal user (it will sudo where needed):
#   bash install-eve-kbd.sh
#
# What it sets up:
#   * Alt+Up / Alt+Down are GNOME's own keyboard-light keys. GNOME handles
#     them on the login screen, the lock screen and the desktop, with its
#     on-screen level indicator.
#   * The light sensor picks the level at two moments: at boot, just before
#     the login screen appears, and each time the lid opens. Between those,
#     only you change it.
# Re-running is safe. It also removes the older eve-kbd-als setup.

set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user, not root — gsettings needs your session." >&2
  exit 1
fi

LED_DIR="/sys/class/leds/chromeos::kbd_backlight"
BIN="/usr/local/bin/eve-kbd-auto"
ENV_FILE="/etc/default/eve-kbd"
BOOT_UNIT="/etc/systemd/system/eve-kbd-boot.service"
USER_UNIT="/etc/systemd/user/eve-kbd-auto.service"
GDM_KEYS="/usr/share/gdm/dconf/95-eve-kbd"
MEDIA="org.gnome.settings-daemon.plugins.media-keys"
CUSTOM_BASE="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"

say()  { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }

# ---------- 1. Sanity ----------
say "Checking hardware"
if [[ ! -d $LED_DIR ]]; then
  echo "No $LED_DIR — this doesn't look like a Pixelbook eve. Aborting." >&2
  exit 1
fi
ok "Keyboard light found (max $(cat "$LED_DIR/max_brightness"))"

# ---------- 2. Remove the older setup (eve-kbd-als) ----------
# It wrote the light behind GNOME's back, so GNOME's keys and its top-bar
# toggle started from a stale level.
if systemctl list-unit-files eve-kbd-als.service >/dev/null 2>&1 \
   && [[ -f /etc/systemd/system/eve-kbd-als.service ]]; then
  say "Removing the older eve-kbd-als service"
  sudo systemctl disable --now eve-kbd-als.service || true
  sudo rm -f /etc/systemd/system/eve-kbd-als.service
  sudo systemctl daemon-reload
fi
sudo rm -f /usr/local/bin/eve-kbd-als-daemon.sh \
           /usr/local/bin/eve-keyboard-brightness.sh \
           /etc/udev/rules.d/99-eve-kbd-backlight.rules \
           /etc/tmpfiles.d/eve-kbd.conf
sudo rm -rf /run/eve-kbd

# Old custom shortcuts: GNOME runs custom shortcuts only on the desktop,
# never on the lock or login screen. GNOME's own keyboard-light keys replace them.
LIST="$(gsettings get $MEDIA custom-keybindings)"
for k in eve-kbd-up eve-kbd-down; do
  LIST="$(printf '%s' "$LIST" | sed -e "s|'$CUSTOM_BASE/$k/'||" -e 's/, *,/,/g' -e 's/\[, */[/' -e 's/, *\]/]/')"
  dconf reset -f "$CUSTOM_BASE/$k/"
done
[[ "$LIST" == "[]" ]] && LIST="@as []"
gsettings set $MEDIA custom-keybindings "$LIST"
ok "Older setup removed"

# ---------- 3. Levels ----------
say "Writing $ENV_FILE"
if [[ -f $ENV_FILE ]] && grep -q '^EVE_KBD_LEVELS=' "$ENV_FILE"; then
  ok "$ENV_FILE already has your levels (kept)"
else
  [[ -f $ENV_FILE ]] && sudo mv "$ENV_FILE" "$ENV_FILE.old"
  sudo tee "$ENV_FILE" >/dev/null <<'ENVF'
# Keyboard-light level chosen from the light sensor, at boot and at each lid-open.
# Pairs of  lux:percent, from dark to bright. The first pair whose lux the
# room is below wins; brighter than the last pair means off (0).
# The sensor reads low: about 20-40 in a dim room, 75-85 in daylight.
# Check what it reads now:   eve-kbd-auto lux
# Try a change at once:      eve-kbd-auto apply
EVE_KBD_LEVELS="10:100 50:80"
ENVF
  ok "Wrote default levels"
fi

# ---------- 4. The script ----------
say "Installing $BIN"
sudo tee "$BIN" >/dev/null <<'SCRIPT'
#!/usr/bin/env bash
# eve-kbd-auto — sets the Pixelbook keyboard light from the light sensor.
#   eve-kbd-auto lux      print what the sensor reads
#   eve-kbd-auto level    print the level the levels in /etc/default/eve-kbd give
#   eve-kbd-auto apply    set that level now, through GNOME
#   eve-kbd-auto boot     (root, before the login screen) write it to the light
#   eve-kbd-auto watch    (your session) set it each time the lid opens
set -uo pipefail
LED="/sys/class/leds/chromeos::kbd_backlight/brightness"
EVE_KBD_LEVELS="10:100 50:80"
[[ -r /etc/default/eve-kbd ]] && . /etc/default/eve-kbd

sensor() {
  local f
  for f in /sys/bus/iio/devices/iio:device*/name; do
    [[ "$(cat "$f" 2>/dev/null)" == cros-ec-light ]] && { echo "${f%/name}/in_illuminance_input"; return 0; }
  done
  return 1
}

# Median of 5 readings: the sensor jumps by +-30% from one second to the next.
lux() {
  local s v i vals=()
  s="$(sensor)" || return 1
  for i in 1 2 3 4 5; do
    v="$(cat "$s" 2>/dev/null)" || return 1
    vals+=("${v%%.*}")
    sleep 0.2
  done
  printf '%s\n' "${vals[@]}" | sort -n | sed -n 3p
}

level() {
  local l pair
  l="$(lux)" || return 1
  for pair in $EVE_KBD_LEVELS; do
    (( l < ${pair%%:*} )) && { echo "${pair#*:}"; return 0; }
  done
  echo 0
}

gsd() {
  gdbus call --session --dest org.gnome.SettingsDaemon.Power \
    --object-path /org/gnome/SettingsDaemon/Power "$@" >/dev/null 2>&1
}

# Set through GNOME so its keys and top-bar toggle start from the true level.
# GNOME skips a set when it believes the light is already there, so if the
# light disagrees afterwards, nudge it one step off and back.
apply() {
  local t
  t="$(level)" || { echo "light sensor not found" >&2; return 1; }
  set_kbd() { gsd --method org.freedesktop.DBus.Properties.Set \
                org.gnome.SettingsDaemon.Power.Keyboard Brightness "<int32 $1>"; }
  set_kbd "$t" || { echo "GNOME's power service is not answering" >&2; return 1; }
  if [[ "$(cat "$LED")" != "$t" ]]; then
    set_kbd $(( t > 0 ? t - 1 : 1 )); set_kbd "$t"
  fi
  echo "keyboard light: $t% (sensor $(lux) lux)"
}

case "${1:-}" in
  lux)   lux ;;
  level) level ;;
  apply) apply ;;
  boot)
    # GNOME is not running yet, so writing the light directly is safe here.
    for _ in $(seq 25); do sensor >/dev/null && break; sleep 0.2; done
    t="$(level)" || { echo "light sensor not found; leaving the light as it is"; exit 0; }
    echo "$t" > "$LED" && echo "keyboard light: $t% at boot"
    ;;
  watch)
    # Sleeps until logind reports the end of a suspend (the lid opened).
    gdbus monitor --system --dest org.freedesktop.login1 \
        --object-path /org/freedesktop/login1 |
    while read -r line; do
      [[ "$line" == *"PrepareForSleep (false,)"* ]] || continue
      sleep 1   # let the sensor wake up
      apply
    done
    ;;
  *) sed -n '2,7p' "$0" | sed 's/^# \?//'; exit 2 ;;
esac
SCRIPT
sudo chmod 0755 "$BIN"
ok "Installed $BIN"

# ---------- 5. Boot: level set before the login screen ----------
say "Installing the boot step ($BOOT_UNIT)"
sudo tee "$BOOT_UNIT" >/dev/null <<UNIT
[Unit]
Description=Pixelbook eve keyboard light from the light sensor, before the login screen
After=systemd-backlight@leds:chromeos::kbd_backlight.service
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=$BIN boot

[Install]
WantedBy=graphical.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable eve-kbd-boot.service
ok "Boot step enabled"

# ---------- 6. Lid-open: level set in your session ----------
say "Installing the lid-open step ($USER_UNIT)"
sudo tee "$USER_UNIT" >/dev/null <<UNIT
[Unit]
Description=Pixelbook eve keyboard light from the light sensor, at each lid-open
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=$BIN watch
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical-session.target
UNIT
systemctl --user daemon-reload
systemctl --user enable eve-kbd-auto.service
if systemctl --user is-active -q graphical-session.target; then
  systemctl --user restart eve-kbd-auto.service
fi
ok "Lid-open step enabled"

# ---------- 7. Keys: GNOME's keyboard-light keys on Alt+Up / Alt+Down ----------
say "Binding Alt+Up / Alt+Down to GNOME's keyboard-light keys"
gsettings set $MEDIA keyboard-brightness-up   "['<Alt>Up']"
gsettings set $MEDIA keyboard-brightness-down "['<Alt>Down']"
ok "Desktop and lock screen"

# GDM compiles every file in /usr/share/gdm/dconf/ into the login screen's
# settings each time it starts.
sudo tee "$GDM_KEYS" >/dev/null <<'GDM'
# Pixelbook eve: keyboard-light keys on the login screen (eve/keyboard).
[org/gnome/settings-daemon/plugins/media-keys]
keyboard-brightness-up=['<Alt>Up']
keyboard-brightness-down=['<Alt>Down']
GDM
sudo /usr/share/gdm/generate-config
ok "Login screen"

# ---------- 8. Try it ----------
say "Setting the level from the room light now"
"$BIN" apply || warn "Could not set it now; it will be set at the next lid-open."

cat <<EOF

Done.

  Alt+Up / Alt+Down        brighter / dimmer (login screen, lock screen, desktop)
  eve-kbd-auto lux         what the light sensor reads
  eve-kbd-auto apply       set the level from the room light now
  sudo nano $ENV_FILE      change the levels
EOF
