#!/usr/bin/env bash
# Hardware validation of the improved SIGFM matcher.
#   1. Enroll finger A into slot 0 (12 touches).
#   2. Verify slot 0 touching finger A  -> expect MATCH   (sigfm score >= 5).
#   3. Verify slot 0 touching finger B  -> expect NO MATCH (sigfm score < 5).
# The template is keyed by finger slot, so touching a different physical finger
# on the same slot is exactly the impostor test.

set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)/libfprint-goodix"
export LD_LIBRARY_PATH="$REPO/build/libfprint"
export G_MESSAGES_DEBUG=all
ENROLL="$REPO/build/examples/enroll"
VERIFY="$REPO/build/examples/verify"
WORK="$(mktemp -d)"; cd "$WORK"        # test-storage.variant lands here
trap 'rm -rf "$WORK"' EXIT

hr(){ printf '=%.0s' {1..64}; echo; }
scores(){ grep -oE 'sigfm score [0-9-]+/[0-9]+' "$1" | sed 's/^/      /' || true; }

hr; echo "STEP 1/3  ENROLL finger A into slot 0 (touch the SAME finger ~12x)"; hr
echo "  When it says 'Scan your finger now', press & release finger A repeatedly."
echo "  (live output below; only 'Enroll stage N of 12' lines matter)"; echo
# Stream live so you can see prompts/progress; filter the firehose to useful lines.
printf '0\nn\n' | stdbuf -oL -eL "$ENROLL" 2>&1 \
  | stdbuf -oL tee enroll.log \
  | grep --line-buffered -E 'Scan your finger|Enroll stage|Yay|MATCH|Failed|Enroll failed|save failed|error' \
  | sed 's/^/  /'
rc=${PIPESTATUS[1]}
if [ "$rc" -ne 0 ]; then
  echo "  !! Enrollment failed (rc=$rc). sigfm scores seen:"; scores enroll.log
  echo "  Try again; make sure the finger fully covers the sensor."; exit 1
fi
echo "  Enrollment OK."; echo

verify_step(){ # $1=logfile
  printf '0\nn\n' | stdbuf -oL -eL "$VERIFY" 2>&1 \
    | stdbuf -oL tee "$1" \
    | grep --line-buffered -E 'Scan your finger|sigfm score|MATCH|not matched|Loading' \
    | sed 's/^/  /'
}

hr; echo "STEP 2/3  VERIFY touching finger A (SAME finger)  -> expect MATCH"; hr
read -r -p "  Press ENTER, then touch & hold finger A... " _
verify_step verifyA.log
if grep -qx 'MATCH!' verifyA.log; then echo "  RESULT: MATCH  (correct)"; A=ok
else echo "  RESULT: NO MATCH  (unexpected for same finger)"; A=bad; fi
echo

hr; echo "STEP 3/3  VERIFY touching finger B (DIFFERENT finger)  -> expect NO MATCH"; hr
read -r -p "  Press ENTER, then touch & hold a DIFFERENT finger B... " _
verify_step verifyB.log
if grep -qx 'NO MATCH!' verifyB.log; then echo "  RESULT: NO MATCH  (correct - impostor rejected)"; B=ok
else echo "  RESULT: MATCH  (FALSE ACCEPT - bad)"; B=bad; fi
echo

hr
echo "SUMMARY:  same-finger=${A:-?}   different-finger=${B:-?}"
if [ "${A:-}" = ok ] && [ "${B:-}" = ok ]; then echo "  >>> DISCRIMINATION WORKS. <<<"
else echo "  Needs another look — copy this output back to Claude."; fi
hr
