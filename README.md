# Pixelbook Afterlife

A second life for the 2017 Google Pixelbook (codename "eve") on Linux.

The Pixelbook is a beautiful, carefully made machine: a thin aluminium body,
a keyboard that's a pleasure to type on, and a 3:2 touchscreen that folds all
the way round. Linux starts fine on it, but sound, brightness, the keyboard
light, the top-row keys and the touchpad don't work as they should. Each
script here fixes one of those.

**The illustrated guide: https://msieur-gab.github.io/pixelbook-afterlife/**

## The fixes

| Script | What it does |
| --- | --- |
| `speakers/eve-speakers-setup.sh` | Built-in speakers instead of "Dummy Output" |
| `microphone/eve-microphone-setup.sh` | A working microphone at a usable level |
| `screen-brightness/eve-screen-brightness-setup.sh` | Brightness keys that work, also on the login and lock screens; no flicker |
| `keyboard/install-eve-kbd.sh` | Keyboard light set from the light sensor; Alt + ↑ / Alt + ↓ to adjust |
| `keyboard-mapper/eve-top-row-setup.sh` | The top-row keys do what they show: Back, Refresh, Screenshot, Overview, media |
| `touchpad/eve-touchpad-setup.sh` | Alt + click opens the right-click menu |
| `display/eve-display-setup.sh` | 125%, 150% and 175% scaling that keep the 3:2 shape |
| `webcam/eve-webcam-setup.sh` | Tuned webcam picture, kept after restarts and sleep |
| `performance/eve-performance-tuneup.sh` | Compressed memory swap and fewer background services |

## Before you start

Linux must already be installed. The Pixelbook needs MrChromebox's firmware
(RW_LEGACY or UEFI Full ROM) to start it: https://docs.mrchromebox.tech/

## Install

```
git clone https://github.com/msieur-gab/pixelbook-afterlife
cd pixelbook-afterlife
bash speakers/eve-speakers-setup.sh
```

Run only the fixes you need, in any order. Each asks for your password once
and is safe to run again. `bash bootstrap.sh` runs the common four: keyboard
light, screen brightness, speakers and performance. Only the screen
brightness fix needs a restart.

## Compatibility

- **Device:** Google Pixelbook (2017, "eve") only. Every script checks for the
  Pixelbook's own parts and stops if it doesn't find them.
- **System:** Zorin OS 18 and Ubuntu 24.04, GNOME on Wayland, kernel 6.x.
- **Not fixable:** the headphone jack (its audio chip isn't exposed to Linux);
  the webcam stays 720p.

## Licence and no warranty

These scripts change system files and run with administrator rights. They are
offered as they are, without any guarantee: use them at your own risk. The
author is not responsible for any damage, data loss or other problem that
comes from using them.

```
MIT License

Copyright (c) 2026 msieur-gab

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
