#!/usr/bin/env bash
# Measure whether sharpest-frame settling improves the SLOPPY-placement match
# rate. Uses the example enroll/verify binaries against our freshly-built
# libfprint -- does NOT touch the fprintd daemon, so login/sudo stay as they are.
#
#   1. Enroll ONE finger, 12 touches, placed PRECISELY/consistently (good template).
#   2. Verify that finger N times with SLOPPY placement (drop + wiggle to centre).
#   3. Verify it a few times PRECISELY as a control.
# Reports match rate + the driver's per-touch sharp score and the sigfm score.
#
# Usage: ./test_sloppy.sh [sloppy_count] [precise_count]   (no sudo)
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)/libfprint-goodix"
export LD_LIBRARY_PATH="$REPO/build/libfprint"
export G_MESSAGES_DEBUG=all
ENROLL="$REPO/build/examples/enroll"
VERIFY="$REPO/build/examples/verify"
NSLOPPY="${1:-8}"; NPRECISE="${2:-3}"
WORK="$(mktemp -d)"; cd "$WORK"
trap 'rm -rf "$WORK"' EXIT

hr(){ printf '=%.0s' {1..64}; echo; }

hr; echo "STEP 1  ENROLL (12 touches, place PRECISELY + consistently)"; hr
echo "  Build the best template you can: same spot, firm, each touch."
printf '0\nn\n' | stdbuf -oL -eL "$ENROLL" 2>&1 \
  | stdbuf -oL tee enroll.log \
  | grep --line-buffered -E 'Scan your finger|Enroll stage|Yay|Enroll failed|save failed' \
  | sed 's/^/  /'
if ! grep -q 'Yay' enroll.log && ! grep -q 'Enroll stage 12' enroll.log; then
  echo "  !! enrollment may have failed -- check above. Continuing anyway."; fi
echo

# one verify run -> prints RESULT + sharp of submitted frame + sigfm score
one_verify(){ # $1 = tag
  local log="v_$1.log"
  printf '0\nn\n' | stdbuf -oL -eL "$VERIFY" 2>&1 | tee "$log" >/dev/null
  local res sharp sig
  if grep -qx 'MATCH!' "$log"; then res=MATCH; elif grep -qx 'NO MATCH!' "$log"; then res="no match"; else res="?"; fi
  sharp="$(grep -oE 'submitting( best)?[^)]*sharp=[0-9.]+' "$log" | grep -oE 'sharp=[0-9.]+' | tail -1)"
  [ -z "$sharp" ] && sharp="$(grep -oE 'cleared gate \(sharp=[0-9.]+' "$log" | grep -oE 'sharp=[0-9.]+' | tail -1)"
  sig="$(grep -oE 'sigfm score [0-9-]+/[0-9]+' "$log" | tail -1)"
  printf '  %-10s %-9s  %-12s  %s\n' "$1" "$res" "${sharp:-sharp=?}" "${sig:-}"
  [ "$res" = MATCH ] && return 0 || return 1
}

hr; echo "STEP 2  $NSLOPPY SLOPPY verifies (drop loosely, wiggle to the centre)"; hr
sok=0
for i in $(seq 1 "$NSLOPPY"); do
  read -r -p "  sloppy $i/$NSLOPPY: ENTER, then DROP + WIGGLE, hold until it prints... " _
  one_verify "sloppy$i" && sok=$((sok+1))
done
echo

hr; echo "STEP 3  $NPRECISE PRECISE verifies (control: same spot as enroll)"; hr
pok=0
for i in $(seq 1 "$NPRECISE"); do
  read -r -p "  precise $i/$NPRECISE: ENTER, then place PRECISELY... " _
  one_verify "precise$i" && pok=$((pok+1))
done
echo

hr
echo "RESULT:  sloppy  $sok/$NSLOPPY matched     precise  $pok/$NPRECISE matched"
echo "Tell Claude these numbers (and paste any lines you want me to see)."
