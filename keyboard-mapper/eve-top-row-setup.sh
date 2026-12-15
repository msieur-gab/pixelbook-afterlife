#!/usr/bin/env bash
# eve-top-row-setup.sh
#
# Makes the Pixelbook (eve) top row and Assistant key do what is printed on
# them, with no program running: one kernel key file (udev hwdb) plus GNOME
# settings.
#
#   Esc        Escape                       (unchanged)
#   ←          Back                         kernel key file
#   ⟳          Refresh; Ctrl+Shift+⟳ rotates the screen
#   ⛶          Screenshot tool              GNOME
#   ▭❙         Overview (all desks)         GNOME
#   ○ ☀        Screen brightness            ../screen-brightness/
#   ▶❙❙ 🔇 🔉 🔊 Play/pause, mute, volume     GNOME (also on the login screen)
#   ☰          Settings                     built in: the key sends F13, which
#                                           Linux reads as the "Tools" key
#   Assistant  "Launch 1", free for a shortcut   kernel key file
#
# The top row sends F1-F10; this keyboard has no Fn key, so the F1 and F2
# functions (help, rename in Files) are given up for Back and Refresh.
#
# Usage:
#   bash eve-top-row-setup.sh              # install / update
#   bash eve-top-row-setup.sh --uninstall  # back to plain F-keys
#
# No reboot or logout needed.

set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

HWDB="/etc/udev/hwdb.d/61-eve-keyboard.hwdb"
GDM_KEYS="/usr/share/gdm/dconf/95-eve-top-row"
MEDIA="org.gnome.settings-daemon.plugins.media-keys"
SHELL_KEYS="org.gnome.shell.keybindings"
MUTTER_KEYS="org.gnome.mutter.keybindings"

reload_keyboard() {
  sudo systemd-hwdb update
  local d
  for d in /sys/class/input/event*; do
    [[ "$(cat "$d/device/name" 2>/dev/null)" == "AT Translated Set 2 keyboard" ]] &&
      sudo udevadm trigger --action=change "$d"
  done
  sudo udevadm settle
}

if [[ "${1:-}" == "--uninstall" ]]; then
  echo "==> Removing the top-row setup"
  sudo rm -f "$HWDB" "$GDM_KEYS"
  reload_keyboard
  [[ -x /usr/share/gdm/generate-config ]] && sudo /usr/share/gdm/generate-config
  gsettings reset $SHELL_KEYS show-screenshot-ui
  gsettings reset $SHELL_KEYS toggle-overview
  gsettings reset $MUTTER_KEYS rotate-monitor
  for k in play volume-mute volume-down volume-up; do gsettings reset $MEDIA $k; done
  echo "    done — the top row sends plain F1-F10 again."
  exit 0
fi

# ---------- guardrails ----------

if [[ "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)" != "Google" ||
      "$(cat /sys/class/dmi/id/product_name 2>/dev/null)" != "Eve" ]]; then
  echo "This is not a Google Pixelbook (eve). Aborting." >&2
  exit 1
fi

echo "==> eve top row: what you see on the key is what you get"
echo

# ---------- 1. kernel key file ----------

echo "==> Step 1/3: kernel key file ($HWDB)"
sudo tee "$HWDB" >/dev/null <<'EOF'
# Pixelbook (eve): keys that need a different key code than the one the
# keyboard sends (eve/keyboard-mapper). The rest of the top row stays F-keys,
# bound in GNOME.
evdev:atkbd:dmi:*:svnGoogle:pnEve:*
 KEYBOARD_KEY_3b=back
 KEYBOARD_KEY_3c=refresh
# Assistant key (four dots, between left Ctrl and Alt): unknown to the kernel
# by default; give it a free key for a shortcut to use.
 KEYBOARD_KEY_d8=prog1
EOF
reload_keyboard
echo "    ← = Back, ⟳ = Refresh, Assistant = Launch 1"
echo

# ---------- 2. GNOME shortcuts ----------

echo "==> Step 2/3: GNOME shortcuts"
gsettings set $SHELL_KEYS show-screenshot-ui "['Print', 'F3']"
gsettings set $SHELL_KEYS toggle-overview    "['F4']"
gsettings set $MUTTER_KEYS rotate-monitor    "['XF86RotateWindows', '<Control><Shift>XF86Reload']"
gsettings set $MEDIA play        "['F7']"
gsettings set $MEDIA volume-mute "['F8']"
gsettings set $MEDIA volume-down "['F9']"
gsettings set $MEDIA volume-up   "['F10']"
echo "    ⛶ screenshot, ▭❙ overview, Ctrl+Shift+⟳ rotate, F7-F10 media"
echo

# ---------- 3. login screen ----------

echo "==> Step 3/3: media keys on the login screen"
if [[ -x /usr/share/gdm/generate-config ]]; then
  # GDM compiles every file in /usr/share/gdm/dconf/ into the login screen's
  # settings each time it starts.
  sudo tee "$GDM_KEYS" >/dev/null <<'GDM'
# Pixelbook eve: media keys on the login screen (eve/keyboard-mapper).
[org/gnome/settings-daemon/plugins/media-keys]
play=['F7']
volume-mute=['F8']
volume-down=['F9']
volume-up=['F10']
GDM
  sudo /usr/share/gdm/generate-config
  echo "    done (takes effect the next time the login screen starts)"
else
  echo "    skipped: this system's login screen is not GDM on Debian/Ubuntu"
fi
echo

cat <<'EOF'
==> Done. Try ← and ⟳ in your browser, ▭❙ for the overview, Ctrl+Shift+⟳ to rotate.
    Screen brightness keys (○ ☀): run ../screen-brightness/ if not done yet.
    Undo: bash eve-top-row-setup.sh --uninstall
EOF
