"""Turn on Cmd+P surface search in the cmux DEV app under test.

Since upstream 3135b4b13e2 the switcher lists only workspaces unless the
"Command Palette Searches All Surfaces" setting (UserDefaults key
commandPalette.switcherSearchAllSurfaces, default off) is on. Switcher tests that
expect surface rows enable it in the app that serves the test socket. Only a
tagged/untagged cmux DEV app (bundle id com.cmuxterm.app.debug*) is ever written to.
"""

from __future__ import annotations

import atexit
import plistlib
import socket
import struct
import subprocess
from pathlib import Path

SEARCH_ALL_SURFACES_KEY = "commandPalette.switcherSearchAllSurfaces"
_SOL_LOCAL = 0
_LOCAL_PEERPID = 0x002


def _server_bundle_identifier(socket_path: str) -> str:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.connect(socket_path)
        pid = struct.unpack("i", sock.getsockopt(_SOL_LOCAL, _LOCAL_PEERPID, struct.calcsize("i")))[0]
    executable = subprocess.run(
        ["ps", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True, check=True
    ).stdout.strip()
    contents = Path(executable).parent.parent
    with open(contents / "Info.plist", "rb") as handle:
        return str(plistlib.load(handle).get("CFBundleIdentifier") or "")


def set_switcher_surface_search(socket_path: str, enabled: bool) -> None:
    bundle_id = _server_bundle_identifier(socket_path)
    if not bundle_id.startswith("com.cmuxterm.app.debug"):
        raise RuntimeError(
            f"refusing to change {SEARCH_ALL_SURFACES_KEY} for {bundle_id!r}: "
            "the socket is not served by a cmux DEV app"
        )
    subprocess.run(
        ["defaults", "write", bundle_id, SEARCH_ALL_SURFACES_KEY, "-bool", "true" if enabled else "false"],
        check=True,
    )
    # Put the app back on the default (off) when the test process exits.
    atexit.register(
        subprocess.run,
        ["defaults", "delete", bundle_id, SEARCH_ALL_SURFACES_KEY],
        capture_output=True,
    )
