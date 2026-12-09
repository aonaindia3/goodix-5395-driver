#!/usr/bin/env bash
# Settling-capture tuning + validation harness (steps 3-4 of the settling rework).
#
# Runs img-capture -- which now drives the new SCAN_SETTLE loop -- directly
# against our FRESHLY BUILT libfprint (NOT the installed fprintd daemon, so your
# login/sudo are untouched). For each placement scenario it captures:
#   * the per-frame "settle frame ..." debug lines = the coverage TRAJECTORY
#   * the dumped best frame (via GX_DUMP)
# The trajectories are what we use to set GX_NOISE_FLOOR + the placement gate.
#
# Usage:  ./tune_settle.sh          (no sudo -- uaccess ACL grants the device)
# Output: ./tune/<label>.log  + ./tune/<label>.pgm
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)/libfprint-goodix"
IMGCAP="$REPO/build/examples/img-capture"
export LD_LIBRARY_PATH="$REPO/build/libfprint"
export G_MESSAGES_DEBUG=all           # let the driver's fp_dbg lines through

[ -x "$IMGCAP" ] || { echo "build img-capture first: ninja -C $REPO/build"; exit 1; }

OUT="$(pwd)/tune"
mkdir -p "$OUT"

run_one () {
  local label="$1" prompt="$2"
  echo "------------------------------------------------------------"
  echo ">>> $label"
  echo "    $prompt"
  read -r -p "    press ENTER, then touch (keep touching until it prints, THEN lift)... " _
  local log="$OUT/${label}.log"
  local dump="$OUT/${label}.d"
  rm -rf "$dump"; mkdir -p "$dump"
  GX_DUMP="$dump" timeout 30 "$IMGCAP" "$OUT/${label}.pgm" >"$log" 2>&1 || true
  # keep the dumped best frame next to the log for offline inspection
  local f; f="$(ls "$dump"/frame_*.pgm 2>/dev/null | head -1)"
  [ -n "$f" ] && mv "$f" "$OUT/${label}_best.pgm"
  rm -rf "$dump"
  echo "    --- settle trajectory ---"
  if grep -qE "settle (frame|done)" "$log"; then
    grep -E "settle (frame|done)" "$log" | sed 's/^/    /'
  else
    echo "    (no settle lines -- touch was missed; log tail:)"
    tail -3 "$log" | sed 's/^/      /'
  fi
  echo
}

echo "=== Settling-capture tuning session ==="
echo "REST & WIGGLE  = drop your finger loosely and slide it to the centre over"
echo "                 ~2s. Do NOT press precisely first -- that's the whole point."
echo "FIRM           = press well-centred and hold still."
echo "EDGE           = deliberately graze a corner/edge (should score LOW)."
echo

for i in 1 2 3 4 5; do
  run_one "wiggle_$i" "REST & WIGGLE into the centre over ~2 seconds"
done
for i in 1 2 3; do
  run_one "firm_$i" "Firm, well-CENTRED press; hold still"
done
for i in 1 2; do
  run_one "edge_$i" "Deliberate EDGE/CORNER graze (expect low coverage)"
done

echo "Done. Logs + best frames in $OUT"
echo "Tell Claude: tuning logs are in $OUT"
