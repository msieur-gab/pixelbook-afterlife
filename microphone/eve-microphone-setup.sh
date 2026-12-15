#!/usr/bin/env bash
# eve-microphone-setup.sh
#
# One-shot installer for the built-in microphone on a Google Pixelbook (eve)
# running Zorin OS / Ubuntu / any apt-based distro on kernel >= 6.x.
#
# Background:
#   The eve's mic array is wired to a Realtek RT5514 smart codec (the same
#   chip Chrome OS used for "OK Google" hotword detection). Mainline Linux
#   ships the avs_rt5514 driver, but getting it to actually expose a
#   capture device under PipeWire/PulseAudio takes four things, none of
#   which Ubuntu/Zorin install by default:
#
#     1. The RT5514 AVS topology file (intel/avs/rt5514-tplg.bin).
#     2. snd-soc-avs / snd-intel-dspcfg module options that tell the AVS
#        driver to use the obsolete card names UCM expects to find.
#     3. A UCM2 override that names the capture device and applies the
#        correct mixer routing for the RT5514 DMIC path.
#     4. A boot-time mixer pass that sets sensible capture gain. The codec
#        powers up with ADC1/ADC2 at 0 dB and MIC Boost at -3 dB, which is
#        far too quiet for any practical use — apps record audio that
#        sounds barely audible even with the GNOME mic slider at max.
#
#   Without (1), dmesg shows `Direct firmware load for intel/avs/
#   rt5514-tplg.bin failed with error -2` and no capture card appears.
#   Without (2) the card may bind under an unexpected name and UCM
#   silently won't match. Without (3) PipeWire won't route the card.
#   Without (4) the card records, but everything is whisper-quiet.
#
#   All file contents below come from WeirdTreeThing/chromebook-linux-audio
#   and WeirdTreeThing/alsa-ucm-conf-cros (standalone branch), which is
#   the canonical working recipe for this hardware. Topology file comes
#   from upstream linux-firmware on kernel.org.
#
# Usage:
#   chmod +x eve-microphone-setup.sh
#   ./eve-microphone-setup.sh
#
# A reboot is required at the end so the AVS driver re-probes with the
# new module options and topology file. The script will tell you.

set -euo pipefail

# ---------- guardrails ----------

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

echo "==> eve microphone setup"
echo

# ---------- 1. dependencies ----------

echo "==> Step 1/5: installing required packages"
sudo apt-get update -qq
sudo apt-get install -y wget alsa-utils alsa-ucm-conf
echo

# ---------- 2. RT5514 AVS topology file ----------

echo "==> Step 2/5: installing Intel AVS topology file for the eve mic"

AVS_DIR="/usr/lib/firmware/intel/avs"
sudo mkdir -p "$AVS_DIR"

TOPOLOGIES=(
  rt5514-tplg.bin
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
    echo "    ERROR: failed to download $f from upstream" >&2
    exit 1
  fi
  if [[ ! -s "$f" ]]; then
    echo "    ERROR: $f downloaded as zero bytes" >&2
    rm -f "$f"
    exit 1
  fi
  sudo install -m 0644 "$f" "$AVS_DIR/$f"
done
echo
echo "    contents of $AVS_DIR:"
ls -la "$AVS_DIR" | sed 's/^/    /'
echo

# ---------- 3. snd-soc-avs module options ----------

echo "==> Step 3/5: installing modprobe.d options for snd-soc-avs"

# Contents are the upstream WTT recipe. obsolete_card_names=1 is the
# critical one for the eve — without it, the card binds under a generic
# name that the UCM in step 4 will not match.
MODPROBE_CONF="/etc/modprobe.d/snd-avs.conf"
sudo tee "$MODPROBE_CONF" > /dev/null <<'EOF'
options snd-intel-dspcfg dsp_driver=4
options snd-soc-avs ignore_fw_version=1
options snd-soc-avs obsolete_card_names=1
EOF
echo "    wrote $MODPROBE_CONF"
echo

# ---------- 4. UCM2 override for avs_rt5514 ----------

echo "==> Step 4/5: installing ALSA UCM2 override for avs_rt5514"

UCM_DIR="/usr/share/alsa/ucm2/conf.d/avs_rt5514"
sudo mkdir -p "$UCM_DIR"

sudo tee "$UCM_DIR/avs_rt5514.conf" > /dev/null <<'EOF'
Syntax 3

SectionUseCase."HiFi" {
	File "HiFi.conf"
}

# Control names verified on Linux 6.17 + alsa-utils 1.2.11. The script's
# helper duplicates this at the raw ALSA layer as a belt-and-braces pass —
# see /usr/local/bin/eve-microphone-mixer.sh.
#
# Levels chosen to bring the mic up to roughly speech-recording loudness
# at a normal GNOME slider position:
#   MIC Boost 4  → ~+7.5 dB analog pre-amp (codec default is -3 dB)
#   ADC1/ADC2 35 → ~+9 dB digital gain  (codec default is  0 dB, value 23)
BootSequence [
	cset "name='MIC Boost' 4"
	cset "name='ADC1' 35"
	cset "name='ADC2' 35"
]
EOF

sudo tee "$UCM_DIR/HiFi.conf" > /dev/null <<'EOF'
SectionDevice."Mic" {
	Comment "Internal Microphone"

	Value {
		CapturePCM "hw:${CardId},1"
		CaptureChannels 4
	}
	EnableSequence [
		cset "name='Sto1 ADC MIXL DMIC' on"
		cset "name='Sto1 ADC MIXR DMIC' on"
		cset "name='Sto2 ADC MIXL DMIC' on"
		cset "name='Sto2 ADC MIXR DMIC' on"
	]
	DisableSequence [
		cset "name='Sto1 ADC MIXL DMIC' off"
		cset "name='Sto1 ADC MIXR DMIC' off"
		cset "name='Sto2 ADC MIXL DMIC' off"
		cset "name='Sto2 ADC MIXR DMIC' off"
	]
}
EOF
echo "    wrote $UCM_DIR/{avs_rt5514.conf,HiFi.conf}"
echo

# ---------- 5. mixer helper + systemd unit ----------

echo "==> Step 5/5: installing microphone mixer helper and systemd service"

# This belt-and-braces step duplicates the UCM BootSequence / EnableSequence
# at the raw ALSA layer so the mic also works for plain `arecord` tests
# that bypass PipeWire, and so the capture gain survives an alsa-restore
# pass that hasn't seen the new card before.
HELPER="/usr/local/bin/eve-microphone-mixer.sh"
sudo tee "$HELPER" > /dev/null <<'HELPEREOF'
#!/usr/bin/env bash
# eve-microphone-mixer.sh
# Unmute and set capture gain on the RT5514 mic on the eve.
# Idempotent. Safe to re-run.
#
# The AVS driver often hasn't finished binding the RT5514 card when this
# unit runs at boot, so the helper waits up to ~30s for the card to
# appear. (The previous version exited cleanly the moment the card
# wasn't there yet, which meant on most boots the gain stayed at the
# codec's quiet powerup defaults.)
set -e

CARD=""
for i in $(seq 1 30); do
  CARD=$(arecord -l 2>/dev/null | awk -F'[ :]+' 'tolower($0) ~ /rt5514/ {print $2; exit}')
  if [[ -n "${CARD:-}" ]]; then break; fi
  sleep 1
done

if [[ -z "${CARD:-}" ]]; then
  echo "RT5514 card did not appear within 30s — giving up" >&2
  exit 0
fi

# Control names + ranges verified on Linux 6.17 / alsa-utils 1.2.11:
#   MIC Boost  : 0-8  (steps of ~3 dB; 0 = -3 dB, 4 = +7.5 dB, 8 = max)
#   ADC1, ADC2 : 0-63 (steps of ~0.375 dB; 23 = 0 dB, 35 = +9 dB)
#   Sto* DMIC  : on/off switches feeding the stereo ADC mixer
#
# If a future kernel renames these, run `amixer -c <N>` with no args
# and update the names below; missing-control errors are visible in
# the journal (we no longer swallow them with `|| true`).
amixer -c "$CARD" sset 'MIC Boost'          4    >/dev/null
amixer -c "$CARD" sset 'ADC1'               35   >/dev/null
amixer -c "$CARD" sset 'ADC2'               35   >/dev/null
amixer -c "$CARD" sset 'Sto1 ADC MIXL DMIC' on   >/dev/null
amixer -c "$CARD" sset 'Sto1 ADC MIXR DMIC' on   >/dev/null
amixer -c "$CARD" sset 'Sto2 ADC MIXL DMIC' on   >/dev/null
amixer -c "$CARD" sset 'Sto2 ADC MIXR DMIC' on   >/dev/null

echo "eve microphone mixer applied to card $CARD" >&2
HELPEREOF
sudo chmod 0755 "$HELPER"

UNIT="/etc/systemd/system/eve-microphone-mixer.service"
sudo tee "$UNIT" > /dev/null <<EOF
[Unit]
Description=Apply mixer settings for eve built-in microphone (RT5514)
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
sudo systemctl enable eve-microphone-mixer.service
echo "    helper installed at $HELPER"
echo "    systemd unit installed and enabled"
echo

# ---------- finish ----------

cat <<'EOF'
==> Done.

A REBOOT IS REQUIRED. The AVS driver only loads topology files at probe
time, and the new modprobe options only take effect on the next module
load — both happen during boot. After reboot:

  1. Confirm the mic card exists:
        arecord -l
     You should see an "avs_rt5514" capture card.

  2. Confirm the topology loaded without errors:
        dmesg | grep -i rt5514
     No more "failed to instantiate card -2" lines.

  3. Open Settings -> Sound and pick the RT5514 / "Internal Microphone"
     entry as the input device.

  4. Quick command-line test (Ctrl+C when done speaking):
        arecord -d 3 -f cd /tmp/mic-test.wav && aplay /tmp/mic-test.wav

If the mic still records silence, run:
        systemctl status eve-microphone-mixer.service
        journalctl -u eve-microphone-mixer.service -b
and confirm the helper ran. If it ran but the mic is silent, run
`amixer -c <N>` (with the card number from `arecord -l`) and look for
control names that differ from the ones the helper sets; kernel updates
occasionally rename them.

Known limitations of this script:
  - Speakers (MAX98927) are NOT addressed here — see eve-speakers-setup.sh.
  - The eve's headphone jack is on RT5663, which the AVS driver does
    support, but the eve's BIOS does not advertise the codec via ACPI,
    so the avs_rt5663 driver has nothing to bind to. Use a USB-C audio
    adapter or Bluetooth for headphone audio.
EOF
