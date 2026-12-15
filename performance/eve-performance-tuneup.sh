#!/usr/bin/env bash
# eve-performance-tuneup.sh
#
# Performance tune-up for a Google Pixelbook (eve) running Zorin / Ubuntu 24.04.
# Targets the i5-7Y57 + 8 GB + eMMC profile: fanless dual-core, slow storage,
# modest RAM. The goal is to remove idle background work and add memory
# compression so the browser + a couple of editors don't push the box into swap.
#
# What it does:
#   1. Installs systemd-zram-generator and configures a 4 GB zstd zram swap
#      at higher priority than the disk swap.
#   2. Tunes vm sysctls for a zram-backed system (high swappiness, low
#      vfs_cache_pressure, page-cluster=0).
#   3. Purges snapd if no snaps are installed (snapd ships ~7 services and
#      timers even when you have nothing installed).
#   4. Disables the GNOME tracker file indexer (autostart override + masks
#      the user systemd units, both old and new naming).
#   5. Disables gnome-software autostart, whoopsie crash reporter, apport.
#
# Usage:
#   bash eve-performance-tuneup.sh
#
# Idempotent. Safe to re-run.
#
# Note: this script does NOT fix the keyboard backlight, screen brightness,
# or speakers. Those have their own scripts in this directory.

set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

say()  { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }
skip() { printf '\033[1;90m[--]\033[0m %s\n' "$*"; }

# ---------- 1. zram ----------

say "Step 1/5: zram (compressed in-memory swap)"

if dpkg -s systemd-zram-generator >/dev/null 2>&1; then
  skip "systemd-zram-generator already installed"
else
  sudo apt-get update -qq
  sudo apt-get install -y systemd-zram-generator
  ok "installed systemd-zram-generator"
fi

ZRAM_CONF="/etc/systemd/zram-generator.conf"
ZRAM_CONTENT='[zram0]
zram-size = min(ram / 2, 4096)
compression-algorithm = zstd
swap-priority = 100'

if [[ -f "$ZRAM_CONF" ]] && diff -q <(printf '%s\n' "$ZRAM_CONTENT") "$ZRAM_CONF" >/dev/null 2>&1; then
  skip "$ZRAM_CONF already up to date"
else
  printf '%s\n' "$ZRAM_CONTENT" | sudo tee "$ZRAM_CONF" >/dev/null
  ok "wrote $ZRAM_CONF"
fi

sudo systemctl daemon-reload
# the generator creates /dev/zram0.swap on demand; either form below works.
if ! sudo systemctl start /dev/zram0 2>/dev/null && ! sudo systemctl start dev-zram0.swap 2>/dev/null; then
  warn "could not start zram now — will activate on next boot"
fi

if swapon --show 2>/dev/null | grep -q zram; then
  ok "zram active:"
  swapon --show | sed 's/^/    /'
else
  warn "zram not active yet — reboot to apply"
fi

# ---------- 2. sysctl tuning ----------

say "Step 2/5: vm sysctl tuning for zram"

SYSCTL_CONF="/etc/sysctl.d/99-eve-performance.conf"
SYSCTL_CONTENT='# Tuning for Pixelbook eve: zram-backed swap on eMMC.
# Installed by ~/dev/eve/eve-performance-tuneup.sh.

# With zram, swap is fast in-memory compression — encourage swapping there
# so we keep more uncompressed RAM free for hot pages.
vm.swappiness = 180

# Reading from eMMC is expensive; keep the dentry/inode cache hotter.
vm.vfs_cache_pressure = 50

# zram performs best swapping single pages, not 2^N clusters.
vm.page-cluster = 0'

if [[ -f "$SYSCTL_CONF" ]] && diff -q <(printf '%s\n' "$SYSCTL_CONTENT") "$SYSCTL_CONF" >/dev/null 2>&1; then
  skip "$SYSCTL_CONF already up to date"
else
  printf '%s\n' "$SYSCTL_CONTENT" | sudo tee "$SYSCTL_CONF" >/dev/null
  sudo sysctl --system >/dev/null
  ok "wrote and applied $SYSCTL_CONF"
fi

# ---------- 3. snapd ----------

say "Step 3/5: snapd"

if ! command -v snap >/dev/null 2>&1 && ! dpkg -s snapd >/dev/null 2>&1; then
  skip "snapd not installed"
else
  installed_snaps=$(snap list 2>/dev/null | tail -n +2 | wc -l)
  if (( installed_snaps > 0 )); then
    warn "snapd has $installed_snaps installed snap(s) — refusing to purge"
    snap list 2>/dev/null | sed 's/^/    /'
    warn "remove the snaps yourself with 'sudo snap remove <name>' if you want this script to clean up snapd next run"
  else
    sudo systemctl stop snapd.service snapd.socket 2>/dev/null || true
    sudo apt-get purge -y snapd
    sudo apt-get autoremove -y --purge
    sudo rm -rf /var/snap /var/lib/snapd /var/cache/snapd "$HOME/snap"
    ok "snapd purged and leftover dirs removed"
  fi
fi

# ---------- 4. tracker (GNOME file indexer) ----------

say "Step 4/5: disable tracker file indexer"

mkdir -p "$HOME/.config/autostart"

# Cover both old (tracker3-*) and new (localsearch-*) naming used across
# Ubuntu/Zorin versions.
TRACKER_DESKTOPS=(
  tracker-miner-fs-3
  tracker-miner-rss-3
  tracker-extract-3
  localsearch-3
)

for d in "${TRACKER_DESKTOPS[@]}"; do
  src="/etc/xdg/autostart/${d}.desktop"
  dst="$HOME/.config/autostart/${d}.desktop"
  [[ -f "$src" ]] || continue
  if [[ -f "$dst" ]] && grep -q '^Hidden=true' "$dst"; then
    skip "$d autostart already disabled"
  else
    cp "$src" "$dst"
    printf '\nHidden=true\nX-GNOME-Autostart-enabled=false\n' >> "$dst"
    ok "$d autostart disabled (user override)"
  fi
done

# Mask the user systemd units too, in case GNOME starts them via the bus.
TRACKER_UNITS=(
  tracker-extract-3.service
  tracker-miner-fs-3.service
  tracker-miner-fs-control-3.service
  tracker-miner-rss-3.service
  tracker-writeback-3.service
  localsearch-3.service
)
for u in "${TRACKER_UNITS[@]}"; do
  if systemctl --user list-unit-files "$u" >/dev/null 2>&1 \
     && systemctl --user list-unit-files "$u" 2>/dev/null | grep -q "$u"; then
    systemctl --user mask "$u" >/dev/null 2>&1 || true
  fi
done
# kill anything currently running
pkill -f 'tracker-miner|tracker-extract|localsearch' 2>/dev/null || true
ok "tracker user units masked and live processes killed"

# ---------- 5. misc autostart + crash reporters ----------

say "Step 5/5: disable gnome-software autostart, whoopsie, apport"

# gnome-software autostart override
gss_src="/etc/xdg/autostart/org.gnome.Software.desktop"
gss_dst="$HOME/.config/autostart/org.gnome.Software.desktop"
if [[ -f "$gss_src" ]]; then
  if [[ -f "$gss_dst" ]] && grep -q '^Hidden=true' "$gss_dst"; then
    skip "gnome-software autostart already disabled"
  else
    cp "$gss_src" "$gss_dst"
    printf '\nHidden=true\nX-GNOME-Autostart-enabled=false\n' >> "$gss_dst"
    ok "gnome-software autostart disabled (you can still launch it manually)"
  fi
fi

# whoopsie
if dpkg -s whoopsie >/dev/null 2>&1; then
  if systemctl is-enabled whoopsie.service >/dev/null 2>&1; then
    sudo systemctl disable --now whoopsie.service whoopsie.path 2>/dev/null || true
    ok "whoopsie disabled"
  else
    skip "whoopsie already disabled"
  fi
else
  skip "whoopsie not installed"
fi

# apport
if [[ -f /etc/default/apport ]]; then
  if grep -q '^enabled=0' /etc/default/apport; then
    skip "apport already disabled in /etc/default/apport"
  else
    sudo sed -i 's/^enabled=.*/enabled=0/' /etc/default/apport
    sudo systemctl disable --now apport.service 2>/dev/null || true
    ok "apport disabled"
  fi
else
  skip "apport not installed"
fi

# ---------- done ----------

say "Done."

cat <<'EOF'

A reboot is recommended so all changes take effect (zram, sysctls, killed
indexers, removed snapd mounts).

    sudo reboot

Verify after reboot:
    swapon --show                   # should list /dev/zram0 with prio 100
    zramctl                         # should show 1 device, zstd algorithm
    sysctl vm.swappiness vm.vfs_cache_pressure vm.page-cluster
    systemctl --user list-units 'tracker*' 'localsearch*'   # should be empty / masked
    systemctl is-enabled whoopsie apport snapd 2>&1         # not-found / disabled

Re-running this script later is safe — every step is idempotent.
EOF
