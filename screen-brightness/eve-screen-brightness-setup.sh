#!/usr/bin/env bash
# eve-screen-brightness-setup.sh
#
# One-shot installer for screen brightness control on a Google Pixelbook (eve)
# running Zorin OS / Ubuntu / any GNOME-based distro.
#
# What it does:
#   1. Adds i915.enable_dpcd_backlight=1 to GRUB so the panel actually responds
#      to backlight writes (the eve panel is DPCD-controlled).
#   2. Disables GNOME's ALS-driven auto screen brightness, which oscillates
#      against DPCD on the eve.
#   3. Installs brightnessctl for non-root brightness control.
#   4. Adds the user to the 'video' group.
#   5. Makes F5 / F6 GNOME's own screen-brightness keys (5% steps), so they
#      work on the login screen, the lock screen and the desktop.
#
# Usage:
#   chmod +x eve-screen-brightness-setup.sh
#   ./eve-screen-brightness-setup.sh
#
# Reboot required at the end for the GRUB change to take effect.

set -euo pipefail

# ---------- guardrails ----------

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

if ! command -v gsettings >/dev/null; then
  echo "gsettings not found — this script targets GNOME-based distros." >&2
  exit 1
fi

REAL_USER="$USER"

echo "==> eve screen brightness setup for user: $REAL_USER"
echo

# ---------- 1. GRUB: enable DPCD backlight ----------

GRUB_FILE="/etc/default/grub"
GRUB_FLAG="i915.enable_dpcd_backlight=1"

echo "==> Step 1/5: configuring GRUB ($GRUB_FLAG)"

if grep -q "$GRUB_FLAG" "$GRUB_FILE"; then
  echo "    already present, skipping"
else
  # back up first
  sudo cp "$GRUB_FILE" "${GRUB_FILE}.bak.$(date +%s)"

  # remove any existing acpi_backlight=* and i915.enable_dpcd_backlight=* tokens,
  # then append the one we want
  sudo sed -i -E '
    s/[[:space:]]*acpi_backlight=[^"[:space:]]*//g;
    s/[[:space:]]*i915\.enable_dpcd_backlight=[^"[:space:]]*//g;
    s/(GRUB_CMDLINE_LINUX_DEFAULT="[^"]*)"/\1 '"$GRUB_FLAG"'"/
  ' "$GRUB_FILE"

  sudo update-grub
  echo "    GRUB updated"
fi
echo

# ---------- 2. GNOME: disable ambient auto-brightness ----------

echo "==> Step 2/5: disabling GNOME ambient auto-brightness"
gsettings set org.gnome.settings-daemon.plugins.power ambient-enabled false
result=$(gsettings get org.gnome.settings-daemon.plugins.power ambient-enabled)
if [[ "$result" != "false" ]]; then
  echo "    WARNING: ambient-enabled is still $result — investigate dconf locks" >&2
else
  echo "    ambient-enabled = false"
fi
echo

# ---------- 3. install brightnessctl ----------

echo "==> Step 3/5: installing brightnessctl"
if command -v brightnessctl >/dev/null; then
  echo "    already installed"
else
  sudo apt-get update -qq
  sudo apt-get install -y brightnessctl
fi
echo

# ---------- 4. ensure user in video group ----------

echo "==> Step 4/5: ensuring '$REAL_USER' is in the 'video' group"
if id -nG "$REAL_USER" | tr ' ' '\n' | grep -qx video; then
  echo "    already a member"
else
  sudo usermod -aG video "$REAL_USER"
  echo "    added — you must log out and back in for this to take effect"
fi
echo

# ---------- 5. bind F5 / F6 to brightness ----------

echo "==> Step 5/5: binding F5 / F6 to screen brightness"

BASE="org.gnome.settings-daemon.plugins.media-keys"
CUSTOM_BASE="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"

# F5 / F6 are GNOME's own screen-brightness keys. GNOME runs them on the login
# screen, the lock screen and the desktop, with its on-screen level indicator.
# (Older versions of this script used custom shortcuts calling brightnessctl;
# GNOME runs custom shortcuts only on the desktop, never on the lock or login
# screen. Those are removed here.)
LIST="$(gsettings get $BASE custom-keybindings)"
for k in eve-screen-up eve-screen-down; do
  LIST="$(printf '%s' "$LIST" | sed -e "s|'$CUSTOM_BASE/$k/'||" -e 's/, *,/,/g' -e 's/\[, */[/' -e 's/, *\]/]/')"
  dconf reset -f "$CUSTOM_BASE/$k/"
done
[[ "$LIST" == "[]" ]] && LIST="@as []"
gsettings set $BASE custom-keybindings "$LIST"

gsettings set $BASE screen-brightness-down "['F5']"
gsettings set $BASE screen-brightness-up   "['F6']"

# Login screen: GDM compiles every file in /usr/share/gdm/dconf/ into its
# settings each time it starts.
if [[ -x /usr/share/gdm/generate-config ]]; then
  sudo tee /usr/share/gdm/dconf/95-eve-screen >/dev/null <<'GDM'
# Pixelbook eve: screen-brightness keys on the login screen (eve/screen-brightness).
[org/gnome/settings-daemon/plugins/media-keys]
screen-brightness-down=['F5']
screen-brightness-up=['F6']
GDM
  sudo /usr/share/gdm/generate-config
fi

echo "    F5 → dimmer, F6 → brighter (login screen, lock screen, desktop)"
echo

# ---------- done ----------

cat <<'EOF'
==> Done.

Reboot now so the GRUB change takes effect:

    sudo reboot

After reboot:
  - The screen should respond to brightness changes.
  - Press F5 (or the dedicated brightness-down key on the eve top row,
    which emits F5) to dim the screen 5%.
  - Press F6 to brighten 5%.
  - GNOME's ALS-driven auto adjustment is off — manual control only.

Caveat: F5 and F6 are now grabbed globally by GNOME, so apps that use
F5 (e.g. browser refresh) will not receive that key. If this is a
problem, edit the bindings to add a modifier (e.g. <Super>F5).

Verify with:
    brightnessctl -d intel_backlight g
    brightnessctl -d intel_backlight set 50%
EOF
