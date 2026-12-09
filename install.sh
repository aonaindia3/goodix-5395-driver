#!/usr/bin/env bash
# Install the Goodix 27c6:5395 fingerprint driver (a libfprint fork with the
# goodixtls53x5 driver). It builds the library, checks that it can start your
# sensor, then points the system fprintd at it. The distro's own libfprint is
# left untouched, so ./uninstall.sh puts everything back.
#
# Run it as your normal user from a terminal; it asks for your password (sudo)
# when it needs to. ./install.sh --help lists the options.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$ROOT/libfprint-goodix"
BUILD="$ROOT/_build"
DST=/usr/local/lib/goodix-fprint
DROPDIR=/etc/systemd/system/fprintd.service.d
DROPIN="$DROPDIR/goodix-5395.conf"
REPO_URL=https://github.com/aonaindia3/goodix-5395-driver
VID=27c6
PID=5395
FINGER=right-index-finger

YES=0 DO_DEPS=1 DO_BUILD=1 BUILD_ONLY=0 VERBOSE_LOG=0 FORCE=0

usage() {
  cat <<EOF
Usage: ./install.sh [options]

Builds the driver, tests it on your sensor (no finger needed), installs it
for fprintd, then offers to enroll a finger and to turn on fingerprint for
sudo and login.

Options:
  -y, --yes          no questions: accept the defaults, skip enrolling and
                     leave the login (PAM) settings alone
  --build-only       install build dependencies, build and test; change
                     nothing else on the system (no sensor needed)
  --no-deps          do not install packages (you provide the dependencies)
  --no-build         install an existing build (see --build-dir)
  --build-dir DIR    build directory (default: $BUILD)
  --finger NAME      finger to enroll (default: $FINGER)
  --verbose-log      keep the driver's debug messages in the system journal
  --force            continue even if no 27c6:5395 sensor is found
  -h, --help         this help

Undo everything with ./uninstall.sh
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--yes) YES=1 ;;
    --build-only) BUILD_ONLY=1 ;;
    --no-deps) DO_DEPS=0 ;;
    --no-build) DO_BUILD=0 ;;
    --build-dir) BUILD="$(realpath -m "${2:?--build-dir needs a directory}")"; shift ;;
    --finger) FINGER="${2:?--finger needs a name}"; shift ;;
    --verbose-log) VERBOSE_LOG=1 ;;
    --force) FORCE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\n\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
ask() {  # ask "question" -> 0 for yes (the default), 1 for no
  [ "$YES" = 1 ] && return 0
  local a; read -rp "$1 [Y/n] " a || return 1
  case "$a" in [nN]*) return 1 ;; *) return 0 ;; esac
}

# Privileges: builds run as you; system changes go through sudo.
if [ "$(id -u)" = 0 ]; then
  SUDO=()
  if [ "$DO_BUILD" = 1 ] && { [ -n "${SUDO_USER:-}" ] || [ -n "${PKEXEC_UID:-}" ]; }; then
    die "run ./install.sh as your normal user, without sudo: it builds in this folder as you and asks for your password when it needs it."
  fi
else
  command -v sudo >/dev/null || die "sudo is needed for the system changes"
  SUDO=(sudo)
fi
as_root() { ${SUDO[@]+"${SUDO[@]}"} "$@"; }

if [ "$YES" = 0 ] && [ ! -t 0 ]; then
  die "run this in a terminal (it asks questions), or pass --yes"
fi

# ------------------------------------------------------------------ checks
sensor_present() {
  local d
  for d in /sys/bus/usb/devices/*; do
    [ -r "$d/idVendor" ] && [ -r "$d/idProduct" ] || continue
    [ "$(cat "$d/idVendor")" = "$VID" ] && [ "$(cat "$d/idProduct")" = "$PID" ] && return 0
  done
  return 1
}

other_goodix() {
  local d
  for d in /sys/bus/usb/devices/*; do
    [ -r "$d/idVendor" ] && [ "$(cat "$d/idVendor")" = "$VID" ] && echo "$VID:$(cat "$d/idProduct")"
  done | sort -u | tr '\n' ' '
}

HAVE_SENSOR=0
if sensor_present; then
  HAVE_SENSOR=1
elif [ "$BUILD_ONLY" = 0 ] && [ "$FORCE" = 0 ]; then
  others="$(other_goodix)"
  if [ -n "$others" ]; then
    die "this driver is for the Goodix $VID:$PID sensor, but this machine has: $others
       Those need a different driver (see https://fprint.freedesktop.org/supported-devices.html
       and https://github.com/goodix-fp-linux-dev). Use --force to install anyway."
  fi
  die "no Goodix $VID:$PID fingerprint sensor found (check: lsusb | grep $VID).
       Use --build-only to just build, or --force to install anyway."
fi

# ------------------------------------------------------------ dependencies
. /etc/os-release 2>/dev/null || true
family=unknown
for id in ${ID:-} ${ID_LIKE:-}; do
  case "$id" in
    debian|ubuntu) family=debian; break ;;
    fedora|rhel|centos) family=fedora; break ;;
    arch|archlinux) family=arch; break ;;
    suse|opensuse|opensuse-tumbleweed|opensuse-leap) family=suse; break ;;
  esac
done

install_deps() {
  case "$family" in
    debian)
      as_root apt-get update -q
      as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        build-essential meson ninja-build pkg-config git ca-certificates \
        libglib2.0-dev libgusb-dev libssl-dev libopencv-dev fprintd libpam-fprintd ;;
    fedora)
      as_root dnf install -y -q gcc gcc-c++ meson ninja-build pkgconf-pkg-config git-core \
        glib2-devel libgusb-devel openssl-devel opencv-devel fprintd fprintd-pam ;;
    arch)
      as_root pacman -S --needed --noconfirm base-devel meson ninja pkgconf git \
        glib2 libgusb openssl opencv fprintd ;;
    suse)
      as_root zypper --non-interactive install gcc gcc-c++ meson ninja pkg-config git-core \
        glib2-devel libgusb-devel libopenssl-devel opencv-devel fprintd fprintd-pam ;;
    *)
      warn "unknown distribution (${PRETTY_NAME:-?}): install these yourself, then rerun with --no-deps:"
      info "C/C++ compiler, meson, ninja, pkg-config, and the development files of"
      info "glib-2.0, gusb, openssl and opencv4 (>= 4.5), plus fprintd and its PAM module"
      exit 1 ;;
  esac
}

if [ "$DO_BUILD" = 1 ] || [ "$BUILD_ONLY" = 1 ]; then
  if [ "$DO_DEPS" = 1 ]; then
    say "Installing build dependencies and fprintd (${PRETTY_NAME:-$family})"
    install_deps
  fi
  missing=()
  for t in meson ninja pkg-config cc c++; do command -v "$t" >/dev/null || missing+=("$t"); done
  for p in glib-2.0 gio-unix-2.0 gusb openssl opencv4; do
    pkg-config --exists "$p" 2>/dev/null || missing+=("$p (development files)")
  done
  [ ${#missing[@]} = 0 ] || die "missing: ${missing[*]}"
fi

# ------------------------------------------------------------------- build
if [ "$DO_BUILD" = 1 ]; then
  if [ ! -f "$SRC/meson.build" ]; then
    if [ -e "$ROOT/.git" ] && command -v git >/dev/null; then
      say "Fetching the driver source (git submodule)"
      git -C "$ROOT" submodule update --init libfprint-goodix
    else
      die "the driver source (libfprint-goodix/) is missing. A GitHub ZIP download leaves it
       out; download with:  git clone $REPO_URL"
    fi
  fi

  say "Building the driver (a few minutes the first time)"
  opts=(-Dbuildtype=debugoptimized -Ddrivers=goodixtls53x5 -Ddoc=false
        -Dgtk-examples=false -Dintrospection=false -Dudev_rules=disabled
        -Dudev_hwdb=disabled)
  if ! { [ -f "$BUILD/build.ninja" ] && meson configure "$BUILD" "${opts[@]}" >/dev/null 2>&1 \
         && ninja -C "$BUILD"; }; then
    rm -rf "$BUILD"
    meson setup "$BUILD" "$SRC" "${opts[@]}"
    ninja -C "$BUILD"
  fi

  say "Running the driver's tests"
  meson test -C "$BUILD" --print-errorlogs >"$BUILD/test-summary.txt" 2>&1 || {
    cat "$BUILD/test-summary.txt"; die "tests failed"; }
  grep -E "^(Ok|Fail|Skipped):" "$BUILD/test-summary.txt" | sed 's/^/    /' || true
fi

LIB="$BUILD/libfprint/libfprint-2.so.2.0.0"
SELFTEST="$BUILD/examples/goodix-selftest"
[ -f "$LIB" ] || die "no build found at $BUILD (run without --no-build)"

# fprintd must find every libfprint function it uses in this build.
find_fprintd() {
  local f p
  for f in /usr/lib/systemd/system/fprintd.service /lib/systemd/system/fprintd.service; do
    [ -r "$f" ] || continue
    p="$(sed -n 's/^ExecStart=//p' "$f" | head -1 | awk '{print $1}')"
    [ -x "$p" ] && { echo "$p"; return 0; }
  done
  for p in /usr/libexec/fprintd /usr/lib/fprintd /usr/lib/fprintd/fprintd; do
    [ -f "$p" ] && [ -x "$p" ] && { echo "$p"; return 0; }
  done
  return 1
}

say "Checking this build works with your fprintd"
FPRINTD="$(find_fprintd)" || die "fprintd is not installed (rerun without --no-deps, or install it)"
abi="$(LD_LIBRARY_PATH="$BUILD/libfprint" ldd -r "$FPRINTD" 2>&1 || true)"
if grep -q "undefined symbol" <<<"$abi"; then
  grep "undefined symbol" <<<"$abi" | sed 's/^/    /' >&2
  die "your fprintd ($FPRINTD) needs libfprint functions this build lacks; please report this at $REPO_URL/issues"
fi
grep -q "libfprint-2.so.2 => $BUILD/libfprint/" <<<"$abi" || die "fprintd does not pick up the new library:
$abi"
info "ok: $FPRINTD links against the new libfprint"

if [ "$BUILD_ONLY" = 1 ]; then
  say "Build OK: $LIB"
  info "nothing was installed (--build-only)"
  exit 0
fi

# ----------------------------------------------------- sensor self-test
first_install=1
[ -f "$DST/libfprint-2.so.2.0.0" ] && first_install=0
if [ "$first_install" = 1 ]; then
  cat <<EOF

Before the first use, please note:
  * The driver pairs the sensor with Linux by writing a new pairing key
    (PSK) into it. If you also use this fingerprint sensor in Windows
    (Windows Hello), it may stop working there.
  * It was developed and tested on a Dell XPS 15 7590 with Ubuntu 22.04
    (sensor firmware GF5288_HTSEC_APP_10020; GF5288_HTSEC_APP_100xx is
    accepted). Other laptops with the same $VID:$PID sensor should work; the
    next step checks yours before anything is installed.
EOF
  ask "Continue?" || { echo "Nothing was changed."; exit 1; }
fi

if [ "$HAVE_SENSOR" = 1 ]; then
  say "Testing the driver on your sensor (keep your finger OFF the sensor)"
  as_root systemctl stop fprintd 2>/dev/null || true   # frees the sensor
  if ! out="$(as_root env LD_LIBRARY_PATH="$BUILD/libfprint" "$SELFTEST" 45 2>/dev/null)"; then
    echo "$out" | sed 's/^/    /'
    case "$out" in
      *firmware*) info "Your sensor runs firmware this driver does not support yet." ;;
      *calibration*) info "Was a finger on the sensor? Keep it off and run ./install.sh again." ;;
    esac
    die "the driver could not start your sensor; nothing was installed. Please report
       the lines above at $REPO_URL/issues"
  fi
  echo "$out" | sed 's/^/    /'
fi

# ----------------------------------------------------------------- install
# The old install_fprintd.sh wrote override.conf with only our settings.
OLD_DROPIN="$DROPDIR/override.conf"
old_dropin_is_ours() {
  [ -f "$OLD_DROPIN" ] && grep -q "$DST" "$OLD_DROPIN" && ! grep -vE \
    "^(\[Service\]|Environment=LD_LIBRARY_PATH=$DST|Environment=G_MESSAGES_DEBUG=all|#.*|\s*)$" \
    "$OLD_DROPIN" >/dev/null
}
# Keep verbose logging if it was on before.
grep -qs "G_MESSAGES_DEBUG=all" "$DROPIN" && VERBOSE_LOG=1
old_dropin_is_ours && grep -q "G_MESSAGES_DEBUG=all" "$OLD_DROPIN" && VERBOSE_LOG=1

rollback() {
  warn "installation failed; restoring the previous state"
  if [ -f "$DST/libfprint-2.so.2.0.0.prev" ]; then
    as_root mv -f "$DST/libfprint-2.so.2.0.0.prev" "$DST/libfprint-2.so.2.0.0"
  else
    as_root rm -rf "$DST"
    as_root rm -f "$DROPIN"
  fi
  as_root systemctl daemon-reload
  as_root systemctl restart fprintd 2>/dev/null || true
}

say "Installing into $DST and pointing fprintd at it"
as_root install -d -m 0755 "$DST"
[ "$first_install" = 0 ] && as_root cp -f "$DST/libfprint-2.so.2.0.0" "$DST/libfprint-2.so.2.0.0.prev"
as_root install -m 0644 "$LIB" "$DST/libfprint-2.so.2.0.0"
as_root ln -sf libfprint-2.so.2.0.0 "$DST/libfprint-2.so.2"
as_root install -d -m 0755 "$DROPDIR"
{
  echo "# Written by goodix-5395-driver/install.sh ($REPO_URL)."
  echo "# Loads the libfprint with the goodixtls53x5 driver ahead of the distro one."
  echo "# Remove with ./uninstall.sh"
  echo "[Service]"
  echo "Environment=LD_LIBRARY_PATH=$DST"
  if [ "$VERBOSE_LOG" = 1 ]; then echo "Environment=G_MESSAGES_DEBUG=all"; fi
} | as_root tee "$DROPIN" >/dev/null
if old_dropin_is_ours; then
  as_root rm -f "$OLD_DROPIN"
  info "removed the old $OLD_DROPIN (replaced by $(basename "$DROPIN"))"
fi
as_root systemctl daemon-reload
as_root systemctl restart fprintd

# Verify: fprintd runs, loaded our library, and sees the sensor.
ok=0
for _ in $(seq 1 20); do
  if [ "$(systemctl is-active fprintd 2>/dev/null)" = active ]; then ok=1; break; fi
  sleep 0.5
done
if [ "$ok" = 1 ]; then
  pid="$(systemctl show -p MainPID --value fprintd)"
  as_root grep -q "$DST/libfprint-2.so" "/proc/$pid/maps" || ok=0
fi
if [ "$ok" = 1 ] && [ "$HAVE_SENSOR" = 1 ]; then
  fprintd-list "$(id -un)" 2>/dev/null | grep -q "53x5" || ok=0
fi
if [ "$ok" = 0 ]; then
  rollback
  die "fprintd did not come up with the new driver (see: journalctl -u fprintd -b)"
fi
as_root rm -f "$DST/libfprint-2.so.2.0.0.prev"
info "fprintd is running the new driver"

# ------------------------------------------------------ enroll and PAM
user="$(id -un)"
enrolled() { fprintd-list "$user" 2>/dev/null | grep -E "^ - #[0-9]+:" || true; }

if [ "$YES" = 0 ] && [ "$HAVE_SENSOR" = 1 ]; then
  if [ -n "$(enrolled)" ]; then
    say "Fingers already enrolled for $user:"
    enrolled | sed 's/^/    /'
  elif ask "Enroll your fingerprint now ($FINGER)?"; then
    cat <<EOF

    The sensor is in the power button: TOUCH it, don't press.
    About 30 touches. After each one, lift completely, then touch
    again with the finger shifted a little (centre, higher, lower, left,
    right, the tip, flatter) so the whole fingertip gets recorded.
    "enroll-retry-scan" just means: touch again.

EOF
    fprintd-enroll -f "$FINGER" || warn "enrollment did not finish; run: fprintd-enroll -f $FINGER"
  fi
fi

pam_enabled() {
  case "$family" in
    debian) grep -qs pam_fprintd /etc/pam.d/common-auth /etc/pam.d/sudo ;;
    fedora) authselect current 2>/dev/null | grep -q with-fingerprint ;;
    *) grep -qs pam_fprintd /etc/pam.d/system-auth /etc/pam.d/sudo /etc/pam.d/common-auth ;;
  esac
}

if [ "$YES" = 0 ] && [ -n "$(enrolled)" ]; then
  if pam_enabled; then
    say "Fingerprint login is already turned on"
  elif [ "$family" = debian ] && command -v pam-auth-update >/dev/null; then
    ask "Use your fingerprint for sudo, login and the lock screen (password still works)?" \
      && as_root pam-auth-update --enable fprintd
  elif [ "$family" = fedora ] && authselect current >/dev/null 2>&1; then
    ask "Use your fingerprint for sudo, login and the lock screen (password still works)?" \
      && as_root authselect enable-feature with-fingerprint
  else
    say "To use your fingerprint for sudo, add this as the first auth line of /etc/pam.d/sudo:"
    info "auth      sufficient      pam_fprintd.so"
  fi
fi

say "Done"
cat <<EOF
    Try it:        fprintd-verify      (touch the power button)
    Enroll more:   fprintd-enroll -f left-index-finger
    Update:        git pull && git submodule update && ./install.sh
    Uninstall:     ./uninstall.sh
    Problems:      journalctl -u fprintd -b    ($REPO_URL/issues)
EOF
