# Goodix 27c6:5395 fingerprint driver for Linux

Fingerprint login (sudo, the login screen, the lock screen) for laptops with
the **Goodix 27c6:5395** (GF5288) sensor, such as the fingerprint reader in
the power button of the **Dell XPS 15 7590**. The stock Linux fingerprint
library (libfprint) does not support this sensor; this adds a driver for it.

## Do I have this sensor?

```
lsusb | grep 27c6:5395
```

If that prints a line, this driver is for you. Other Goodix sensors
(`27c6:` with another number) need a different driver.

## Install

```
git clone https://github.com/aonaindia3/goodix-5395-driver.git
cd goodix-5395-driver
./install.sh
```

Run it as your normal user. It asks for your password when it needs it and
takes a few minutes. It will:

1. install the build tools and fprintd (Ubuntu/Debian, Fedora, Arch and
   openSUSE are handled automatically)
2. build the driver and run its tests
3. check that your fprintd works with it, and **test it on your sensor**
   (no finger needed). If anything fails, it stops before changing anything
4. install it for fprintd, then check that fprintd picked it up. If that
   fails, it puts everything back
5. offer to enroll a finger and to turn on fingerprint for sudo and login
   (your password keeps working)

Use `git clone`: GitHub's "Download ZIP" leaves out the driver source.

## Using it

- **Touch the power button; don't press it.**
- Test: `fprintd-verify`
- Enroll another finger: `fprintd-enroll -f left-index-finger`
- Enrolling takes about 30 touches. Lift completely between touches and shift
  the finger a little each time (centre, higher, lower, left, right, the tip,
  flatter), so the whole fingertip gets recorded. That makes unlocking
  reliable at any angle.
- If your finger is already on the sensor when a prompt starts, the driver
  waits until you lift it, then asks for a touch.

## Update or uninstall

```
git pull && git submodule update && ./install.sh     # update
./uninstall.sh                                       # back to stock
```

Uninstalling leaves your enrolled fingerprints and login settings alone; it
tells you how to remove those too.

## Before you install

- **Windows dual boot:** on first use the driver pairs the sensor with Linux
  by writing a new pairing key into it. If you also use this sensor in
  Windows (Windows Hello), it may stop working there.
- **Tested on** a Dell XPS 15 7590 with Ubuntu 22.04 and sensor firmware
  `GF5288_HTSEC_APP_10020` (firmware `GF5288_HTSEC_APP_100xx` is accepted).
  The installer's dependency lists for other distributions are not yet tested
  on real machines. If the self-test or the build fails on yours, please
  [open an issue](https://github.com/aonaindia3/goodix-5395-driver/issues)
  with the installer's output.
- **Privacy:** your fingerprints never leave your machine. fprintd stores
  them in `/var/lib/fprint`, readable only by root.
- **Security:** this is a reverse-engineered driver, not a certified one.
  Treat the fingerprint as a convenience; your password still works
  everywhere.

## How it works

The driver lives in a fork of libfprint (the `libfprint-goodix` submodule).
`install.sh` puts the built library in `/usr/local/lib/goodix-fprint` and adds
a systemd drop-in (`/etc/systemd/system/fprintd.service.d/goodix-5395.conf`)
so that fprintd, and only fprintd, loads it. Your distribution's own
libfprint package is untouched, so system updates do not overwrite the
driver. If an fprintd update ever needs a newer libfprint, rerunning
`./install.sh` detects that before installing.

## Troubleshooting

- Logs: `journalctl -u fprintd -b`
- More detail: `./install.sh --verbose-log` keeps the driver's debug messages
  in the journal.
- "calibration failed": a finger was resting on the sensor the whole time it
  started. Lift it and try again.
- Sensor not responding: `usbreset 27c6:5395` (from usbutils), or reboot.

## Development

- `dev/hwtest.py`: hardware tests that need no finger (start/cancel, long
  waits, calibration retries, USB reset recovery, fprintd-style cancels, a
  synthetic enroll and verify). `dev/hwtest.py --installed --fprintd` tests
  the installed driver through fprintd.
- `dev/fp_live.py`: guided enroll and verify with live touch and lift cues
  and match scores (needs `--verbose-log`).
- Unit tests: `make -f Makefile.tests check` in
  `libfprint-goodix/libfprint/drivers/goodixtls`, and `meson test -C _build`.
- `dev/STATUS.md`: development log.

## Credits and license

Built on [libfprint](https://gitlab.freedesktop.org/libfprint/libfprint), the
[goodix-fp-linux-dev](https://github.com/goodix-fp-linux-dev) libfprint fork,
and the protocol research in
[goodix-fp-dump](https://github.com/goodix-fp-linux-dev/goodix-fp-dump). The
driver, like libfprint, is licensed under the LGPL-2.1-or-later.
