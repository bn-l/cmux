#!/usr/bin/env python3
"""
Regression test: Ctrl+C and Ctrl+D typed on the keyboard into a cmux terminal reach
the foreground program as SIGINT and EOF.

This used to be a manual script a person ran inside cmux while pressing the keys.
It now sends real keystrokes through System Events, so the keys take the same path a
keypress does (NSEvent -> cmux key routing -> Ghostty key encoding -> PTY line
discipline), unlike test_ctrl_socket.py, which writes the control bytes straight into
the PTY over the socket.

Requirements (the test fails, never skips, when one is missing):
  - CMUX_SOCKET_PATH names the socket of a running cmux DEV app.
  - The process running the test may send keystrokes (Accessibility). Run it from
    Terminal.app, e.g. through a .command file opened with `open -a Terminal`.
  - A key is only sent while the app that owns the socket is frontmost; that check
    happens in the same AppleScript call that sends the key.
"""

from __future__ import annotations

import os
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cmux import cmux, cmuxError


SOCKET_PATH = os.environ.get("CMUX_SOCKET_PATH", "/tmp/cmux-debug.sock")
SOL_LOCAL = 0
LOCAL_PEERPID = 0x002

PROBE = r'''
import signal, sys, time
from pathlib import Path

out = Path(sys.argv[1])
interrupted = []
signal.signal(signal.SIGINT, lambda *_: interrupted.append(True))
(out / "ready").write_text("ready")
deadline = time.time() + 20
while not interrupted and time.time() < deadline:
    time.sleep(0.05)
(out / "sigint").write_text("SIGINT" if interrupted else "TIMEOUT")
lines = []
try:
    while True:
        lines.append(input())
except EOFError:
    (out / "eof").write_text("EOF " + "|".join(lines))
except KeyboardInterrupt:
    (out / "eof").write_text("KeyboardInterrupt " + "|".join(lines))
'''


def _must(condition: bool, message: str) -> None:
    if not condition:
        raise cmuxError(message)


def _socket_server_pid(path: str) -> int:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.connect(path)
        raw = sock.getsockopt(SOL_LOCAL, LOCAL_PEERPID, struct.calcsize("i"))
    return struct.unpack("i", raw)[0]


def _wait_for(predicate, timeout_s: float, message: str) -> None:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        if predicate():
            return
        time.sleep(0.05)
    raise cmuxError(message)


def _send_key(app_pid: int, action: str) -> None:
    script = f'''
tell application "System Events"
  set frontProcess to first application process whose frontmost is true
  if (unix id of frontProcess) is not {app_pid} then error "frontmost app is " & (bundle identifier of frontProcess) & " (pid " & (unix id of frontProcess) & "), not the cmux app under test (pid {app_pid})"
  {action}
end tell
'''
    proc = subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip()
        if "not allowed to send keystrokes" in err or "not allowed assistive access" in err:
            raise cmuxError(
                "System Events may not send keystrokes from this process (Accessibility). "
                f"Run this test from Terminal.app. ({err})"
            )
        raise cmuxError(f"keystroke {action!r} not sent: {err}")


def _frontmost_pid() -> int:
    proc = subprocess.run(
        ["osascript", "-e", 'tell application "System Events" to return unix id of (first application process whose frontmost is true)'],
        capture_output=True,
        text=True,
    )
    return int(proc.stdout.strip() or 0)


def _activate(c: cmux, app_pid: int) -> None:
    deadline = time.time() + 5.0
    while time.time() < deadline:
        c.activate_app()
        subprocess.run(
            [
                "osascript",
                "-e",
                f'tell application "System Events" to set frontmost of (first application process whose unix id is {app_pid}) to true',
            ],
            capture_output=True,
            text=True,
        )
        if _frontmost_pid() == app_pid:
            return
        time.sleep(0.2)
    raise cmuxError(f"cmux app under test (pid {app_pid}) did not become frontmost (frontmost pid {_frontmost_pid()}); refusing to send keystrokes")


def _read(path: Path) -> str:
    return path.read_text() if path.exists() else ""


def main() -> int:
    app_pid = _socket_server_pid(SOCKET_PATH)
    _must(app_pid > 0, f"could not resolve the pid serving {SOCKET_PATH}")

    with tempfile.TemporaryDirectory(prefix="cmux-ctrl-keys-") as tmp, cmux(SOCKET_PATH) as c:
        out = Path(tmp)
        probe = out / "probe.py"
        probe.write_text(PROBE)

        workspace_id = c.new_workspace()
        try:
            c.select_workspace(workspace_id)
            _activate(c, app_pid)
            surface_id = next((sid for _idx, sid, focused in c.list_surfaces() if focused), None)
            _must(surface_id is not None, f"no focused surface in workspace {workspace_id}")
            _wait_for(lambda: c.is_terminal_focused(surface_id), 5.0, f"terminal {surface_id} never took focus")

            c.send_surface(surface_id, f"python3 {probe} {out}\n")
            _wait_for(lambda: (out / "ready").exists(), 10.0, "probe did not start in the cmux terminal")

            # Ctrl+C typed on the keyboard must deliver SIGINT to the foreground process.
            _activate(c, app_pid)
            _send_key(app_pid, 'keystroke "c" using control down')
            _wait_for(lambda: (out / "sigint").exists(), 25.0, "probe never finished waiting for SIGINT")
            _must(_read(out / "sigint") == "SIGINT", f"Ctrl+C keystroke did not deliver SIGINT: {_read(out / 'sigint')!r}")

            # Typed text then Ctrl+D on an empty line must end stdin with EOF.
            _send_key(app_pid, 'keystroke "hello"')
            _send_key(app_pid, "key code 36")  # Return
            _send_key(app_pid, 'keystroke "d" using control down')
            _wait_for(lambda: (out / "eof").exists(), 10.0, "Ctrl+D keystroke did not end the probe's stdin")
            _must(_read(out / "eof") == "EOF hello", f"unexpected stdin result after Ctrl+D: {_read(out / 'eof')!r}")
        finally:
            c.close_workspace(workspace_id)

    print("PASS: Ctrl+C and Ctrl+D keystrokes reach the cmux terminal's foreground process as SIGINT and EOF")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
