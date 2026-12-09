#!/usr/bin/env python3
"""Hardware tests for the Goodix 53x5 driver. No finger needed.

Runs the driver against the real sensor and checks how sessions start, wait,
get cancelled, fail and recover. Keep your finger OFF the sensor while it runs.

  hwtest.py                  test the freshly built library (_build, as made by ./install.sh)
  hwtest.py --installed      test the installed library instead
  hwtest.py --fprintd        also test the installed driver through fprintd
                             (needs an enrolled finger; nothing is touched)
  hwtest.py -k calib         only tests whose name contains "calib"
  hwtest.py --list           list the tests

Uses the driver's test hooks (GX_TEST_USB_RESET, GX_TEST_CALIB_FAIL) to force
failure paths that are otherwise rare, and GX_TEST_FAKE_TOUCH to run the
capture, enroll and verify pipeline on real sensor sessions with a synthetic
finger. The hooks only work for non-root processes, never inside fprintd. Logs of failed tests are kept in
$XDG_RUNTIME_DIR/goodix-hwtest/. Never writes images anywhere.
"""
import argparse
import hashlib
import os
import re
import signal
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "_build")  # what ./install.sh builds
BUILD_LIB = os.path.join(BUILD, "libfprint")
INSTALLED_LIB = "/usr/local/lib/goodix-fprint"
CAPTURE = os.path.join(BUILD, "examples", "img-capture")
ENROLL = os.path.join(BUILD, "examples", "enroll")
VERIFY = os.path.join(BUILD, "examples", "verify")
REENTRANT = os.path.join(BUILD, "examples", "reentrant-cancel")
LOGDIR = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "goodix-hwtest")
USB_ID = "27c6:5395"

ARMED = "SCAN_NUM_STATES entering state 1"     # sensor waiting for a finger
DEACTIVATED = "Image device deactivation completed"
CLOSED = "Image device close completed"
# Lines that must never appear. Expected warnings: the capture example's own
# "Error capturing data: Operation was cancelled" after a cancel, and
# libfprint failing to switch off USB persist -- a root-only sysfs write that
# fprintd (root) does on every open; a USB reset restores the kernel default,
# so later non-root test sessions can't, which is harmless.
BAD = re.compile(r"CRITICAL|assertion|should not happen|disconnected|"
                 r"session error|leaving sensor idle failed|Segmentation|"
                 r"WARNING \*\*: [0-9:.]+: (?!Error capturing data: Operation was cancelled"
                 r"|Failed to disable USB persist)")


LAST_RUN = None  # most recent session, for saving the log of a failed test


class Run:
    """One img-capture process with its log collected line by line."""

    def __init__(self, lib, env=None, prog=CAPTURE, stdin=None, args=()):
        global LAST_RUN
        LAST_RUN = self
        self.lines = []
        self.eof = False
        self.cond = threading.Condition()
        e = dict(os.environ, LD_LIBRARY_PATH=lib, G_MESSAGES_DEBUG="all")
        e.update(env or {})
        # Programs run in the private runtime dir: img-capture's image, the
        # examples' print storage and verify.pgm land there and are deleted
        # afterwards (with the fake-touch hook they hold synthetic patterns).
        self.out = os.path.join(LOGDIR, "discard.pgm")
        self.t0 = time.monotonic()
        argv = [prog, self.out] if prog == CAPTURE else [prog, *args]
        self.p = subprocess.Popen(argv, env=e, text=True, cwd=LOGDIR,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, errors="replace")
        if stdin is not None:
            self.p.stdin.write(stdin)
        self.p.stdin.close()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.p.stdout:
            with self.cond:
                self.lines.append((time.monotonic() - self.t0, line.rstrip("\n")))
                self.cond.notify_all()
        with self.cond:
            self.eof = True
            self.cond.notify_all()

    def wait_for(self, text, timeout):
        """Seconds since start when `text` appeared, or None."""
        end = time.monotonic() + timeout
        with self.cond:
            while True:
                for t, l in self.lines:
                    if text in l:
                        return t
                left = end - time.monotonic()
                if left <= 0 or self.eof:
                    return None
                self.cond.wait(min(left, 0.2))

    def cancel(self, timeout=3.0):
        """Ctrl-C (cancels the capture like fprintd does); seconds to exit or None."""
        t = time.monotonic()
        self.p.send_signal(signal.SIGINT)
        return self.finish(timeout, t)

    def finish(self, timeout, since=None):
        since = since or time.monotonic()
        try:
            self.p.wait(timeout)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.wait()
            return None
        with self.cond:  # let the reader drain the pipe
            self.cond.wait_for(lambda: self.eof, 2.0)
        self.had_output = os.path.exists(self.out)
        if self.had_output:
            os.unlink(self.out)
        return time.monotonic() - since

    def count(self, text):
        return sum(text in l for _, l in self.lines)

    def bad(self, allow=()):
        return [l for _, l in self.lines
                if BAD.search(l) and not any(a in l for a in allow)]

    def text(self):
        return "\n".join(f"{t:7.3f} {l}" for t, l in self.lines)


class Failed(Exception):
    pass


def check(cond, what):
    if not cond:
        raise Failed(what)


def clean_session(r, exit_s, what="cancel", allow=(), sessions=1):
    check(exit_s is not None, f"process did not exit after {what} (hung)")
    check(r.count(DEACTIVATED) == sessions,
          f"expected {sessions} clean deactivation(s), saw {r.count(DEACTIVATED)}")
    check(r.count(CLOSED) == 1, "device not closed")
    bad = r.bad(allow)
    check(not bad, "error lines in log:\n      " + "\n      ".join(bad[:5]))


# ---------------------------------------------------------------- tests
def t_arm_and_cancel(lib):
    """5x: start a session, wait until armed, cancel; must stop fast and clean."""
    for i in range(5):
        r = Run(lib)
        armed = r.wait_for(ARMED, 15)
        check(armed is not None, f"round {i + 1}: never armed")
        exit_s = r.cancel()
        clean_session(r, exit_s)
        check(exit_s < 1.5, f"round {i + 1}: cancel took {exit_s:.2f}s")
        yield f"round {i + 1}: armed after {armed:.2f}s, stopped {exit_s * 1000:.0f} ms after cancel", r


def t_long_wait(lib):
    """Armed for 45 s (old driver gave up at 30 s), then cancel."""
    r = Run(lib)
    check(r.wait_for(ARMED, 15) is not None, "never armed")
    time.sleep(45)
    check(r.p.poll() is None, "session ended by itself while waiting")
    check(not r.wait_for("failed in state", 0.1), "a state failed during the wait")
    exit_s = r.cancel()
    clean_session(r, exit_s)
    yield f"still waiting after 45 s, stopped {exit_s * 1000:.0f} ms after cancel", r


def t_calib_retry(lib):
    """Calibration unstable 3 times (finger on the sensor): retries, then arms."""
    r = Run(lib, {"GX_TEST_CALIB_FAIL": "3"})
    armed = r.wait_for(ARMED, 15)
    check(armed is not None, "never armed")
    n = r.count("calibration unstable")
    check(n == 3, f"expected 3 retries, saw {n}")
    exit_s = r.cancel()
    clean_session(r, exit_s)
    yield f"3 retries, armed after {armed:.2f}s", r


def t_calib_give_up(lib):
    """Calibration never stabilises: gives up after 75 tries (~30 s), clearly."""
    r = Run(lib, {"GX_TEST_CALIB_FAIL": "999"})
    exit_s = r.finish(60)
    check(exit_s is not None, "hung instead of giving up")
    check(r.p.returncode != 0, "reported success")
    n = r.count("calibration unstable")
    check(n == 74, f"expected 74 retries, saw {n}")
    check(r.wait_for("calibration failed 75 times", 0.1) is not None, "no give-up message")
    check(r.wait_for(ARMED, 0.1) is None, "armed anyway")
    check(r.count(CLOSED) == 1, "device not closed")
    bad = [l for l in r.bad() if "Error capturing data" not in l]
    check(not bad, "error lines:\n      " + "\n      ".join(bad[:5]))
    yield f"gave up after 74 retries in {r.lines[-1][0]:.1f}s", r


def t_cancel_during_calib_retry(lib):
    """Cancel while calibration retries: stops within one retry step."""
    r = Run(lib, {"GX_TEST_CALIB_FAIL": "99"})
    check(r.wait_for("retry 2/", 15) is not None, "retries never started")
    exit_s = r.cancel()
    check(exit_s is not None, "hung after cancel")
    check(exit_s < 1.0, f"cancel took {exit_s:.2f}s")
    check(r.wait_for("activation cancelled", 0.1) is not None, "not reported as cancelled")
    check(r.count(CLOSED) == 1, "device not closed")
    bad = [l for l in r.bad() if "Error capturing data" not in l]
    check(not bad, "error lines:\n      " + "\n      ".join(bad[:5]))
    yield f"stopped {exit_s * 1000:.0f} ms after cancel", r


def t_usb_reset_recovery(lib):
    """Sensor stops answering at start-up: driver resets it and carries on."""
    r = Run(lib, {"GX_TEST_USB_RESET": "1"})
    armed = r.wait_for(ARMED, 20)
    check(r.wait_for("resetting it", 0.1) is not None, "no reset attempted")
    check(armed is not None, "never armed after the reset")
    exit_s = r.cancel()
    clean_session(r, exit_s, allow=("sensor not answering (simulated hang); resetting it",))
    yield f"reset, then armed after {armed:.2f}s", r


def t_recovers_after_failures(lib):
    """A normal session right after the failure tests still works."""
    yield from t_arm_and_cancel_once(lib)


def t_arm_and_cancel_once(lib):
    r = Run(lib)
    armed = r.wait_for(ARMED, 15)
    check(armed is not None, "never armed")
    exit_s = r.cancel()
    clean_session(r, exit_s)
    yield f"armed after {armed:.2f}s, stopped cleanly", r


# The example programs' own chatter: empty print storage on first use, and an
# extra stdin read after the finger choice.
EXAMPLE_NOISE = ("Error loading storage, assuming it is empty",
                 "EOF encountered while reading a character")


def scratch_clean():
    for f in ("test-storage.variant", "verify.pgm", "enrolled.pgm", "discard.pgm"):
        path = os.path.join(LOGDIR, f)
        if os.path.exists(path):
            os.unlink(path)


def t_fake_capture(lib):
    """Synthetic touch: capture, settle, build image, lift, close (no finger)."""
    r = Run(lib, {"GX_TEST_FAKE_TOUCH": "21"})
    exit_s = r.finish(20)
    check(exit_s is not None, "hung")
    check(r.wait_for("fake touch 1", 0.1) is not None, "fake touch hook inactive")
    check(r.wait_for("cleared gate", 0.1) is not None, "synthetic frame did not clear the settle gate")
    check(r.had_output, "no image produced")
    clean_session(r, 0.0)
    yield f"image captured and session closed in {r.lines[-1][0]:.1f}s", r


def t_cancel_during_lift(lib):
    """Cancel while waiting for the finger to lift: stops fast and clean."""
    r = Run(lib, {"GX_TEST_FAKE_TOUCH": "21"})
    check(r.wait_for("captured an image", 15) is not None, "no image")
    check(r.wait_for("OFF_NUM_STATES entering state 1", 2) is not None, "lift wait never started")
    exit_s = r.cancel()
    clean_session(r, exit_s)
    check(exit_s < 1.0, f"cancel took {exit_s:.2f}s")
    yield f"stopped {exit_s * 1000:.0f} ms after cancel", r


def t_cancel_during_settle(lib):
    """Cancel while the finger settles: stops fast, sensor left idle."""
    r = Run(lib, {"GX_TEST_FAKE_GRAZE": "1"})
    check(r.wait_for("settle frame 3 ", 15) is not None, "settle loop never ran")
    exit_s = r.cancel()
    clean_session(r, exit_s)
    check(exit_s < 1.0, f"cancel took {exit_s:.2f}s")
    yield f"stopped {exit_s * 1000:.0f} ms after cancel, sensor put to sleep", r


def reentrant(lib, mode, env):
    r = Run(lib, env, prog=REENTRANT, args=(mode, "300"))
    exit_s = r.finish(40)
    check(exit_s is not None, "hung")
    check(r.wait_for("DEADLOCK", 0.1) is None, "deadlock: the cancelled action never ended")
    check(r.p.returncode == 0 and r.wait_for("closed cleanly", 0.1) is not None,
          f"did not close cleanly (exit {r.p.returncode})")
    bad = r.bad()
    check(not bad, "error lines:\n      " + "\n      ".join(bad[:5]))
    return r


def t_reentrant_cancel(lib):
    """Cancel like fprintd does when its client vanishes (spin until done)."""
    r = reentrant(lib, "wait", {})
    yield "while waiting for a finger: ended and closed cleanly", r
    r = reentrant(lib, "lift", {"GX_TEST_FAKE_TOUCH": "21"})
    yield "while waiting for the lift: ended and closed cleanly", r


def t_fake_enroll_verify(lib):
    """Enroll a synthetic finger (3 stages), verify it and a different one."""
    scratch_clean()
    try:
        r = Run(lib, {"GX_TEST_FAKE_TOUCH": "21", "GX_TEST_ENROLL_STAGES": "3"},
                prog=ENROLL, stdin="6\n")
        exit_s = r.finish(40)
        check(exit_s is not None, "enroll hung")
        check(r.p.returncode == 0 and r.wait_for("Enroll stage 3 of 3 passed", 0.1) is not None,
              "enrollment did not complete")
        # The last stage ends the session while the lift wait is still running:
        # the path that used to close the device under a pending transfer.
        check(r.wait_for("letting the running finger-lift step end first", 0.1) is not None,
              "end-of-enrollment-during-lift path not exercised")
        clean_session(r, exit_s, allow=EXAMPLE_NOISE)
        check(os.path.exists(os.path.join(LOGDIR, "test-storage.variant")), "print not saved")
        yield "enrolled in 3 stages, saved (ended during the lift wait, cleanly)", r

        for finger, want in (("21", "MATCH!"), ("77", "NO MATCH!")):
            r = Run(lib, {"GX_TEST_FAKE_TOUCH": finger}, prog=VERIFY, stdin="6\nn\n")
            exit_s = r.finish(40)
            check(exit_s is not None, "verify hung")
            got = "NO MATCH!" if r.wait_for("NO MATCH!", 0.1) is not None else \
                  "MATCH!" if r.wait_for("MATCH!", 0.1) is not None else "nothing"
            check(got == want, f"synthetic finger {finger}: expected {want}, got {got}")
            clean_session(r, exit_s, allow=EXAMPLE_NOISE)
            scores = re.findall(r"sigfm score (\d+)/", "\n".join(l for _, l in r.lines))
            yield f"verify synthetic finger {finger}: {got} (scores {', '.join(scores)})", r

        # Two verifies in one process; the second session's calibration is
        # unstable (finger left resting): it must reuse the first one's.
        r = Run(lib, {"GX_TEST_FAKE_TOUCH": "21", "GX_TEST_CALIB_FAIL": "99:2"},
                prog=VERIFY, stdin="6\ny\nn\n")
        exit_s = r.finish(40)
        check(exit_s is not None, "verify hung")
        check(r.wait_for("reusing the calibration", 0.1) is not None,
              "second session did not reuse the calibration")
        check(r.count("calibration unstable") == 1, "retried instead of reusing")
        check(r.count("MATCH!") - r.count("NO MATCH!") == 2,
              "expected a match in both sessions")
        clean_session(r, exit_s, allow=EXAMPLE_NOISE, sessions=2)
        yield "resting finger on the next attempt: calibration reused, matched", r
    finally:
        scratch_clean()


TESTS = [
    ("arm_and_cancel", t_arm_and_cancel),
    ("calib_retry", t_calib_retry),
    ("calib_give_up", t_calib_give_up),
    ("cancel_during_calib_retry", t_cancel_during_calib_retry),
    ("usb_reset_recovery", t_usb_reset_recovery),
    ("recovers_after_failures", t_recovers_after_failures),
    ("fake_capture", t_fake_capture),
    ("cancel_during_lift", t_cancel_during_lift),
    ("cancel_during_settle", t_cancel_during_settle),
    ("reentrant_cancel", t_reentrant_cancel),
    ("fake_enroll_verify", t_fake_enroll_verify),
    ("long_wait", t_long_wait),
]


# ---------------------------------------------------------------- fprintd
def journal_cursor():
    out = subprocess.run(["journalctl", "-u", "fprintd", "-n", "0", "--show-cursor",
                          "--no-pager"], capture_output=True, text=True).stdout
    m = re.search(r"-- cursor: (\S+)", out)
    return m.group(1) if m else None


def journal_since(cursor):
    args = ["journalctl", "-u", "fprintd", "--no-pager", "-o", "cat"]
    args += ["--after-cursor", cursor] if cursor else ["--since", "-2min"]
    return subprocess.run(args, capture_output=True, text=True).stdout.splitlines()


def wait_journal(cursor, text, timeout):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if any(text in l for l in journal_since(cursor)):
            return True
        time.sleep(0.25)
    return False


def t_fprintd_cancel(_lib):
    """3x through fprintd: start a verify, end the client once armed."""
    for i in range(3):
        cur = journal_cursor()
        p = subprocess.Popen(["fprintd-verify"], stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        try:
            check(wait_journal(cur, ARMED, 15), f"round {i + 1}: fprintd never armed the sensor")
        finally:
            p.send_signal(signal.SIGINT)
            try:
                p.wait(5)
            except subprocess.TimeoutExpired:
                p.kill()
        check(wait_journal(cur, DEACTIVATED, 5), f"round {i + 1}: no clean deactivation")
        check(wait_journal(cur, CLOSED, 8), f"round {i + 1}: fprintd did not release the device")
        lines = journal_since(cur)
        bad = [l for l in lines if BAD.search(l)]
        check(not bad, "error lines:\n      " + "\n      ".join(bad[:5]))
        yield f"round {i + 1}: armed, cancelled, device released", None
        time.sleep(1)


# ---------------------------------------------------------------- main
def md5(path):
    with open(path, "rb") as f:
        return hashlib.md5(f.read()).hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--installed", action="store_true")
    ap.add_argument("--fprintd", action="store_true")
    ap.add_argument("-k", default="")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()

    tests = TESTS + ([("fprintd_cancel", t_fprintd_cancel)] if a.fprintd else [])
    tests = [(n, f) for n, f in tests if a.k in n]
    if a.list:
        for n, f in tests:
            print(f"{n:28} {f.__doc__}")
        return 0

    lib = INSTALLED_LIB if a.installed else BUILD_LIB
    os.makedirs(LOGDIR, mode=0o700, exist_ok=True)
    built = md5(os.path.join(BUILD_LIB, "libfprint-2.so.2"))
    inst_path = os.path.join(INSTALLED_LIB, "libfprint-2.so.2")
    inst = md5(inst_path) if os.path.exists(inst_path) else None
    print(f"library under test: {lib}  ({md5(os.path.join(lib, 'libfprint-2.so.2'))[:12]})")
    if a.fprintd and inst != built:
        print("  note: fprintd uses the installed library, which differs from the build")
    if subprocess.run(["pgrep", "-x", "fprintd-verify|fprintd-enroll"],
                      capture_output=True).returncode == 0:
        print("an fprintd-verify/enroll is running; it holds the sensor. Stop it first.")
        return 2
    print("Keep your finger OFF the sensor.\n")

    global LAST_RUN
    failed = []
    for name, fn in tests:
        print(f"{name}: {fn.__doc__}")
        t = time.monotonic()
        LAST_RUN = None
        try:
            for msg, _run in fn(lib):
                print(f"    ok  {msg}")
            print(f"  PASS ({time.monotonic() - t:.1f}s)")
        except Failed as e:
            failed.append(name)
            print(f"  FAIL {e}")
        except Exception as e:  # a crash in the harness is a failure too
            failed.append(name)
            print(f"  FAIL harness error: {e!r}")
        if failed and failed[-1] == name and LAST_RUN is not None:
            if LAST_RUN.p.poll() is None:  # don't leave the sensor claimed
                LAST_RUN.p.kill()
                LAST_RUN.p.wait()
            path = os.path.join(LOGDIR, f"{name}.log")
            with open(path, "w") as f:
                f.write(LAST_RUN.text())
            print(f"       log: {path}")
        if name != tests[-1][0]:
            time.sleep(1.0)  # let the sensor settle between sessions

    print(f"\n{len(tests) - len(failed)}/{len(tests)} passed" +
          (f"; FAILED: {', '.join(failed)}" if failed else ""))
    if failed:
        print(f"if the sensor is stuck: usbreset {USB_ID}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
