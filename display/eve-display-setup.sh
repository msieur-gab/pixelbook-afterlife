#!/usr/bin/env bash
# eve-display-setup.sh
#
# One-shot installer for sane display options on a Google Pixelbook (eve)
# running Zorin OS / Ubuntu / any GNOME-on-Wayland distro.
#
# Why this exists:
#   The eve's eDP-1 panel is 2400x1600 native — a 3:2 aspect ratio. GNOME's
#   Display settings under Wayland only lists the modes the DRM driver
#   advertises, so the dropdown ends up dominated by 4:3 and 16:10 options
#   and leaves you with essentially no 3:2 choices below native.
#
#   Custom `xrandr --newmode` entries do NOT help under Wayland — mutter
#   ignores them (they apply only to legacy Xwayland clients). The clean
#   fix is to enable mutter's fractional-scaling experimental flag. Once
#   on, Settings → Displays exposes 100/125/150/175/200% scale buttons,
#   and because the panel itself is 3:2 every resulting *logical*
#   resolution stays 3:2:
#
#       100%  →  2400x1600
#       125%  →  1920x1280
#       150%  →  1600x1067
#       175%  →  ~1371x914
#       200%  →  1200x800
#
# What it does:
#   1. Adds 'scale-monitor-framebuffer' to org.gnome.mutter experimental-features
#      (additive — does not clobber other flags like variable-refresh-rate).
#   2. Optionally adds 'xwayland-native-scaling' so legacy X11 apps render
#      at the fractional scale instead of being upscaled (sharper text).
#
# Usage:
#   chmod +x eve-display-setup.sh
#   ./eve-display-setup.sh
#
# No reboot required — open Settings → Displays and the Scale row appears.

set -euo pipefail

# ---------- guardrails ----------

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will not need sudo), not as root." >&2
  exit 1
fi

if ! command -v gsettings >/dev/null; then
  echo "gsettings not found — this script targets GNOME-based distros." >&2
  exit 1
fi

if [[ "${XDG_SESSION_TYPE:-}" != "wayland" ]]; then
  echo "WARNING: session type is '${XDG_SESSION_TYPE:-unknown}', not wayland." >&2
  echo "         The fractional-scaling flag only takes effect under GNOME Wayland." >&2
  echo "         Continuing anyway — the gsettings change is harmless on X11." >&2
  echo
fi

REAL_USER="$USER"

echo "==> eve display setup for user: $REAL_USER"
echo

# ---------- helper: add a flag to mutter experimental-features ----------
#
# experimental-features is an array of strings (GVariant 'as'). We want to add
# our flag without clobbering anything the user (or another eve script) has
# already enabled.

add_mutter_flag() {
  local flag="$1"
  local key="org.gnome.mutter"
  local prop="experimental-features"

  local current
  current="$(gsettings get "$key" "$prop" 2>/dev/null || echo "@as []")"

  case "$current" in
    *"'$flag'"*)
      echo "    '$flag' already enabled"
      return 0
      ;;
    "@as []"|"[]")
      gsettings set "$key" "$prop" "['$flag']"
      ;;
    *)
      # Strip trailing ']' and append our flag, preserving the rest.
      local merged
      merged="$(echo "$current" | sed "s|]$|, '$flag']|")"
      gsettings set "$key" "$prop" "$merged"
      ;;
  esac

  # Verify
  local after
  after="$(gsettings get "$key" "$prop")"
  if [[ "$after" == *"'$flag'"* ]]; then
    echo "    '$flag' enabled"
  else
    echo "    WARNING: failed to enable '$flag' (got: $after)" >&2
    return 1
  fi
}

# ---------- 1. enable fractional scaling ----------

echo "==> Step 1/2: enabling fractional scaling (scale-monitor-framebuffer)"
add_mutter_flag "scale-monitor-framebuffer"
echo

# ---------- 2. enable Xwayland native scaling ----------
#
# Without this, legacy X11 apps render at 1x and mutter upscales the result,
# producing fuzzy text at fractional scale factors. With it, Xwayland tells
# the app the real scale and the app renders at native resolution.

echo "==> Step 2/2: enabling Xwayland native scaling (sharper X11 apps)"
add_mutter_flag "xwayland-native-scaling"
echo

# ---------- done ----------

cat <<'EOF'
==> Done.

Open Settings → Displays. You should now see a "Scale" row with buttons:
    100% / 125% / 150% / 175% / 200%

On the eve's 2400x1600 panel these map to (3:2 logical resolutions):
    100%  →  2400x1600
    125%  →  1920x1280
    150%  →  1600x1067   ← closest to a "1440-ish" width
    175%  →  ~1371x914
    200%  →  1200x800

The setting is stored in dconf (~/.config/dconf/user) and persists across
reboots, package upgrades, and GNOME restarts.

Verify with:
    gsettings get org.gnome.mutter experimental-features

To revert (back to integer-only scaling, native-res only):
    gsettings reset org.gnome.mutter experimental-features
EOF
