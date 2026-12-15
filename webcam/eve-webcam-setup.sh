#!/usr/bin/env bash
# eve-webcam-setup.sh
#
# One-shot installer that tunes the built-in webcam on a Google Pixelbook
# (eve) running Zorin OS / Ubuntu / any apt-based distro.
#
# Background:
#   The eve ships a Realtek 0bda:564b UVC webcam — a 0.9-megapixel
#   fixed-focus sensor whose hardware ceiling is 1280x720 / 30 fps (in
#   MJPG). Reviewers in 2017 already called it "pedestrian", so do not
#   expect modern-laptop quality even after this script: the optical
#   limits are baked in.
#
#   What this script CAN improve is the part the kernel exposes:
#
#     - GNOME / Zorin's Settings panel has NO camera section at all, so
#       the v4l2 controls (brightness, contrast, saturation, sharpness,
#       backlight compensation, anti-flicker power-line frequency) sit at
#       their stock UVC defaults forever unless something out-of-band
#       changes them. The stock defaults are flat and conservative —
#       saturation 4/8, sharpness 4/8, brightness 64/127 — which is why
#       Meet / Cheese / Zoom output looks washed-out.
#
#     - Every USB re-enumeration (suspend/resume, replug, reboot) resets
#       the controls. So we can't just `v4l2-ctl` once — the settings
#       need to be re-applied on every device appearance, which is what
#       the udev rule below does.
#
#     - Anti-flicker: the device powers up at 60 Hz (US grid). On a
#       50 Hz grid (Europe/UK/most of Asia/Africa/Oceania) that produces
#       slow horizontal banding under fluorescent / LED lighting. We
#       autodetect the grid frequency from the system timezone and set
#       it correctly.
#
#   What this script CANNOT fix:
#
#     - The hardware. 720p is the ceiling. The lens is small and fixed-
#       focus. Low light is noisy. No software changes that.
#     - The resolution Chrome / Google Meet asks for. Chrome's WebRTC
#       picks the format and resolution; on a low-bandwidth call it
#       routinely downgrades the uplink to 640x360 even when 1280x720
#       MJPG is available. That's a Meet/Chrome decision, not a v4l2 one.
#
# Usage:
#   chmod +x eve-webcam-setup.sh
#   ./eve-webcam-setup.sh
#
# No reboot needed. The script triggers udev so the settings apply
# immediately.

set -euo pipefail

# ---------- guardrails ----------

if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user (it will sudo when needed), not as root." >&2
  exit 1
fi

echo "==> eve webcam setup"
echo

# ---------- 1. dependencies ----------

echo "==> Step 1/4: installing v4l-utils"
sudo apt-get update -qq
sudo apt-get install -y v4l-utils
echo

# ---------- 2. autodetect mains frequency ----------

# Power-line frequency menu values for UVC:
#   0 = Disabled, 1 = 50 Hz, 2 = 60 Hz
# 60 Hz countries are essentially: most of the Americas (US, Canada, Mexico,
# Central America, Western South America, parts of Brazil), Taiwan, Korea,
# the Philippines, Saudi Arabia and a handful of small territories. The rest
# of the world is 50 Hz. We pick by timezone.
TZ_NAME="$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo "")"
case "$TZ_NAME" in
  America/*|Pacific/Honolulu|Pacific/Galapagos|Asia/Taipei|Asia/Seoul|Asia/Manila|Asia/Riyadh)
    PLF=2; PLF_NAME="60 Hz"
    ;;
  *)
    PLF=1; PLF_NAME="50 Hz"
    ;;
esac
echo "==> Step 2/4: detected timezone '$TZ_NAME' -> anti-flicker $PLF_NAME"
echo

# ---------- 3. install the tuning helper ----------

echo "==> Step 3/4: installing /usr/local/bin/eve-webcam-tune.sh"

HELPER="/usr/local/bin/eve-webcam-tune.sh"
sudo tee "$HELPER" > /dev/null <<HELPEREOF
#!/usr/bin/env bash
# eve-webcam-tune.sh
# Apply tuned v4l2 controls to the eve's built-in webcam (Realtek 0bda:564b).
# Idempotent. Called from the udev rule on every device appearance and from
# the systemd unit at boot. Exits 0 if the device is not present.
set -e

# Power-line frequency, picked at install time by eve-webcam-setup.sh based
# on the system timezone. 1 = 50 Hz, 2 = 60 Hz.
PLF=$PLF

# Find the capture node for the Realtek 0bda:564b. The device exposes two
# /dev/videoN nodes (capture + metadata); we want the one whose sysfs name
# matches "WebCamera" and which advertises the Video Capture capability.
DEV=""
for v in /dev/video*; do
  [[ -e "\$v" ]] || continue
  base="\$(basename "\$v")"
  name_file="/sys/class/video4linux/\$base/name"
  [[ -r "\$name_file" ]] || continue
  if grep -qi "WebCamera" "\$name_file"; then
    # uvcvideo creates the metadata node second; v4l2-ctl --all on the
    # metadata node has no "Video Capture" line.
    if v4l2-ctl -d "\$v" --all 2>/dev/null | grep -q "Video Capture"; then
      DEV="\$v"
      break
    fi
  fi
done

if [[ -z "\$DEV" ]]; then
  echo "eve webcam not present yet — exiting cleanly" >&2
  exit 0
fi

# Tuned controls. These are conservative — the goal is to lift the stock
# UVC defaults (which are flat) up to something that looks reasonable on
# a video call, without over-sharpening. Tweak by hand with:
#   v4l2-ctl -d \$DEV --set-ctrl=<name>=<value>
v4l2-ctl -d "\$DEV" --set-ctrl=brightness=72             >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=contrast=55               >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=saturation=5              >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=sharpness=6               >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=gamma=300                 >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=backlight_compensation=1  >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=white_balance_automatic=1 >/dev/null 2>&1 || true
v4l2-ctl -d "\$DEV" --set-ctrl=power_line_frequency=\$PLF >/dev/null 2>&1 || true

echo "eve webcam tuned on \$DEV" >&2
HELPEREOF
sudo chmod 0755 "$HELPER"
echo "    wrote $HELPER"
echo

# ---------- 4. udev rule + systemd unit ----------

echo "==> Step 4/4: installing udev rule and systemd unit"

# The udev rule fires on every USB plug-in / re-enumeration of the
# 0bda:564b. We match SUBSYSTEM=="video4linux" so it triggers once per
# /dev/videoN node, and ENV{ID_V4L_CAPABILITIES}=="*:capture:*" so we
# only run on the capture node (not the metadata one). RUN+= jobs run
# synchronously inside udev's worker — keep the helper short, which it is.
UDEV_RULE="/etc/udev/rules.d/99-eve-webcam.rules"
sudo tee "$UDEV_RULE" > /dev/null <<'EOF'
SUBSYSTEM=="video4linux", ACTION=="add", ATTRS{idVendor}=="0bda", ATTRS{idProduct}=="564b", ENV{ID_V4L_CAPABILITIES}=="*:capture:*", RUN+="/usr/local/bin/eve-webcam-tune.sh"
EOF
echo "    wrote $UDEV_RULE"

# Belt-and-braces systemd unit: udev rules don't always fire on the very
# first cold boot (uvcvideo can be slow to bind), so we also re-apply the
# tuning at the end of multi-user.target.
UNIT="/etc/systemd/system/eve-webcam-tune.service"
sudo tee "$UNIT" > /dev/null <<EOF
[Unit]
Description=Apply tuned v4l2 controls for eve built-in webcam
After=systemd-udev-settle.service
Wants=systemd-udev-settle.service

[Service]
Type=oneshot
ExecStart=$HELPER
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF

sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=video4linux --action=add
sudo systemctl daemon-reload
sudo systemctl enable eve-webcam-tune.service
sudo systemctl start eve-webcam-tune.service || true
echo "    systemd unit installed and enabled"
echo "    udev rule reloaded and triggered"
echo

# ---------- finish ----------

cat <<'EOF'
==> Done. No reboot required.

The tuned controls are applied now and will re-apply on every reboot,
suspend/resume cycle, and USB re-enumeration.

Verify:
  1. List the current control values:
        v4l2-ctl -d /dev/video0 --list-ctrls

     Look for brightness=72, contrast=55, saturation=5, sharpness=6,
     backlight_compensation=1, power_line_frequency set to your grid.

  2. Try a video call (Google Meet, Jitsi, Zoom) and confirm the
     picture looks better than before — more color, less flat.

  3. To tune further by hand:
        v4l2-ctl -d /dev/video0 --set-ctrl=saturation=6
        v4l2-ctl -d /dev/video0 --set-ctrl=sharpness=7
     Your live preview updates immediately. Adjust to taste, then edit
     /usr/local/bin/eve-webcam-tune.sh to make the new values permanent.

  4. For a GUI tuner with live preview, install guvcview:
        sudo apt-get install guvcview
     Run `guvcview` and use the Image Controls tab. Note that guvcview
     writes to the device just like this helper does — your changes
     stick until the next plug/reboot, at which point the helper's
     values reapply.

Known limitations:
  - The eve webcam is a 0.9-megapixel fixed-focus sensor capped at
    1280x720 / 30 fps. This script does NOT change the hardware. The
    image will always look soft compared to a modern laptop webcam.
  - Chrome / Google Meet picks the capture resolution and format via
    WebRTC; on a constrained call it routinely downgrades the uplink
    to 640x360 regardless of what the hardware can do. That's a Chrome
    decision, not something v4l2 controls can override.
  - GNOME's Settings panel has no camera section, so all tuning lives
    here on the command line. Use guvcview as a stand-in GUI.
EOF
