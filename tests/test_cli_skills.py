#!/usr/bin/env python3
"""`cmux skills` prints bundled agent skills exactly, without a running app,
and never prints a file from outside a skill's folder.

Set CMUX_CLI_BIN to the CLI inside a built app
(`.../cmux DEV <tag>.app/Contents/Resources/bin/cmux`).
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SKILLS = REPO / "Resources" / "agent-skills"
FAILURES: list[str] = []


def fail(message: str) -> None:
    FAILURES.append(message)
    print(f"FAIL: {message}")


def cli_path() -> str:
    path = os.environ.get("CMUX_CLI_BIN", "")
    if not (path and os.access(path, os.X_OK)):
        print("FAIL: set CMUX_CLI_BIN to the bundled cmux CLI of a built app")
        sys.exit(1)
    return path


def scrubbed_env() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not re.match(r"^(CMUX|CLAUDE|GHOSTTY)", k)}
    # Any socket use would fail: these commands must not need the app.
    env["CMUX_SOCKET_PATH"] = "/nonexistent/cmux-skills-test.sock"
    return env


def run(cli: str, *args: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run([cli, *args], capture_output=True, env=scrubbed_env(), timeout=20, check=False)


def front_matter(text: str) -> dict[str, str]:
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return {}
    values: dict[str, str] = {}
    for line in lines[1:]:
        if line.strip() == "---":
            return values
        key, sep, value = line.partition(":")
        if sep:
            values[key.strip()] = value.strip().strip("\"'")
    return {}


def skill_dirs() -> list[Path]:
    return sorted(p for p in SKILLS.iterdir() if p.is_dir() and not p.name.startswith("."))


def test_every_bundled_skill_is_well_formed() -> None:
    dirs = skill_dirs()
    if not dirs:
        fail(f"no skills in {SKILLS}")
    for directory in dirs:
        skill = directory / "SKILL.md"
        if not skill.is_file():
            fail(f"{directory.name}: no SKILL.md")
            continue
        meta = front_matter(skill.read_text(encoding="utf-8"))
        if meta.get("name") != directory.name:
            fail(f"{directory.name}: front matter name is {meta.get('name')!r}, expected the folder name")
        if not meta.get("description"):
            fail(f"{directory.name}: front matter has no description")


def test_list(cli: str) -> None:
    for args in (("skills",), ("skills", "list")):
        result = run(cli, *args)
        out = result.stdout.decode()
        if result.returncode != 0:
            fail(f"`cmux {' '.join(args)}` exited {result.returncode}: {result.stderr.decode()}")
            continue
        for directory in skill_dirs():
            description = front_matter((directory / "SKILL.md").read_text(encoding="utf-8"))["description"]
            if not re.search(rf"^{re.escape(directory.name)} +{re.escape(description)}$", out, re.M):
                fail(f"`cmux {' '.join(args)}` does not list {directory.name} with its description:\n{out}")
    for args in (("skills", "list", "--json"), ("--json", "skills"), ("skills", "--json")):
        result = run(cli, *args)
        try:
            listed = json.loads(result.stdout)
        except json.JSONDecodeError:
            fail(f"`cmux {' '.join(args)}` printed no JSON: {result.stdout[:200]!r} {result.stderr[:200]!r}")
            continue
        expected = [
            {"name": d.name, "description": front_matter((d / "SKILL.md").read_text(encoding="utf-8"))["description"]}
            for d in skill_dirs()
        ]
        if listed != expected:
            fail(f"`cmux {' '.join(args)}` JSON {listed!r} != {expected!r}")


def test_show_prints_files_byte_for_byte(cli: str) -> None:
    for directory in skill_dirs():
        files = sorted(p for p in directory.rglob("*") if p.is_file() and not p.name.startswith("."))
        result = run(cli, "skills", "show", directory.name)
        if result.returncode != 0 or result.stdout != (directory / "SKILL.md").read_bytes():
            fail(f"`cmux skills show {directory.name}` did not print SKILL.md exactly (exit {result.returncode})")
        for path in files:
            relative = path.relative_to(directory).as_posix()
            result = run(cli, "skills", "show", directory.name, relative)
            if result.returncode != 0 or result.stdout != path.read_bytes():
                fail(f"`cmux skills show {directory.name} {relative}` did not print the file exactly "
                     f"(exit {result.returncode}, {len(result.stdout)} of {path.stat().st_size} bytes)")
        listed = run(cli, "skills", "files", directory.name).stdout.decode().splitlines()
        if listed != [p.relative_to(directory).as_posix() for p in files]:
            fail(f"`cmux skills files {directory.name}` listed {listed}")


def test_every_referenced_skill_file_exists(cli: str) -> None:
    pattern = re.compile(r"cmux skills show ([a-z0-9-]+)(?: ([^\s`\"'>|]+))?")
    for directory in skill_dirs():
        for match in pattern.finditer((directory / "SKILL.md").read_text(encoding="utf-8")):
            args = ["skills", "show", match.group(1)] + ([match.group(2)] if match.group(2) else [])
            if run(cli, *args).returncode != 0:
                fail(f"{directory.name}/SKILL.md tells agents to run `cmux {' '.join(args)}`, which fails")


def test_paths_outside_the_skill_are_refused(cli: str) -> None:
    skill = skill_dirs()[0].name
    for path in ("../" + skill + "/SKILL.md", "/etc/hosts", "references/../SKILL.md",
                 "references/../../" + skill + "/SKILL.md", "./SKILL.md", ".", "..", "", "references",
                 "references/", "SKILL.md/", "missing.md"):
        result = run(cli, "skills", "show", skill, path)
        if result.returncode != 1 or result.stdout:
            fail(f"`cmux skills show {skill} {path!r}` exited {result.returncode} and printed "
                 f"{len(result.stdout)} bytes; expected exit 1 and nothing on stdout")


def test_symlink_out_of_a_skill_is_refused(cli: str) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        resources = Path(tmp) / "Fake.app" / "Contents" / "Resources"
        (resources / "bin").mkdir(parents=True)
        fake_cli = resources / "bin" / "cmux"
        shutil.copy2(cli, fake_cli)
        skill = resources / "agent-skills" / "probe"
        skill.mkdir(parents=True)
        (skill / "SKILL.md").write_text("---\nname: probe\ndescription: Probe skill\n---\nbody\n")
        secret = Path(tmp) / "secret.txt"
        secret.write_text("outside the skill\n")
        (skill / "leak.md").symlink_to(secret)
        (skill / "inside.md").write_text("inside\n")
        (skill / "alias.md").symlink_to(skill / "inside.md")

        listed = run(str(fake_cli), "skills", "list")
        if listed.returncode != 0 or listed.stdout.decode().strip() != "probe  Probe skill":
            fail(f"copied CLI did not read the skills next to it: {listed.stdout!r} {listed.stderr!r}")
        leak = run(str(fake_cli), "skills", "show", "probe", "leak.md")
        if leak.returncode != 1 or leak.stdout:
            fail(f"a symlink leading out of the skill was followed: exit {leak.returncode}, {leak.stdout!r}")
        alias = run(str(fake_cli), "skills", "show", "probe", "alias.md")
        if alias.returncode != 0 or alias.stdout != b"inside\n":
            fail(f"a symlink to a file inside the skill was refused: exit {alias.returncode}, {alias.stderr!r}")


def test_errors(cli: str) -> None:
    cases = [
        (("skills", "show", "no-such-skill"), 1),
        (("skills", "files", "no-such-skill"), 1),
        (("skills", "show"), 2),
        (("skills", "show", "a", "b", "c"), 2),
        (("skills", "frobnicate"), 2),
        (("skills", "list", "extra"), 2),
    ]
    for args, code in cases:
        result = run(cli, *args)
        if result.returncode != code or result.stdout:
            fail(f"`cmux {' '.join(args)}` exited {result.returncode} with stdout {result.stdout[:80]!r}; expected {code} and no stdout")
    unknown = run(cli, "skills", "show", "no-such-skill").stderr.decode()
    if "markdown-themes" not in unknown:
        fail(f"unknown-skill error does not list the available skills: {unknown!r}")
    help_text = run(cli, "skills", "--help")
    if help_text.returncode != 0 or b"cmux skills show <name>" not in help_text.stdout:
        fail(f"`cmux skills --help` failed: {help_text.stdout[:200]!r}")


def main() -> int:
    cli = cli_path()
    test_every_bundled_skill_is_well_formed()
    test_list(cli)
    test_show_prints_files_byte_for_byte(cli)
    test_every_referenced_skill_file_exists(cli)
    test_paths_outside_the_skill_are_refused(cli)
    test_symlink_out_of_a_skill_is_refused(cli)
    test_errors(cli)
    if FAILURES:
        print(f"{len(FAILURES)} failure(s)")
        return 1
    print("PASS: cmux skills")
    return 0


if __name__ == "__main__":
    sys.exit(main())
