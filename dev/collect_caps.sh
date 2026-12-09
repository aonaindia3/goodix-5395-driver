#!/usr/bin/env bash
# Collect a labeled set of Goodix 53x5 capture frames for offline matcher tuning.
# Each touch -> one processed 108x88 P5 frame in caps/<label>_NN.pgm
#
# Usage:   ./collect_caps.sh [N_per_finger] [label1 label2 ...]
# Example: ./collect_caps.sh 8 rindex rmiddle lindex
#
# NOTE: img-capture ALWAYS exits nonzero in this build (its ret_value is never
# set to success), so we ignore its exit code entirely and judge success purely
# by whether a frame was dumped via GX_DUMP.

set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)/libfprint-goodix"
IMGCAP="$REPO/build/examples/img-capture"
export LD_LIBRARY_PATH="$REPO/build/libfprint"

N="${1:-8}"; shift || true
LABELS=("$@")
[ ${#LABELS[@]} -eq 0 ] && LABELS=(fingerA fingerB)

OUT="$(pwd)/caps"
TMP="$(mktemp -d)"
mkdir -p "$OUT"
trap 'rm -rf "$TMP"' EXIT

echo "Collecting $N captures each for: ${LABELS[*]}"
echo "Output -> $OUT"
echo

for label in "${LABELS[@]}"; do
  echo "============================================================"
  echo ">>> FINGER: $label  (capture the SAME finger $N times)"
  echo "============================================================"
  got=0
  tries=0
  while [ "$got" -lt "$N" ]; do
    read -r -p "  [$label] capture $((got+1))/$N -- press ENTER, then touch & hold the sensor... " _
    rm -f "$TMP"/frame_*.pgm
    # Ignore exit code (always nonzero); 60s guard so a missed touch can't hang.
    GX_DUMP="$TMP" timeout 60 "$IMGCAP" "$TMP/out.pgm" >"$TMP/log.txt" 2>&1
    frame="$(ls "$TMP"/frame_*.pgm 2>/dev/null | head -1)"
    if [ -n "$frame" ]; then
      dest="$OUT/${label}_$(printf '%02d' "$got").pgm"
      mv "$frame" "$dest"
      echo "      OK -> $dest"
      got=$((got+1))
    else
      echo "      no frame captured -- retry (touch a bit sooner/firmer). Log tail:"
      tail -4 "$TMP/log.txt" | sed 's/^/        /'
    fi
    tries=$((tries+1))
    [ "$tries" -gt "$((N*4))" ] && { echo "      too many retries for $label, moving on"; break; }
  done
  echo
done

echo "Done. Collected:"
ls -1 "$OUT"/*.pgm 2>/dev/null | sed 's/^/  /'
echo
echo "Now tell Claude: captures are in $OUT"
