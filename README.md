# Goodix 5395 fingerprint driver for Linux

**Use the power-button fingerprint reader of your Dell XPS 15 7590 on Linux.**
Unlock sudo, the login screen and the lock screen with your finger.

![License: LGPL-2.1-or-later](https://img.shields.io/badge/license-LGPL--2.1--or--later-blue)
![Sensor: 27c6:5395](https://img.shields.io/badge/sensor-27c6%3A5395-informational)
![Tested on Ubuntu 22.04](https://img.shields.io/badge/tested-Ubuntu%2022.04-E95420)

<p align="center">
  <img src="docs/demo.gif" width="320" alt="Waking a Dell XPS 15 7590 and unlocking the Ubuntu login screen with one touch on the power-button fingerprint reader">
  <br>
  <sub>Unlocking the login screen with one touch on the power button, in real time. <a href="docs/demo.mp4">Full-quality video</a></sub>
</p>

The Goodix 27c6:5395 (GF5288) sensor isn't supported by libfprint, the
standard Linux fingerprint library, so on a stock install the reader does
nothing. This project adds a driver for it and sets it up with one command,
next to your distribution's own packages.

**Status: working.** It runs on a Dell XPS 15 7590 with Ubuntu 22.04 for sudo
and the login screen.

## Install

```sh
git clone https://github.com/aonaindia3/goodix-5395-driver.git
cd goodix-5395-driver
./install.sh
```

Run it as your normal user. It asks for your password when it needs it and
takes a few minutes. At the end it offers to enroll a finger and to turn on
fingerprint login. Your password keeps working everywhere.

Then test it with `fprintd-verify`. **Touch the power button; don't press
it.**

<details>
<summary>What the installer does</summary>

1. Installs the build tools and fprintd. Ubuntu/Debian, Fedora, Arch and
   openSUSE are handled automatically.
2. Builds the driver and runs its tests.
3. Checks that your fprintd works with the new library, then **tests the
   driver on your sensor** (no finger needed). If anything fails, it stops
   before changing anything.
4. Installs it for fprintd and checks that fprintd picked it up. If that
   fails, it puts everything back the way it was.
5. Offers to enroll a finger and to turn on fingerprint login for sudo and
   the login screen.

`./install.sh --help` lists the options.
</details>

Use `git clone`: GitHub's "Download ZIP" leaves out the driver source.

## Do I have this sensor?

```sh
lsusb | grep 27c6:5395
```

If that prints a line, this driver is for you. Other Goodix sensors (`27c6:`
with another number) need a different driver.

## Features

- **One-command install with safety checks.** The driver is tested on your
  sensor before anything is installed, and the install is rolled back
  automatically if fprintd doesn't pick it up.
- **Leaves your system packages alone.** Only fprintd loads the driver, so
  system updates don't overwrite it, and `./uninstall.sh` puts everything
  back to stock.
- **Accurate matching.** Each touch keeps the sharpest of several frames, so
  a blurry frame doesn't cause a failed match. A geometric check rejects
  chance matches from other fingers, and in testing every attempt with a
  different finger was rejected.
- **Handles everyday use.** If your finger is already resting on the sensor
  when a prompt starts, the driver waits for you to lift it. It waits for a
  touch for as long as the prompt is open. If the sensor ever stops responding, the driver resets it
  and carries on.
- **Tested.** Unit tests, matcher tests on synthetic fingerprints, and a
  hardware test suite that runs on the real sensor without a finger.

## Using it

- Test: `fprintd-verify`
- Enroll another finger: `fprintd-enroll -f left-index-finger`
- Enrolling takes about 30 touches. Lift your finger completely between
  touches and shift it a little each time (centre, higher, lower, left,
  right, the tip, flatter), so the whole fingertip is recorded. That makes
  unlocking reliable at any angle.

## Compatibility

| Laptop | Distribution | Status |
|---|---|---|
| Dell XPS 15 7590 | Ubuntu 22.04 | ✅ Works |

- **Sensor firmware:** tested with `GF5288_HTSEC_APP_10020`. Any
  `GF5288_HTSEC_APP_100xx` firmware is accepted.
- **Other distributions:** the installer handles Fedora, Arch and openSUSE,
  but those haven't been confirmed on a real machine yet.

Tried it on another laptop or distribution? Please
[open an issue](https://github.com/aonaindia3/goodix-5395-driver/issues) and
say how it went, including the installer's output if something failed. That's
how this table grows.

## Before you install

- **Windows dual boot:** on first use the driver pairs the sensor with Linux
  by writing a new pairing key to it. If you also use the sensor in Windows
  (Windows Hello), it may stop working there.
- **Privacy:** your fingerprints never leave your machine. fprintd stores
  them in `/var/lib/fprint`, readable only by root.
- **Security:** this is a reverse-engineered driver, not a certified one.
  Treat the fingerprint as a convenience. Your password still works
  everywhere.

## Update or uninstall

```sh
git pull && git submodule update && ./install.sh     # update
./uninstall.sh                                       # back to stock
```

Uninstalling leaves your enrolled fingerprints and login settings alone, and
tells you how to remove those too.

## How it works

The driver lives in a fork of libfprint (the `libfprint-goodix` submodule).
`install.sh` puts the built library in `/usr/local/lib/goodix-fprint` and
adds a systemd drop-in (`/etc/systemd/system/fprintd.service.d/goodix-5395.conf`)
so that fprintd, and only fprintd, loads it. Your distribution's libfprint
package is untouched. If an fprintd update ever needs a newer libfprint,
rerunning `./install.sh` detects that before installing.

## Troubleshooting

- **Logs:** `journalctl -u fprintd -b`
- **More detail:** `./install.sh --verbose-log` keeps the driver's debug
  messages in the journal.
- **"calibration failed":** a finger stayed on the sensor for about 30
  seconds after the prompt started. Lift it and try again.
- **Sensor not responding:** `usbreset 27c6:5395` (from usbutils), or reboot.

## Development

- `dev/hwtest.py`: hardware tests that need no finger. They cover starting
  and cancelling, long waits, calibration retries, USB reset recovery,
  fprintd-style cancels, and a synthetic enroll and verify.
  `dev/hwtest.py --installed --fprintd` tests the installed driver through
  fprintd. To run the tests without root, copy `dev/70-goodix-5395.rules` to
  `/etc/udev/rules.d/`.
- `dev/fp_live.py`: guided enroll and verify with live touch and lift cues and
  match scores. Needs `--verbose-log`.
- Unit tests: `make -f Makefile.tests check` in
  `libfprint-goodix/libfprint/drivers/goodixtls`, and `meson test -C _build`.

Fingerprint captures (`caps/`, `tune/`, `*.pgm`) are ignored by git. Never
commit them.

## Credits and license

Built on [libfprint](https://gitlab.freedesktop.org/libfprint/libfprint), the
[goodix-fp-linux-dev](https://github.com/goodix-fp-linux-dev) libfprint fork,
and the protocol research in
[goodix-fp-dump](https://github.com/goodix-fp-linux-dev/goodix-fp-dump).
Licensed under the LGPL-2.1-or-later, like libfprint.

---

If this got your fingerprint reader working, please give the repo a ⭐. It
helps other XPS owners find it.
