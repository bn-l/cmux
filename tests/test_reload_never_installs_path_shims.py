#!/usr/bin/env python3
"""
Regression test: scripts/reload.sh must never write a `cmux` (or `cmux-dev`)
shim into a PATH directory or the user's bin directories.

Upstream's reload.sh wrote a shim into the first writable PATH entry (it landed
in ~/.local/share/mise/dotnet-root, ~/.bun/bin and ~/.local/bin on the owner's
machine), so `cmux` outside a cmux terminal ran whichever dev build was built
last instead of the installed app. This fork removed that; this test keeps an
upstream merge from bringing it back.

Arrange: fake HOME and fake writable PATH directories in a temp dir.
Act: run reload.sh's own publish_reload_cli_path (sourced from the real script)
under sandbox-exec, which only allows writes inside the temp dir, so the real
/tmp markers are never touched.
Assert: nothing named cmux/cmux-dev appeared anywhere under the fake HOME or
PATH directories, and the script text carries no shim installer.
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
RELOAD = REPO / "scripts" / "reload.sh"
FUNCTION_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)\(\) \{\n.*?^\}\n", re.M | re.S)


def fail(message: str) -> None:
    print(f"FAIL: {message}")
    sys.exit(1)


def main() -> int:
    script = RELOAD.read_text(encoding="utf-8")
    functions = {m.group(1): m.group(0) for m in FUNCTION_RE.finditer(script)}
    if "publish_reload_cli_path" not in functions:
        fail("reload.sh no longer defines publish_reload_cli_path; update this test to the new CLI-publishing path")

    for needle in ("cmux dev shim", ".local/bin/cmux", "select_cmux_shim_target", "write_dev_cli_shim"):
        if needle in script:
            fail(f"reload.sh contains PATH-shim installer code ({needle!r})")

    with tempfile.TemporaryDirectory(prefix="cmux-reload-shim-") as tmp:
        root = Path(tmp).resolve()
        home = root / "home"
        path_dirs = [root / "path-a", root / "path-b", home / ".local" / "bin", home / "bin"]
        for d in path_dirs:
            d.mkdir(parents=True)
        fake_cli = root / "fake-app" / "cmux"
        fake_cli.parent.mkdir()
        fake_cli.write_text("#!/bin/sh\nexit 0\n")
        fake_cli.chmod(0o755)

        harness = root / "harness.sh"
        harness.write_text(
            "set -euo pipefail\n"
            + "".join(functions.values())
            + 'NO_GLOBAL_CLI_LINKS=0\npublish_reload_cli_path "$1"\n'
        )
        # Writes only inside the temp dir and /tmp (bash 3.2 puts here-document
        # temp files there), never to /tmp/cmux*, so the real reload markers
        # (/tmp/cmux-cli, /tmp/cmux-last-cli-path) stay untouched.
        profile = (
            "(version 1)(allow default)(deny file-write*)"
            f'(allow file-write* (subpath "{root}") (subpath "/private/tmp"))'
            '(deny file-write* (regex #"^/private/tmp/cmux"))'
        )
        env = {
            "HOME": str(home),
            "PATH": ":".join(str(d) for d in path_dirs) + ":/usr/bin:/bin:/usr/sbin:/sbin",
        }

        result = subprocess.run(
            ["/usr/bin/sandbox-exec", "-p", profile, "/bin/bash", str(harness), str(fake_cli)],
            env=env, capture_output=True, text=True, timeout=30,
        )

        if result.returncode != 0:
            fail(f"publish_reload_cli_path exited {result.returncode}: {result.stderr.strip()}")
        written = sorted(
            str(p.relative_to(root)) for p in root.rglob("*")
            if p.name in ("cmux", "cmux-dev") and p != fake_cli
        )
        if written:
            fail(f"reload.sh wrote cmux shims into PATH/bin directories: {written}")

    print("PASS: reload.sh never writes cmux shims into PATH directories")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
