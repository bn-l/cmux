#!/usr/bin/env python3
# cmux-tests-v2: launches-own-app
"""
Ctrl+Enter keybind typed on the real keyboard path runs the shell command line.

The test owns its environment instead of reading the developer's:
  - It launches its own instance of the tagged Debug build named by CMUX_APP_PATH
    ("cmux DEV <tag>.app", bundle id com.cmuxterm.app.debug.<tag>, socket
    /tmp/cmux-debug-<tag>.sock) and kills only that process. It fails instead of
    sharing or killing an instance of that build that is already running.
  - Ghostty config comes from a test-owned XDG_CONFIG_HOME holding
    `keybind = ctrl+enter=text:\\r`, so the developer's own Ghostty config (which
    may bind Ctrl+Enter to something else) is never read.
  - A synthetic keystroke is only sent after System Events reports the launched
    process (by PID) as frontmost, checked in the same AppleScript call that types.

Requires Accessibility for the responsible process: run it from Terminal.app,
e.g. `CMUX_APP_PATH=".../cmux DEV <tag>.app" python3 tests_v2/test_ctrl_enter_keybind.py`.
Missing prerequisites fail the test; nothing is skipped.
"""

import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# Add the directory containing cmux.py to the path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cmux import cmux, cmuxError

SCRUB_PREFIXES = ("CMUX", "CLAUDE", "GHOSTTY")


class TestFailure(Exception):
    pass


class TaggedApp:
    """One private instance of a tagged Debug build, torn down on exit."""

    def __init__(self, app_path: str, ghostty_config: str) -> None:
        app = Path(app_path)
        info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
        self.bundle_id = str(info.get("CFBundleIdentifier", ""))
        if not re.fullmatch(r"com\.cmuxterm\.app\.debug\..+", self.bundle_id):
            raise TestFailure(
                f"refusing to drive {app}: bundle id {self.bundle_id!r} is not a tagged Debug build"
            )
        if not app.name.startswith("cmux DEV ") or not app.name.endswith(".app"):
            raise TestFailure(f"refusing to drive {app}: expected an app named 'cmux DEV <tag>.app'")
        tag = re.sub(r"[^a-z0-9]+", "-", app.name[len("cmux DEV "):-len(".app")].lower()).strip("-")
        self.tag = tag
        # A tagged bundle derives its socket from the bundle id, not CMUX_TAG.
        self.socket_path = f"/tmp/cmux-debug-{tag}.sock"
        self.executable = app / "Contents" / "MacOS" / "cmux DEV"
        if not os.access(self.executable, os.X_OK):
            raise TestFailure(f"missing app executable: {self.executable}")
        self.tmp = Path(tempfile.mkdtemp(prefix="cmux-ctrl-enter-"))
        # The app's own throwaway home, short like a real one (the app derives Unix
        # socket paths, 104-byte limit, from it).
        self.home = Path(tempfile.mkdtemp(prefix="cmux-ce-", dir="/tmp"))
        (self.tmp / "xdg" / "ghostty").mkdir(parents=True)
        (self.tmp / "xdg" / "ghostty" / "config").write_text(ghostty_config, encoding="utf-8")
        self.process: "subprocess.Popen[bytes] | None" = None

    def __enter__(self) -> "TaggedApp":
        running = subprocess.run(["pgrep", "-f", "-x", f"{self.executable}.*"], capture_output=True, text=True)
        if running.stdout.strip():
            raise TestFailure(
                f"another instance of the app under test is already running ({self.executable}); "
                "refusing to share or kill it"
            )
        Path(self.socket_path).unlink(missing_ok=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith(SCRUB_PREFIXES)}
        # The app never sees the developer's home or preferences; the socket mode
        # comes from the argument domain instead of a `defaults write`.
        env.update(
            HOME=str(self.home),
            CFFIXED_USER_HOME=str(self.home),
            XDG_CONFIG_HOME=str(self.tmp / "xdg"),
            CMUX_TAG=self.tag,
            CMUX_UI_TEST_MODE="1",
        )
        log = open(self.tmp / "app.log", "wb")
        self.process = subprocess.Popen(
            [str(self.executable), "-socketControlMode", "full"], env=env, stdout=log, stderr=subprocess.STDOUT
        )
        log.close()
        try:
            self._wait_ready()
        except BaseException:
            # `with` does not call __exit__ when __enter__ raises: stop the app here.
            self.__exit__(None, None, None)
            raise
        return self

    def _wait_ready(self) -> None:
        assert self.process is not None
        deadline = time.time() + 30
        while time.time() < deadline:
            if self.process.poll() is not None:
                tail = (self.tmp / "app.log").read_text(errors="replace")[-2000:]
                raise TestFailure(f"app under test exited during launch: {tail}")
            if os.path.exists(self.socket_path):
                try:
                    with cmux(self.socket_path) as client:
                        if client.ping():
                            return
                except (cmuxError, OSError):
                    pass
            time.sleep(0.25)
        raise TestFailure(f"app under test never answered ping on {self.socket_path}")

    def __exit__(self, *_exc: object) -> None:
        if self.process is not None and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=5)
        if self.process is not None:
            Path(self.socket_path).unlink(missing_ok=True)
        shutil.rmtree(self.tmp, ignore_errors=True)
        shutil.rmtree(self.home, ignore_errors=True)

    def frontmost(self) -> str:
        proc = subprocess.run(
            [
                "osascript",
                "-e",
                'tell application "System Events" to tell (first application process whose frontmost is true) '
                'to return ((unix id) as text) & " " & bundle identifier',
            ],
            capture_output=True,
            text=True,
        )
        return proc.stdout.strip()

    def activate(self) -> None:
        assert self.process is not None
        subprocess.run(
            [
                "osascript",
                "-e",
                'tell application "System Events" to set frontmost of '
                f"(first application process whose unix id is {self.process.pid}) to true",
            ],
            capture_output=True,
        )
        front = ""
        deadline = time.time() + 5
        while time.time() < deadline:
            front = self.frontmost()
            if front.split(" ", 1)[0] == str(self.process.pid):
                return
            time.sleep(0.1)
        raise TestFailure(
            f"app under test (pid {self.process.pid}) did not become frontmost "
            f"(frontmost: {front or 'unknown'!r}); refusing to send keystrokes"
        )

    def key(self, action: str) -> None:
        """Bring the app under test to the front, then send one System Events key action only if it is still frontmost."""
        assert self.process is not None
        script = (
            'tell application "System Events"\n'
            f"  set frontmost of (first application process whose unix id is {self.process.pid}) to true\n"
            "  delay 0.3\n"
            "  set frontProcess to first application process whose frontmost is true\n"
            f"  if (unix id of frontProcess) is not {self.process.pid} then "
            'error "frontmost app is " & (bundle identifier of frontProcess) & ", not the app under test"\n'
            f"  {action}\n"
            "end tell\n"
        )
        proc = subprocess.run(["osascript", "-"], input=script, capture_output=True, text=True)
        if proc.returncode == 0:
            return
        combined = (proc.stdout or "") + (proc.stderr or "")
        if "not allowed to send keystrokes" in combined or "not allowed assistive access" in combined:
            raise TestFailure(
                "System Events may not send keystrokes from this process (Accessibility). "
                f"Run this test from Terminal.app. ({combined.strip()})"
            )
        raise TestFailure(f"keystroke {action!r} not sent: {combined.strip()}")


def wait_for_path(path: Path, timeout: float = 5.0, interval: float = 0.05) -> bool:
    """Poll until `path` exists or the deadline passes.

    The marker only exists after a chain that is not instantaneous under load:
    osascript delivers the synthetic key event, Ghostty maps the keybind to a
    carriage return, the shell runs `touch`, and the write becomes visible.
    """
    deadline = time.time() + timeout
    while True:
        if path.exists():
            return True
        if time.time() >= deadline:
            return False
        time.sleep(interval)


def test_ctrl_enter_keybind(app: TaggedApp) -> None:
    out = app.tmp / "out"
    out.mkdir()
    ready = out / "ready"
    marker = out / "ctrl-enter-marker"

    with cmux(app.socket_path) as client:
        # Arrange: the terminal's shell is ready to run commands.
        client.send(f"touch '{ready}'\n")
        if not wait_for_path(ready, timeout=30):
            raise TestFailure("the terminal shell never ran a command")
        app.activate()

        # Act: type the command line without Enter, then press Ctrl+Enter.
        client.send(f"touch '{marker}'")
        time.sleep(0.2)
        if marker.exists():
            raise TestFailure("marker existed before Ctrl+Enter was pressed")
        app.key("key code 36 using control down")

        # Assert: the keybind's carriage return ran the line.
        if not wait_for_path(marker, timeout=5.0):
            try:
                screen = client.read_terminal_text()
            except Exception as exc:  # diagnostic only
                screen = f"<read_terminal_text failed: {exc}>"
            raise TestFailure(f"Ctrl+Enter did not run the command line; screen tail: {screen[-400:]!r}")


def run_tests() -> int:
    print("=" * 60)
    print("cmux Ctrl+Enter Keybind Test")
    print("=" * 60)
    print()

    app_path = os.environ.get("CMUX_APP_PATH", "")
    if not app_path:
        print("FAIL: CMUX_APP_PATH must name a tagged Debug build (cmux DEV <tag>.app, ./scripts/reload.sh --tag <tag>)")
        return 1

    try:
        with TaggedApp(app_path, "keybind = ctrl+enter=text:\\r\n") as app:
            test_ctrl_enter_keybind(app)
    except (TestFailure, cmuxError) as e:
        print(f"FAIL: {e}")
        return 1

    print("PASS: Ctrl+Enter keybind executed the command line")
    return 0


if __name__ == "__main__":
    sys.exit(run_tests())
