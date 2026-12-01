#!/usr/bin/env python3
"""Regression: socket keys sent before a terminal's shell has started must not close the tab.

User-visible bug: an agent split a pane in a workspace nobody had looked at yet
and sent `cmux send-key enter`, `return`, `ctrl+c` to the new tab. The tab
vanished. The keys were written into the terminal the instant the runtime
surface was created, while `login -> bash -c "exec -l zsh"` was still starting;
Ctrl-C killed that chain, the child exited and cmux closed the tab. It was a
race: Ctrl-C alone closed the tab in 2 of 3 trials on cmux 2.2.0.

The fix holds socket input until the shell integration reports its first
prompt (or a fallback delay for programs that never report).
"""

import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cmux import cmux, cmuxError


SOCKET_PATH = os.environ.get("CMUX_SOCKET_PATH", "/tmp/cmux-debug.sock")
TRIALS_PER_SEQUENCE = 6
# The original bug closed the tab within ~1-2 s of the keys; watch well past that.
SURVIVAL_WATCH_S = 8.0
SHELL_OUTPUT_TIMEOUT_S = 20.0
# SocketInputStartupGate.fallbackDelay is 5 s; allow startup time on top.
FALLBACK_OUTPUT_TIMEOUT_S = 15.0

KEY_SEQUENCES = [
    ["ctrl+c"],
    ["enter", "return", "ctrl+c"],
    ["ctrl+c", "ctrl+c", "ctrl+c"],
]


def _must(cond: bool, msg: str) -> None:
    if not cond:
        raise cmuxError(msg)


def _surface_exists(c: cmux, workspace_id: str, surface_id: str) -> bool:
    return any(sid == surface_id for _, sid, _ in c.list_surfaces(workspace_id))


def _split(c: cmux, workspace_id: str, from_surface_id: str) -> str:
    res = c._call(
        "surface.split",
        {"workspace_id": workspace_id, "surface_id": from_surface_id, "direction": "down", "focus": False},
    ) or {}
    sid = res.get("surface_id")
    _must(bool(sid), f"surface.split returned no surface_id: {res}")
    return str(sid)


def _send_key(c: cmux, workspace_id: str, surface_id: str, key: str) -> None:
    c._call("surface.send_key", {"workspace_id": workspace_id, "surface_id": surface_id, "key": key})


def _send_text(c: cmux, workspace_id: str, surface_id: str, text: str) -> None:
    c._call("surface.send_text", {"workspace_id": workspace_id, "surface_id": surface_id, "text": text})


def _watch_survival(c: cmux, workspace_id: str, surface_id: str, what: str) -> None:
    deadline = time.time() + SURVIVAL_WATCH_S
    while time.time() < deadline:
        _must(_surface_exists(c, workspace_id, surface_id), f"tab closed {what}")
        time.sleep(0.25)


def _wait_for_output(c: cmux, workspace_id: str, surface_id: str, needle: str, timeout_s: float, what: str) -> str:
    deadline = time.time() + timeout_s
    text = ""
    while time.time() < deadline:
        _must(_surface_exists(c, workspace_id, surface_id), f"tab closed {what}")
        try:
            text = c.read_terminal_text(surface_id)
        except cmuxError:
            text = ""
        if needle in text:
            return text
        time.sleep(0.25)
    raise cmuxError(f"{needle!r} never appeared {what}; last screen:\n{text[-1500:]}")


def _check_keys_then_shell_usable(c: cmux, workspace_id: str, base_surface_id: str, label: str) -> None:
    for keys in KEY_SEQUENCES:
        for trial in range(1, TRIALS_PER_SEQUENCE + 1):
            what = f"({label}, keys={keys}, trial {trial}/{TRIALS_PER_SEQUENCE})"
            surface_id = _split(c, workspace_id, base_surface_id)
            for key in keys:
                _send_key(c, workspace_id, surface_id, key)
            _watch_survival(c, workspace_id, surface_id, f"after socket keys sent before its shell started {what}")
            # The shell must still be usable; the arithmetic makes the output differ from the typed line.
            n = trial * 10 + len(keys)
            _send_text(c, workspace_id, surface_id, f"echo alive-$(({n}+1000))\n")
            _wait_for_output(c, workspace_id, surface_id, f"alive-{n + 1000}", SHELL_OUTPUT_TIMEOUT_S, what)
            c.close_surface(surface_id)


def _wait_for_runtime_surface(c: cmux, surface_ref: str, timeout_s: float = 10.0) -> None:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        rows = (c._call("debug.terminals") or {}).get("terminals") or []
        if any(row.get("surface_ref") == surface_ref and row.get("ghostty_surface_ptr") for row in rows):
            return
        time.sleep(0.02)
    raise cmuxError(f"{surface_ref} never got a runtime surface")


def _check_live_surface_keys_before_shell_ready(c: cmux, workspace_id: str, base_surface_id: str) -> None:
    # Ctrl-C written through the live-surface send path (runtime surface exists,
    # shell still starting) must be held too, not only keys queued while cold.
    for trial in range(1, TRIALS_PER_SEQUENCE + 1):
        what = f"(live surface before shell ready, trial {trial}/{TRIALS_PER_SEQUENCE})"
        res = c._call(
            "surface.split",
            {"workspace_id": workspace_id, "surface_id": base_surface_id, "direction": "down", "focus": False},
        ) or {}
        surface_id, surface_ref = str(res.get("surface_id") or ""), str(res.get("surface_ref") or "")
        _must(bool(surface_id and surface_ref), f"surface.split returned {res}")
        _send_key(c, workspace_id, surface_id, "enter")  # starts the cold tab
        _wait_for_runtime_surface(c, surface_ref)
        _send_key(c, workspace_id, surface_id, "ctrl+c")
        _watch_survival(c, workspace_id, surface_id, f"after Ctrl-C reached its starting shell {what}")
        _send_text(c, workspace_id, surface_id, f"echo live-$(({trial}+2000))\n")
        _wait_for_output(c, workspace_id, surface_id, f"live-{trial + 2000}", SHELL_OUTPUT_TIMEOUT_S, what)
        c.close_surface(surface_id)


def _check_held_input_keeps_order(c: cmux, workspace_id: str, base_surface_id: str) -> None:
    surface_id = _split(c, workspace_id, base_surface_id)
    _send_text(c, workspace_id, surface_id, "echo first-$((1+1))")
    _send_key(c, workspace_id, surface_id, "enter")
    _send_text(c, workspace_id, surface_id, "echo second-$((2+2))\n")
    text = _wait_for_output(c, workspace_id, surface_id, "second-4", SHELL_OUTPUT_TIMEOUT_S, "(held text/key order)")
    _must("first-2" in text, f"first command's output missing; held input was dropped or reordered:\n{text[-1500:]}")
    _must(
        text.index("first-2") < text.index("second-4"),
        f"held input ran out of order:\n{text[-1500:]}",
    )
    c.close_surface(surface_id)


def _check_non_shell_program_gets_input_after_fallback(c: cmux, workspace_id: str, base_surface_id: str) -> None:
    # `cat` never reports to the shell integration, so its input is released by the fallback delay.
    surface_id = _split(c, workspace_id, base_surface_id)
    c._call(
        "surface.respawn",
        {
            "workspace_id": workspace_id,
            "surface_id": surface_id,
            "command": "/bin/sh -c 'cat'",
            "tmux_start_command": "cat",
        },
    )
    _send_text(c, workspace_id, surface_id, "fallback-marker-7\n")
    _wait_for_output(
        c, workspace_id, surface_id, "fallback-marker-7", FALLBACK_OUTPUT_TIMEOUT_S,
        "(input to a program without shell integration was never delivered)",
    )
    c.close_surface(surface_id)


def main() -> int:
    with cmux(SOCKET_PATH) as c:
        created = c._call("workspace.create", {"cwd": "/tmp", "title": "socket-keys-before-shell"}) or {}
        workspace_id = str(created.get("workspace_id") or "")
        base_surface_id = str(created.get("surface_id") or "")
        _must(bool(workspace_id and base_surface_id), f"workspace.create returned {created}")
        try:
            # A background workspace that was never shown: new tabs stay cold until input arrives.
            _check_keys_then_shell_usable(c, workspace_id, base_surface_id, "never-shown workspace")
            _check_held_input_keeps_order(c, workspace_id, base_surface_id)
            _check_non_shell_program_gets_input_after_fallback(c, workspace_id, base_surface_id)
            _check_live_surface_keys_before_shell_ready(c, workspace_id, base_surface_id)
        finally:
            c.close_workspace(workspace_id)

    print("PASS: socket keys sent before shell start never closed a tab; held input kept order; fallback delivered")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
