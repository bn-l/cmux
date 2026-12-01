#!/usr/bin/env python3
"""
Regression test: the generated Amp plugin is importable and emits cmux hook calls.
"""

from __future__ import annotations

import base64
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from claude_teams_test_utils import resolve_cmux_cli
from fake_socket_env import cli_environment


def make_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8") if path.exists() else ""


def main() -> int:
    # Amp loads `.ts` plugins itself via Node, so use Node for the import
    # check too. Requires Node 22.6+ for `--experimental-strip-types`
    # (default in Node 24).
    node = shutil.which("node")
    if node is None:
        print("FAIL: node not found (needed to import the generated Amp plugin)")
        return 1
    try:
        raw_version = subprocess.check_output([node, "--version"], text=True).strip()
        version_parts = tuple(int(part) for part in raw_version.lstrip("v").split(".")[:3])
    except Exception:
        version_parts = (0, 0, 0)
    if version_parts < (22, 6, 0):
        print(f"FAIL: node >= 22.6.0 required for --experimental-strip-types, found {raw_version if version_parts else 'unknown'}")
        return 1

    try:
        cli_path = resolve_cmux_cli()
    except Exception as exc:
        print(f"FAIL: {exc}")
        return 1

    with tempfile.TemporaryDirectory(prefix="cmux-amp-extension-") as td:
        root = Path(td)
        # `amp` has no documented config-dir override, so install resolves
        # the plugin path against $HOME. Point HOME at the temp dir for the
        # install step so we don't touch the user's real ~/.config/amp.
        env = cli_environment(home=root)

        install = subprocess.run(
            [cli_path, "hooks", "amp", "install", "--yes"],
            capture_output=True,
            text=True,
            check=False,
            env=env,
            timeout=20,
        )
        if install.returncode != 0:
            print("FAIL: amp plugin install failed")
            print(f"exit={install.returncode}")
            print(f"stdout={install.stdout.strip()}")
            print(f"stderr={install.stderr.strip()}")
            return 1

        extension_path = root / ".config" / "amp" / "plugins" / "cmux-session.ts"
        if not extension_path.exists():
            print(f"FAIL: expected plugin at {extension_path}")
            return 1
        extension_text = extension_path.read_text(encoding="utf-8")
        if "cmux-amp-session-extension-marker" not in extension_text:
            print(f"FAIL: expected cmux marker in {extension_path}")
            return 1

        fake_cmux = root / "fake-cmux"
        fake_args_log = root / "fake-cmux-args.log"
        fake_stdin_log = root / "fake-cmux-stdin.log"
        # The plugin also spawns status calls (set-status, log, ...) through the
        # same binary, concurrently with the hooks. Each invocation writes its
        # own record, terminated by `end=1`, so the hooks' launch metadata is
        # read from the hook invocations themselves rather than from whichever
        # process happened to write first.
        fake_env_dir = root / "fake-cmux-env"
        fake_env_dir.mkdir()
        fake_bin = root / "bin"
        fake_bin.mkdir()
        fake_amp = fake_bin / "amp"
        make_executable(fake_amp, "#!/usr/bin/env bash\nexit 0\n")
        make_executable(
            fake_cmux,
            """#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_CMUX_ARGS_LOG"
cat >> "$FAKE_CMUX_STDIN_LOG"
printf '\n---\n' >> "$FAKE_CMUX_STDIN_LOG"
printf 'args=%s\nkind=%s\ncwd=%s\nargv=%s\namp_api_key=%s\nend=1\n' \
  "$*" \
  "${CMUX_AGENT_LAUNCH_KIND-}" \
  "${CMUX_AGENT_LAUNCH_CWD-}" \
  "${CMUX_AGENT_LAUNCH_ARGV_B64-}" \
  "${AMP_API_KEY-}" \
  > "$FAKE_CMUX_ENV_DIR/$$.env"
""",
        )

        check_env = env.copy()
        check_env["CMUX_TEST_AMP_EXTENSION_PATH"] = str(extension_path)
        check_env["CMUX_SURFACE_ID"] = "surface-amp-test"
        check_env["CMUX_AMP_CMUX_BIN"] = str(fake_cmux)
        check_env["AMP_API_KEY"] = "secret-should-not-propagate"
        check_env["FAKE_CMUX_ARGS_LOG"] = str(fake_args_log)
        check_env["FAKE_CMUX_STDIN_LOG"] = str(fake_stdin_log)
        check_env["FAKE_CMUX_ENV_DIR"] = str(fake_env_dir)
        check_env["PWD"] = "/tmp/amp-project"
        check_env["PATH"] = f"{fake_bin}{os.pathsep}{env.get('PATH', '')}"
        check_source = """
const extensionPath = process.env.CMUX_TEST_AMP_EXTENSION_PATH;
const mod = await import(extensionPath);
if (typeof mod.default !== "function") throw new Error("missing default export");
const handlers = new Map();
mod.default({
  on(name, handler) {
    handlers.set(name, handler);
  }
});
for (const name of ["session.start", "agent.start", "agent.end"]) {
  if (typeof handlers.get(name) !== "function") throw new Error(`missing ${name}`);
}
process.argv.splice(
  0,
  process.argv.length,
  "/usr/local/bin/node",
  "/Users/example/node_modules/@ampcode/amp/dist/cli.js",
  "--mode",
  "geppetto"
);
const thread = { id: "T-amp-session-test" };
const ctx = { thread };
await handlers.get("session.start")({ thread }, ctx);
await handlers.get("agent.start")({ thread, message: "hello amp", id: "msg-user-1" }, ctx);
await handlers.get("agent.end")({ thread, message: "hello amp", id: "msg-user-1", status: "done", messages: [] }, ctx);
"""
        check_script = root / "check.mjs"
        check_script.write_text(check_source, encoding="utf-8")
        check = subprocess.run(
            [node, "--experimental-strip-types", "--no-warnings", str(check_script)],
            cwd=root,
            capture_output=True,
            text=True,
            check=False,
            env=check_env,
            timeout=20,
        )
        if check.returncode != 0:
            print("FAIL: generated Amp plugin is not importable")
            print(f"exit={check.returncode}")
            print(f"stdout={check.stdout.strip()}")
            print(f"stderr={check.stderr.strip()}")
            return 1

        hook_subcommands = ["session-start", "prompt-submit", "stop"]

        def env_records() -> list[dict[str, str]]:
            records = []
            for record_path in sorted(fake_env_dir.glob("*.env")):
                text = read_text(record_path)
                if not text.endswith("end=1\n"):
                    continue  # still being written
                records.append(dict(line.split("=", 1) for line in text.splitlines() if "=" in line))
            return records

        def hook_records() -> dict[str, dict[str, str]]:
            return {
                record["args"].removeprefix("hooks amp "): record
                for record in env_records()
                if record.get("args", "").startswith("hooks amp ")
            }

        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if (
                all(sub in hook_records() for sub in hook_subcommands)
                and '"session_id":"T-amp-session-test"' in read_text(fake_stdin_log)
            ):
                break
            time.sleep(0.05)
        args_log = read_text(fake_args_log)
        stdin_log = read_text(fake_stdin_log)
        records = env_records()
        hooks = hook_records()
        for sub in hook_subcommands:
            if f"hooks amp {sub}" not in args_log:
                print(f"FAIL: plugin did not invoke hooks amp {sub}, got {args_log!r}")
                return 1
            if sub not in hooks:
                print(f"FAIL: no complete environment record for hooks amp {sub}, got {records!r}")
                return 1
        if '"session_id":"T-amp-session-test"' not in stdin_log:
            print(f"FAIL: plugin did not pass session id, got {stdin_log!r}")
            return 1
        leaked = [record for record in records if record.get("amp_api_key")]
        if leaked:
            print(f"FAIL: plugin propagated AMP_API_KEY into a cmux subprocess, got {leaked!r}")
            return 1
        expected_argv = [
            str(fake_amp),
            "--mode",
            "geppetto",
        ]
        for sub in hook_subcommands:
            record = hooks[sub]
            if record.get("kind") != "amp" or record.get("cwd") != "/tmp/amp-project":
                print(f"FAIL: hooks amp {sub} did not get launch metadata environment, got {record!r}")
                return 1
            try:
                decoded_argv = [
                    value
                    for value in base64.b64decode(record.get("argv", "")).decode("utf-8").split("\0")
                    if value
                ]
            except Exception as exc:
                print(f"FAIL: hooks amp {sub} launch argv was not valid base64 NUL data: {exc}; record={record!r}")
                return 1
            if decoded_argv != expected_argv:
                print(
                    f"FAIL: hooks amp {sub} captured wrong Amp launch argv; "
                    f"expected {expected_argv!r}, got {decoded_argv!r}"
                )
                return 1

    print("PASS: generated Amp plugin installs and emits cmux hooks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
