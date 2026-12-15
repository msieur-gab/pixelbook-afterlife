#!/usr/bin/env bash
# eve-speakers-setup.sh
#
# One-shot installer for built-in speakers on a Google Pixelbook (eve)
# running Zorin OS / Ubuntu / any apt-based distro on kernel >= 6.x.
#
# What it does:
#   1. Installs missing audio firmware support packages
#      (firmware-sof-signed, alsa-ucm-conf, alsa-utils, wget).
#   2. Downloads the four Intel AVS topology files the eve needs
#      from upstream linux-firmware on kernel.org and installs them
#      to /usr/lib/firmware/intel/avs/.
#   3. Installs a small systemd service that applies the correct
#      mixer settings (unmute amp DSP, set DSP volume, enable DRE)
#      every boot — required because the MAX98927 amps come up
#      muted by default and ALSA's saved-state restore is unreliable
#      across the AVS driver's late probe.
#   4. Triggers the service immediately if the speaker card is
#      already present, so you can hear sound without rebooting.
#
# Usage:
#   chmod +x eve-speakers-setup.sh
#   ./eve-speakers-setup.sh
#
# After a fresh install of the firmware files, you must reboot once
# for the AVS driver to pick them up. The script will tell you.

set -euo pipefail

# ---------- guardrails ----------

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

echo "==> eve speaker setup"
echo

# ---------- 1. dependencies ----------

echo "==> Step 1/5: installing required packages"
sudo apt-get update -qq
sudo apt-get install -y wget firmware-sof-signed alsa-ucm-conf alsa-utils
echo

# ---------- 2. AVS topology files ----------

echo "==> Step 2/5: installing Intel AVS topology files for eve"

AVS_DIR="/usr/lib/firmware/intel/avs"
sudo mkdir -p "$AVS_DIR"

# the eve uses MAX98927 (speakers) + DA7219 (headphones) + dmic
# hda-8086-generic is the fallback for HDMI audio
TOPOLOGIES=(
  max98927-tplg.bin
  da7219-tplg.bin
  dmic-tplg.bin
  hda-8086-generic-tplg.bin
)

UPSTREAM="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/avs"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cd "$TMP"
for f in "${TOPOLOGIES[@]}"; do
  if [[ -f "$AVS_DIR/$f" ]]; then
    echo "    $f already present, skipping"
    continue
  fi
  echo "    fetching $f"
  if ! wget -q "$UPSTREAM/$f" -O "$f"; then
    echo "    WARNING: failed to download $f from upstream — skipping" >&2
    continue
  fi
  if [[ ! -s "$f" ]]; then
    echo "    WARNING: $f downloaded as zero bytes — skipping" >&2
    rm -f "$f"
    continue
  fi
  sudo install -m 0644 "$f" "$AVS_DIR/$f"
done
echo
echo "    contents of $AVS_DIR:"
ls -la "$AVS_DIR" | sed 's/^/    /'
echo

# ---------- 3. UCM2 override for avs_max98927 ----------

echo "==> Step 3/5: installing ALSA UCM2 override for avs_max98927"

# Without a UCM, PipeWire's ACP only finds the generic "pro-audio" profile
# for the MAX98927 card, and may default to "off" instead. With this UCM,
# WirePlumber sees a high-priority "HiFi" profile and selects it on its
# own at boot.
SPK_UCM_DIR="/usr/share/alsa/ucm2/conf.d/avs_max98927"
sudo mkdir -p "$SPK_UCM_DIR"

sudo tee "$SPK_UCM_DIR/avs_max98927.conf" > /dev/null <<'EOF'
Syntax 3

SectionUseCase."HiFi" {
	File "HiFi.conf"
	Comment "Default"
}

BootSequence [
	cset "name='DSP' 100%"
	cset "name='Left Amp DSP' on"
	cset "name='Right Amp DSP' on"
	cset "name='Left DRE' on"
	cset "name='Right DRE' on"
	cset "name='Left Spk' on"
	cset "name='Right Spk' on"
]
EOF

sudo tee "$SPK_UCM_DIR/HiFi.conf" > /dev/null <<'EOF'
SectionDevice."Speaker" {
	Comment "Internal Speakers"

	Value {
		PlaybackPCM "hw:${CardId},1"
		PlaybackChannels 2
	}
	EnableSequence [
		cset "name='DSP' 100%"
		cset "name='Left Amp DSP' on"
		cset "name='Right Amp DSP' on"
		cset "name='Left DRE' on"
		cset "name='Right DRE' on"
		cset "name='Left Spk' on"
		cset "name='Right Spk' on"
	]
}
EOF
echo "    wrote $SPK_UCM_DIR/{avs_max98927.conf,HiFi.conf}"
echo

# ---------- 4. mixer setup helper + systemd unit ----------

echo "==> Step 4/5: installing speaker mixer helper and systemd service"

HELPER="/usr/local/bin/eve-speaker-mixer.sh"
sudo tee "$HELPER" > /dev/null <<'HELPEREOF'
#!/usr/bin/env bash
# eve-speaker-mixer.sh
# Apply correct mixer settings to the MAX98927 amps on the eve.
# Idempotent. Safe to re-run. Exits 0 if no MAX98927 card is found
# (e.g. before the AVS driver has bound it on early boot).
set -e

CARD=$(aplay -l 2>/dev/null | awk -F'[ :]+' '/MAX98927/ {print $2; exit}')
if [[ -z "${CARD:-}" ]]; then
  echo "MAX98927 card not present yet — exiting cleanly" >&2
  exit 0
fi

# Bring the digital path up. The amps default to muted and DSP volume zero.
amixer -c "$CARD" sset 'DSP' 100%             >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Left Amp DSP'  on     >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Right Amp DSP' on     >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Left DRE'      on     >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Right DRE'     on     >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Left Spk'      on     >/dev/null 2>&1 || true
amixer -c "$CARD" sset 'Right Spk'     on     >/dev/null 2>&1 || true

echo "eve speaker mixer applied to card $CARD" >&2
HELPEREOF
sudo chmod 0755 "$HELPER"

UNIT="/etc/systemd/system/eve-speaker-mixer.service"
sudo tee "$UNIT" > /dev/null <<EOF
[Unit]
Description=Apply mixer settings for eve built-in speakers (MAX98927)
After=sound.target alsa-restore.service
Wants=sound.target

[Service]
Type=oneshot
ExecStart=$HELPER
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable eve-speaker-mixer.service
echo "    helper installed at $HELPER"
echo "    systemd unit installed and enabled"
echo

# ---------- 5. apply now if possible ----------

echo "==> Step 5/5: applying mixer settings now (if card is present)"

if aplay -l 2>/dev/null | grep -qi 'MAX98927'; then
  sudo systemctl start eve-speaker-mixer.service || true
  echo "    settings applied — try playing audio now"
  echo
  echo "    quick test (you should hear a 440Hz tone — Ctrl+C to stop):"
  echo "        speaker-test -D plughw:\$(aplay -l | awk -F'[ :]+' '/MAX98927/ {print \$2; exit}'),0 -c 2 -t sine -f 440 -l 1"
else
  echo "    MAX98927 not detected in current ALSA cards"
  echo "    -> reboot now so the AVS driver picks up the new firmware:"
  echo "       sudo reboot"
  echo "    after reboot, the speaker-mixer service will run automatically"
fi
echo

cat <<'EOF'
==> Done.

If audio doesn't come out of the speakers after reboot:
  1. Open Settings -> Sound and pick "Built-in Speakers" (or the
     MAX98927 entry) as the output device.
  2. Confirm the helper service ran:
        systemctl status eve-speaker-mixer.service
        journalctl -u eve-speaker-mixer.service -b
  3. Manual sanity check — play a tone bypassing PipeWire:
        speaker-test -D plughw:1,0 -c 2 -t sine -f 440 -l 1
     (Replace 1 with whatever card number `aplay -l` shows for MAX98927.)

Known limitations of this script:
  - Headphone jack (DA7219) is NOT addressed here. Speakers only.
  - Microphone is NOT addressed here.
  - HDMI audio works via the generic fallback topology but is untested.
EOF
