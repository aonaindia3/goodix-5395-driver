#!/usr/bin/env python3
"""Run fprintd-enroll / fprintd-verify with live cues read from the fprintd
journal, so you can see exactly when the sensor is armed, whether a touch
registered, and (on verify) the match scores.

  ./fp_live.py enroll                 # enroll right index finger
  ./fp_live.py verify [N]             # N verifies in a row (default 5)
  ./fp_live.py verify 10:index 10:other   # labelled rounds, summary per label
  ./fp_live.py replay SINCE UNTIL     # dry-run: parse a past journal window

Touch only after ">>> TOUCH NOW". A finger resting on the sensor while it
initialises makes calibration retry (up to ~30 s) until it is lifted.
Everything printed is also appended to fp_live.log next to this script.
"""
import os
import queue
import re
import subprocess
import sys
import threading
import time

NOISE = ("found 1 devices", "Device at /net", "Using device", "Listing enrolled",
         " - #")


LOG = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fp_live.log"),
           "a", buffering=1)


def say(msg):
    print(msg, flush=True)
    LOG.write(msg + "\n")


def enroll_stages():
    """Stages fprintd needs for a full enrollment (num-enroll-stages), or 0."""
    try:
        out = subprocess.run(
            ["gdbus", "call", "--system", "--dest", "net.reactivated.Fprint",
             "--object-path", "/net/reactivated/Fprint/Device/0", "--method",
             "org.freedesktop.DBus.Properties.Get", "net.reactivated.Fprint.Device",
             "num-enroll-stages"], capture_output=True, text=True, timeout=10).stdout
        return int(re.search(r"<(\d+)>", out).group(1))
    except Exception:
        return 0


class Cues:
    """Turns fprintd journal lines into short human cues."""

    def __init__(self):
        self.scores = []        # (score, raw inliers, scale) per enrolled image
        self.best = []          # best score per completed capture
        self.best_raw = []      # same, without the zoom (scale) check
        self.settle = 0

    def flush_scores(self):
        if self.scores:
            # the matcher stops at the first enrolled image that clears the
            # threshold, so a match is always the last score in the list
            thr, n = self.thr, len(self.scores)
            b = max(x[0] for x in self.scores)
            self.best.append(b)
            self.best_raw.append(max(x[1] for x in self.scores))
            if b >= thr:
                say(f"    MATCH on enrolled image #{n}, score {b} (need {thr})")
            else:
                say(f"    no match: best {b} over {n} enrolled images (need {thr})")
            for i, (sc, raw, scale) in enumerate(self.scores, 1):
                if raw >= thr and sc < thr:
                    say(f"    zoom check blocked image #{i}: {raw} points lined up,"
                        f" but only at zoom {scale:.2f} (old matcher: MATCH)")
            self.scores = []

    def line(self, s):
        m = re.search(r"sigfm score (\d+)/(\d+)(?: \(inliers (\d+), scale ([\d.]+)\))?", s)
        if m:
            sc = int(m.group(1))
            raw = int(m.group(3)) if m.group(3) else sc
            self.scores.append((sc, raw, float(m.group(4) or 0)))
            self.thr = int(m.group(2))
            return
        self.flush_scores()
        if "enroll stages changed to" in s:
            say(f"    (driver wants {s.rsplit(' ', 1)[-1]} enroll stages)")
        elif "SCAN_NUM_STATES entering state 1" in s:
            self.settle = 0
            say(">>> TOUCH NOW  (sensor armed)")
        elif "Image device reported finger status: on" in s:
            say("    touch seen...")
        elif "settle frame" in s:
            self.settle += 1
        elif "cleared gate" in s:
            blurry = "no frame cleared gate" in s
            say(f"    image taken after {self.settle} frame(s)"
                f"{' (none sharp, used best)' if blurry else ''}")
        elif "Image device captured an image" in s:
            say("    captured -- LIFT your finger")
        elif "Image device reported finger status: off" in s:
            say("    lifted")
        elif "transfer timed out" in s and "failed in state" in s:
            say("    !!! the sensor stopped responding (USB timeout)")
        elif "resetting it" in s:
            say("    (sensor was stuck -- driver reset it, carrying on)")
        elif "discarding stale finger event" in s:
            say("    (ignored a leftover touch event)")
        elif "calibration unstable" in s and "reusing the calibration" in s:
            say("    (finger already on the sensor -- scanning it as it is)")
        elif "calibration unstable" in s and "retry 1/" in s:
            say("    (finger on the sensor? lift it -- calibration retrying)")
        elif "failed in state" in s and "calibration failed" in s:
            say("    !!! calibration failed: the finger stayed on the sensor ~30 s;"
                " keep it OFF until TOUCH NOW")
        elif "failed in state" in s and "cancelled" not in s:
            say(f"    !!! driver error: {s.split('error:', 1)[-1].strip()}")


def pump(cmd, tag, q):
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, bufsize=1)
    threading.Thread(target=lambda: [q.put((tag, l.rstrip("\n"))) for l in p.stdout]
                     + [q.put((tag, None))], daemon=True).start()
    return p


def run_tool(cmd, cues, q, j, stages=0):
    """Run one fprintd tool to completion, interleaving its output with cues."""
    tool = pump(cmd, "tool", q)
    passed = 0
    done_at = None
    while True:
        try:
            tag, s = q.get(timeout=0.2)
        except queue.Empty:
            if done_at and time.monotonic() - done_at > 1.0:
                break  # let trailing journal lines (scores) arrive
            continue
        if tag == "journal":
            cues.line(s)
        elif s is None:
            done_at = time.monotonic()
        elif not any(n in s for n in NOISE):
            say(f"  [{cmd[0]}] {s}")
            if "enroll-stage-passed" in s:
                passed += 1
                left = f", {stages - passed} to go" if stages else ""
                say(f"    === stage {passed}{'/' + str(stages) if stages else ''} done{left}")
            elif "enroll-retry" in s or "enroll-swipe" in s or "enroll-finger" in s:
                say("    (that touch didn't count -- touch again)")
    cues.flush_scores()
    return tool.wait()


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    cues = Cues()
    if mode == "replay":
        out = subprocess.run(["journalctl", "-u", "fprintd", "--no-pager", "-o", "cat",
                              "--since", sys.argv[2], "--until", sys.argv[3]],
                             capture_output=True, text=True).stdout
        for s in out.splitlines():
            cues.line(s)
        cues.flush_scores()
        return
    if mode not in ("enroll", "verify"):
        sys.exit(__doc__)

    say(f"\n##### {time.strftime('%Y-%m-%d %H:%M:%S')} fp_live {' '.join(sys.argv[1:])}")
    q = queue.Queue()
    j = pump(["journalctl", "-u", "fprintd", "-f", "-n", "0", "-o", "cat"], "journal", q)
    time.sleep(0.7)  # journal follower must be live before fprintd starts
    try:
        if mode == "enroll":
            say("Enrolling. The first touch may be a duplicate check; then one touch"
                " per stage.\nShift the finger slightly between touches"
                " (centre, up, down, left, right, tip, flat).")
            stages = enroll_stages()
            if stages:
                say(f"{stages} stages to complete. No time limit: take a break whenever"
                    " you like, the sensor waits for you.")
            run_tool(["fprintd-enroll", "-f", "right-index-finger"], cues, q, j, stages)
        else:
            labels = []
            for a in sys.argv[2:] or ["5"]:
                k, _, lab = a.partition(":")
                labels += [lab] * int(k)
            n, got = len(labels), []
            for i, lab in enumerate(labels, 1):
                if lab and (i == 1 or labels[i - 2] != lab):
                    say(f"\n######## next rounds: use your {lab.upper()} ########")
                say(f"--- verify {i}/{n}" + (f"  ({lab})" if lab else ""))
                before = len(cues.best)
                run_tool(["fprintd-verify", "-f", "right-index-finger"], cues, q, j)
                if len(cues.best) > before:
                    got.append((lab, cues.best[-1], cues.best_raw[-1]))
                # short pause so rounds stay distinct (calibration now retries if
                # the finger is still down when the next round starts)
                time.sleep(1.0)
            thr = getattr(cues, "thr", 5)
            for lab in dict.fromkeys(labels):
                sc = [b for l, b, _ in got if l == lab]
                raw = [r for l, _, r in got if l == lab]
                if not sc:
                    continue
                acc = sum(b >= thr for b in sc)
                say(f"{lab or 'all'}: {acc}/{len(sc)} matched; best scores {sc}")
                if raw != sc:
                    say(f"{' ' * len(lab or 'all')}  without zoom check: {raw}")
    finally:
        j.terminate()


if __name__ == "__main__":
    main()
