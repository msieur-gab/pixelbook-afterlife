#!/usr/bin/env bash
# eve-touchpad-setup.sh
#
# Adds Alt + press = right-click on a Google Pixelbook (eve) touchpad, the
# ChromeOS way (macOS uses Ctrl+click, but in browsers Ctrl+click already
# means "open in new tab" and Shift+click "open in new window"). Works
# everywhere: Brave, Files, the desktop — it lives below the desktop, at the
# input layer.
#
# Background:
#   The eve touchpad is a "clickpad": one big button, no separate right
#   button. Linux gives you right-click by pressing with TWO fingers, but has
#   no setting for "modifier + click". This builds a small C program
#   (eve-alt-click: kernel evdev + uinput only, no libraries) and runs it as
#   a background service. It turns a press made while Alt is held into a
#   right-click; everything else passes through untouched. Light taps are not
#   caught (Linux turns taps into clicks later, in software) — press the pad
#   down until it clicks.
#
#   GNOME is also switched to move windows with Super + drag (GNOME's own
#   default) instead of Alt + drag, because with Alt GNOME would answer
#   Alt + right-click with its window menu instead of the app's menu.
#
# Usage:
#   bash eve-touchpad-setup.sh              # install / update
#   bash eve-touchpad-setup.sh --uninstall  # remove completely
#
# No reboot or logout needed.

set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/eve-alt-click.c"
BIN="/usr/local/lib/eve/eve-alt-click"
UNIT="/etc/systemd/system/eve-alt-click.service"

remove_old_python_version() {
  # An earlier, Python-based Ctrl+click version (never shipped as default).
  if [[ -f /etc/systemd/system/eve-ctrl-click.service ]]; then
    sudo systemctl disable --now eve-ctrl-click.service 2>/dev/null || true
    sudo rm -f /etc/systemd/system/eve-ctrl-click.service
  fi
  sudo rm -f /usr/local/lib/eve/eve-ctrl-click.py
}

if [[ "${1:-}" == "--uninstall" ]]; then
  echo "==> Removing eve-alt-click"
  sudo systemctl disable --now eve-alt-click.service 2>/dev/null || true
  sudo rm -f "$UNIT" "$BIN"
  remove_old_python_version
  sudo rmdir /usr/local/lib/eve 2>/dev/null || true
  sudo systemctl daemon-reload
  gsettings reset org.gnome.desktop.wm.preferences mouse-button-modifier
  echo "    done — the touchpad is back to stock behaviour."
  exit 0
fi

# ---------- guardrails ----------

if ! grep -q "ACPI0C50:00 18D1:5028" /proc/bus/input/devices; then
  echo "Pixelbook touchpad (ACPI0C50:00 18D1:5028) not found — is this an eve?" >&2
  exit 1
fi
[[ -f "$SRC" ]] || { echo "Missing $SRC" >&2; exit 1; }

echo "==> eve touchpad setup: Alt + press = right-click"
echo

# ---------- 1. build ----------

echo "==> Step 1/4: building eve-alt-click"
if ! command -v gcc >/dev/null || [[ ! -f /usr/include/linux/uinput.h ]]; then
  sudo apt-get update -qq
  sudo apt-get install -y gcc libc6-dev
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
gcc -O2 -Wall -Wextra -o "$TMP/eve-alt-click" "$SRC"
sudo install -D -m 0755 "$TMP/eve-alt-click" "$BIN"
remove_old_python_version
echo "    installed $BIN"
echo

# ---------- 2. systemd service ----------

echo "==> Step 2/4: installing and starting eve-alt-click.service"
sudo tee "$UNIT" > /dev/null <<EOF
[Unit]
Description=eve: Alt + touchpad press = right-click
After=systemd-udevd.service
# If it keeps crashing, give up and leave the touchpad stock.
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
ExecStart=$BIN
# Restarts after suspend/resume re-creates the touchpad device.
Restart=on-failure
RestartSec=1
ProtectHome=yes
ProtectSystem=strict
PrivateTmp=yes
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable eve-alt-click.service >/dev/null
sudo systemctl restart eve-alt-click.service
sleep 1.5
echo

# ---------- 3. GNOME: move windows with Super, not Alt ----------

echo "==> Step 3/4: GNOME moves windows with Super + drag"
gsettings set org.gnome.desktop.wm.preferences mouse-button-modifier '<Super>'
echo

# ---------- 4. check ----------

echo "==> Step 4/4: checking"
if systemctl is-active --quiet eve-alt-click.service; then
  echo "==> Done. Hold Alt and press the touchpad down: the menu opens."
else
  echo "!! The service did not start. Log:" >&2
  sudo journalctl -u eve-alt-click.service -n 20 --no-pager >&2
  exit 1
fi
echo "    Log:      journalctl -u eve-alt-click -f"
echo "    Pause it: sudo systemctl stop eve-alt-click"
echo "    Remove:   bash $HERE/eve-touchpad-setup.sh --uninstall"
