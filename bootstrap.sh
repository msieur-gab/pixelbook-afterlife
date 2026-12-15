#!/usr/bin/env bash
# bootstrap.sh
#
# Run all eve setup scripts in the right order on a fresh Zorin/Ubuntu
# install. Each child script is idempotent, so this is safe to re-run.
# Continues on individual failures and reports a summary at the end.
#
# Usage:
#   bash ~/dev/eve/bootstrap.sh

set -uo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"

say()  { printf '\n\033[1;36m===> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31m[fail]\033[0m %s\n' "$*"; }

declare -A RESULT

run_step() {
  local label="$1" script="$2"
  if [[ ! -f "$HERE/$script" ]]; then
    RESULT[$label]="missing"
    fail "$script not found in $HERE — skipping"
    return
  fi
  say "$label  ($script)"
  if bash "$HERE/$script"; then
    RESULT[$label]="ok"
    ok "$label finished"
  else
    RESULT[$label]="failed"
    fail "$label exited non-zero — continuing with remaining steps"
  fi
}

run_step "Keyboard backlight"  keyboard/install-eve-kbd.sh
run_step "Screen brightness"   screen-brightness/eve-screen-brightness-setup.sh
run_step "Speakers"            speakers/eve-speakers-setup.sh
run_step "Performance tune-up" performance/eve-performance-tuneup.sh

say "Summary"
for k in "Keyboard backlight" "Screen brightness" "Speakers" "Performance tune-up"; do
  printf '  %-22s %s\n' "$k" "${RESULT[$k]:-skipped}"
done

cat <<'EOF'

Reboot now to apply GRUB / firmware / sysctl changes:
    sudo reboot

After reboot:
  - F5/F6 should control screen brightness; Alt+Up/Alt+Down the keyboard backlight
    (also on the login and lock screens).
  - Built-in speakers should produce sound.
  - The 3.5mm headphone jack does NOT work on this hardware (BIOS-level
    limitation — the codec is not exposed to the OS via ACPI). Use a USB-C
    audio adapter or Bluetooth audio for external sound.
  - To change the keyboard-light levels: edit /etc/default/eve-kbd
    (pairs of lux:percent, e.g. EVE_KBD_LEVELS="10:100 50:80"),
    then: eve-kbd-auto apply
EOF
