#!/usr/bin/env python3
"""`cmux markdown theme` finds, prints and checks theme files without the app,
and the markdown-themes skill stays in step with the CLI and the theme format.

Set CMUX_CLI_BIN to the CLI inside a built app
(`.../cmux DEV <tag>.app/Contents/Resources/bin/cmux`).
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
DEFAULT_THEME = REPO / "Resources" / "markdown-viewer" / "themes" / "default.json"
SKILL = REPO / "Resources" / "agent-skills" / "markdown-themes"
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


class Home:
    """A throwaway HOME so the user's real ~/.config/cmux is never read."""

    def __init__(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name)
        self.themes = self.path / ".config" / "cmux" / "markdown-themes"

    def run(self, cli: str, *args: str, stdin: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
        env = {k: v for k, v in os.environ.items() if not re.match(r"^(CMUX|CLAUDE|GHOSTTY)", k)}
        env["HOME"] = str(self.path)
        # Foundation's home directory ignores HOME; this is what it honours.
        env["CFFIXED_USER_HOME"] = str(self.path)
        env["CMUX_SOCKET_PATH"] = "/nonexistent/cmux-theme-test.sock"
        return subprocess.run([cli, *args], input=stdin, capture_output=True, env=env, timeout=20, check=False)


# Fixes the five contrast warnings the built-in palette keeps on purpose.
CLEAN = dict(light__syntax__keyword="#a0111f", light__syntax__builtIn="#8a3f00", light__syntax__tag="#116329",
             light__syntax__additionText="#116329", dark__syntax__section="#79c0ff")


def theme_with(**changes: str) -> dict:
    theme = json.loads(DEFAULT_THEME.read_text())
    theme["name"] = "Test"
    for mode in ("light", "dark"):
        theme[mode]["followTerminalBackground"] = False
        theme[mode].pop("mermaid")
        theme[mode].pop("vega")
    for path, value in changes.items():
        mode, group, key = path.split("__")
        theme[mode][group][key] = value
    return theme


def test_path_list_and_show(cli: str) -> None:
    home = Home()
    result = home.run(cli, "markdown", "theme", "path")
    if result.returncode != 0 or result.stdout.decode().strip() != str(home.themes):
        fail(f"`markdown theme path` printed {result.stdout!r} (exit {result.returncode}); expected {home.themes}")

    home.themes.mkdir(parents=True)
    (home.themes / "good.json").write_text(json.dumps(theme_with(**CLEAN)))
    (home.themes / "broken.json").write_text("{ not json")
    (home.themes / "default.json").write_text(json.dumps(theme_with()))
    (home.themes / "Bad Name.json").write_text(json.dumps(theme_with()))

    listed = home.run(cli, "markdown", "theme", "list", "--json")
    try:
        entries = {(entry["source"], entry["id"]): entry for entry in json.loads(listed.stdout)}
    except (json.JSONDecodeError, KeyError, TypeError):
        fail(f"`markdown theme list --json` printed {listed.stdout[:300]!r} {listed.stderr[:300]!r}")
        return
    expectations = {
        "default": ("builtIn", True),
        "good": ("user", True),
        "broken": ("user", False),
        "Bad Name": ("user", False),
    }
    for id, (source, loaded) in expectations.items():
        entry = entries.get((source, id))
        if not entry or entry["source"] != source or entry["loaded"] != loaded:
            fail(f"theme list entry for {id!r} is {entry!r}; expected source {source}, loaded {loaded}")
    user_default = [e for e in json.loads(listed.stdout) if e["id"] == "default" and e["source"] == "user"]
    if not user_default or user_default[0]["loaded"] or "built-in" not in user_default[0]["errors"][0]["message"]:
        fail(f"a user default.json was not refused: {user_default!r}")

    text = home.run(cli, "markdown", "theme", "list").stdout.decode()
    if not re.search(r"^default +built-in +warnings: 5 +Default$", text, re.M) \
            or not re.search(r"^good +user +ok +Test$", text, re.M) \
            or not re.search(r"^broken +user +errors: 1 +broken$", text, re.M):
        fail(f"`markdown theme list` text output is wrong:\n{text}")

    shown = home.run(cli, "markdown", "theme", "show", "default")
    if shown.returncode != 0 or shown.stdout != DEFAULT_THEME.read_bytes():
        fail(f"`markdown theme show default` did not print the built-in file exactly (exit {shown.returncode})")
    good = home.run(cli, "markdown", "theme", "show", "good")
    if good.stdout != (home.themes / "good.json").read_bytes():
        fail("`markdown theme show good` did not print the user file exactly")
    missing = home.run(cli, "markdown", "theme", "show", "nope")
    if missing.returncode != 1 or missing.stdout or b"default" not in missing.stderr:
        fail(f"`markdown theme show nope`: exit {missing.returncode}, stderr {missing.stderr!r}")


def test_validate(cli: str) -> None:
    home = Home()
    folder = home.path / "work"
    folder.mkdir()

    def validate(name: str, content: str, *flags: str) -> subprocess.CompletedProcess[bytes]:
        path = folder / name
        path.write_text(content)
        return home.run(cli, "markdown", "theme", "validate", *flags, str(path))

    ok = validate("clean.json", json.dumps(theme_with(**CLEAN)), "--strict")
    if ok.returncode != 0 or not ok.stdout.decode().strip().endswith("0 errors, 0 warnings"):
        fail(f"a clean theme failed --strict validation: exit {ok.returncode}\n{ok.stdout.decode()}{ok.stderr.decode()}")

    bad = validate("bad.json", json.dumps(theme_with(dark__colors__link="url(https://evil.example/x)", light__colors__text="red")))
    out = bad.stdout.decode()
    if bad.returncode != 1 or "dark.colors.link" not in out or "light.colors.text" not in out:
        fail(f"a theme with bad colours: exit {bad.returncode}\n{out}")
    if "Contrast is not checked until the errors are fixed." not in out:
        fail(f"validate does not say contrast was skipped because of errors:\n{out}")

    low = json.dumps(theme_with(light__colors__mutedText="#cccccc"))
    loose = validate("low.json", low)
    strict = validate("low.json", low, "--strict")
    if loose.returncode != 0 or "warning: light.colors.mutedText" not in loose.stdout.decode():
        fail(f"a low-contrast theme: exit {loose.returncode} without --strict\n{loose.stdout.decode()}")
    if strict.returncode != 1:
        fail(f"a low-contrast theme passed --strict: exit {strict.returncode}")

    piped = home.run(cli, "markdown", "theme", "validate", "-", stdin=DEFAULT_THEME.read_bytes())
    if piped.returncode != 0 or "0 errors, 5 warnings" not in piped.stdout.decode():
        fail(f"`markdown theme validate -` on the built-in theme: exit {piped.returncode}\n{piped.stdout.decode()}")
    strict_default = home.run(cli, "markdown", "theme", "validate", "--strict", str(DEFAULT_THEME))
    if strict_default.returncode != 1:
        fail("the built-in theme (5 known contrast warnings) passed --strict")

    as_json = home.run(cli, "markdown", "theme", "validate", "--json", str(folder / "bad.json"))
    try:
        report = json.loads(as_json.stdout)
        if report["valid"] is not False or report["contrast_checked"] is not False \
                or {e["path"] for e in report["errors"]} != {"dark.colors.link", "light.colors.text"}:
            fail(f"validate --json report is wrong: {report!r}")
    except (json.JSONDecodeError, KeyError):
        fail(f"validate --json printed {as_json.stdout[:300]!r}")

    home.themes.mkdir(parents=True)
    reserved = home.themes / "default.json"
    reserved.write_text(json.dumps(theme_with()))
    in_folder = home.run(cli, "markdown", "theme", "validate", str(reserved))
    if in_folder.returncode != 1 or "built-in" not in in_folder.stdout.decode():
        fail(f"validating default.json in the themes folder did not report the reserved id:\n{in_folder.stdout.decode()}")

    for args, code in [
        (("markdown", "theme", "validate", str(folder / "missing.json")), 1),
        (("markdown", "theme", "list", "--strict"), 2),
        (("markdown", "theme"), 2),
        (("markdown", "theme", "frobnicate"), 2),
        (("markdown", "theme", "show"), 2),
    ]:
        result = home.run(cli, *args)
        if result.returncode != code:
            fail(f"`cmux {' '.join(args)}` exited {result.returncode}; expected {code}")


def test_skill_matches_the_cli_and_the_format(cli: str) -> None:
    home = Home()
    skill = (SKILL / "SKILL.md").read_text()
    # Every flag a skill command uses appears in that command's help.
    for line in re.findall(r"^\s*(cmux [^\n]+)$", skill, re.M):
        words = line.split()
        command = words[1]
        help_text = home.run(cli, command, "--help")
        if help_text.returncode != 0:
            fail(f"the skill runs `{line.strip()}`, but `cmux {command} --help` exits {help_text.returncode}")
            continue
        for flag in (w for w in words if w.startswith("--")):
            if flag.encode() not in help_text.stdout:
                fail(f"the skill uses {flag} in `{line.strip()}`, which `cmux {command} --help` does not mention")
        if command == "markdown" and len(words) > 3 and words[2] == "theme" and words[3] not in help_text.stdout.decode():
            fail(f"the skill uses `markdown theme {words[3]}`, which the help does not list")

    # The format reference's key tables list exactly the theme's keys.
    reference = (SKILL / "references" / "format.md").read_text()
    theme = json.loads(DEFAULT_THEME.read_text())

    def table_keys(heading: str) -> set[str]:
        section = reference.split(f"## {heading}\n", 1)[1].split("\n## ", 1)[0]
        return set(re.findall(r"^\| `([A-Za-z]+)` \|", section, re.M))

    for heading, group in (("Colours", "colors"), ("Syntax", "syntax")):
        documented, actual = table_keys(heading), set(theme["light"][group])
        if documented != actual:
            fail(f"format.md {heading} table differs from the theme keys: missing {sorted(actual - documented)}, "
                 f"extra {sorted(documented - actual)}")
    mode_keys = table_keys("A mode")
    if mode_keys != {"background", "followTerminalBackground", "colors", "syntax", "mermaid", "vega"}:
        fail(f"format.md mode table lists {sorted(mode_keys)}")

    # The sample shows every element the recorded-look test measures.
    sample = (SKILL / "sample.md").read_text()
    for label, pattern in {
        "front matter": r"\A---\n",
        "h1-h6": r"^# .*\n(?:.*\n)*^## .*\n(?:.*\n)*^### .*\n(?:.*\n)*^#### .*\n(?:.*\n)*^##### .*\n(?:.*\n)*^###### ",
        "link": r"\]\(https://",
        "inline code": r"[^`]`[^`\n]+`[^`]",
        "kbd": r"<kbd>", "mark": r"<mark>", "quote": r"^> ", "table": r"^\| --- \|", "rule": r"^---$",
        "swift": r"^```swift$", "html": r"^```html$", "markdown": r"^```markdown$", "diff": r"^```diff$",
        "mermaid": r"^```mermaid$", "vega": r"^```vega-lite$",
    }.items():
        if not re.search(pattern, sample, re.M):
            fail(f"sample.md has no {label}")


def main() -> int:
    cli = cli_path()
    test_path_list_and_show(cli)
    test_validate(cli)
    test_skill_matches_the_cli_and_the_format(cli)
    if FAILURES:
        print(f"{len(FAILURES)} failure(s)")
        return 1
    print("PASS: cmux markdown theme")
    return 0


if __name__ == "__main__":
    sys.exit(main())
