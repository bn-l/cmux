#!/usr/bin/env python3
"""A page's alert/confirm/prompt answered over the socket while the call that raised it blocks.

The page's script waits for each dialog's answer, so browser.eval stays blocked until
browser.dialog.accept/dismiss (sent on a second connection) answers the dialog the
way the person would through its alert. Adapted from upstream's
test_browser_dialog_completion.py (#19753).
"""

import os
import sys
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cmux import cmux, cmuxError
from browser_dialog_test_support import run_with_dialogs


SOCKET_PATH = os.environ.get("CMUX_SOCKET_PATH", "/tmp/cmux-debug.sock")


def _must(cond: bool, msg: str) -> None:
    if not cond:
        raise cmuxError(msg)


def _expect_no_pending_dialog(client: cmux, params: dict, label: str) -> None:
    try:
        client._call("browser.dialog.dismiss", params)
    except cmuxError as error:
        _must("not_found" in str(error), f"{label}: expected not_found, got {error}")
        return
    raise cmuxError(f"{label}: a completed dialog remained pending")


def main() -> int:
    _must(SOCKET_PATH.startswith("/tmp/cmux-debug-"), f"needs an isolated tagged socket, got {SOCKET_PATH}")
    page = "data:text/html;charset=utf-8," + urllib.parse.quote(
        "<!doctype html><html><head><title>dialogs</title></head><body>dialogs</body></html>"
    )
    with cmux(SOCKET_PATH) as client:
        opened = client._call("browser.open_split", {"url": page}) or {}
        surface = str(opened.get("surface_id") or "")
        _must(bool(surface), f"browser.open_split returned no surface_id: {opened}")
        params = {"surface_id": surface}
        client._call("browser.wait", {**params, "selector": "body", "timeout_ms": 5000})
        client._call("browser.eval", {**params, "script": "window.completedDialogs = 0; true"})

        cases = [
            ("confirm('accept')", True, None, True),
            ("confirm('dismiss')", False, None, False),
            ("(alert('alert'), 'done')", True, None, "done"),
            ("(alert('dismiss alert'), 'done')", False, None, "done"),
            ("prompt('prompt', 'initial')", True, "answer", "answer"),
            ("prompt('prompt', 'initial')", True, "", ""),
            ("prompt('prompt', 'initial')", True, None, "initial"),
            ("prompt('prompt', 'initial')", False, None, None),
        ]
        for script, accept, text, expected in cases:
            value, responses = run_with_dialogs(SOCKET_PATH, "browser.eval", {
                **params,
                "script": f"(() => {{ const answer = {script}; window.completedDialogs++; return answer; }})()",
            }, [(accept, text)])
            _must((value or {}).get("value") == expected, f"{script}: expected {expected!r}, got {value}")
            _must(responses[0].get("accepted") is accept, f"{script}: response {responses}")
            _expect_no_pending_dialog(client, params, script)

        value, responses = run_with_dialogs(SOCKET_PATH, "browser.eval", {
            **params,
            "script": "[confirm('first'), prompt('second', 'default'), (alert('third'), 'done')]",
        }, [(True, None), (False, None), (True, None)])
        _must(value.get("value") == [True, None, "done"], f"sequence: {value}")
        kinds = [r.get("dialog", {}).get("type") for r in responses]
        _must(kinds == ["confirm", "prompt", "alert"], f"sequence dialog kinds: {responses}")
        count = client._call("browser.eval", {**params, "script": "window.completedDialogs"}) or {}
        _must(count.get("value") == len(cases), f"completed dialog count: {count}")

        # A dialog raised by a posted event after the triggering call returned.
        armed, _ = run_with_dialogs(SOCKET_PATH, "browser.eval", {
            **params,
            "script": """(() => {
                const channel = new MessageChannel();
                channel.port1.onmessage = () => {
                    window.deferredAnswer = confirm('deferred');
                    channel.port1.close();
                    channel.port2.close();
                };
                channel.port2.postMessage(null);
                return 'armed';
            })()""",
        }, [(True, None)])
        _must(armed.get("value") == "armed", f"deferred: {armed}")
        deferred = client._call("browser.eval", {**params, "script": "window.deferredAnswer"}) or {}
        _must(deferred.get("value") is True, f"deferred answer: {deferred}")

        # Answering after the blocked eval itself timed out still completes the dialog.
        try:
            client._call("browser.eval", {**params, "script": "window.timeoutAnswer = confirm('timeout')"})
        except cmuxError as error:
            _must("timed out" in str(error).lower(), f"expected a timeout, got {error}")
        else:
            raise cmuxError("An unanswered confirm should keep eval blocked")
        accepted = client._call("browser.dialog.accept", params) or {}
        _must(accepted.get("accepted") is True, f"late accept: {accepted}")
        late = client._call("browser.eval", {**params, "script": "window.timeoutAnswer"}) or {}
        _must(late.get("value") is True, f"late answer: {late}")
        _expect_no_pending_dialog(client, params, "after late accept")

    print(f"PASS: {len(cases) + 3} page dialog cases answered over the socket")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
