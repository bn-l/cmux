#!/usr/bin/env python3
# cmux-tests-v2: launches-own-app
"""
Markdown viewer themes end to end, following the markdown-themes skill's own
steps with the real CLI against a real app.

The test owns its environment:
  - It launches its own instance of the tagged Debug build named by CMUX_APP_PATH
    ("cmux DEV <tag>.app", bundle id com.cmuxterm.app.debug.<tag>, socket
    /tmp/cmux-debug-<tag>.sock) with a throwaway home, and kills only that
    process. It fails instead of sharing or killing a running instance.
  - Theme files and cmux.json live in that home; the developer's
    ~/.config/cmux is never read or written.
  - Rendered colours come from `debug.markdown.eval` (Debug builds only).

Missing prerequisites fail the test; nothing is skipped.
"""

import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cmux import cmux, cmuxError

SCRUB_PREFIXES = ("CMUX", "CLAUDE", "GHOSTTY")

# Probes: name -> [selector, CSS property].
PROBES = {
    "text": ["#content", "color"],
    "link": ["#content p a", "color"],
    "heading": ["#content h2", "color"],
    "page": ["#content table tbody tr:nth-child(1)", "background-color"],
    "codeBlock": [".cmux-code-block pre", "background-color"],
    "keyword": [".hljs-keyword", "color"],
}

# High-contrast colours so `validate --strict` passes; each differs from the
# built-in theme so a fallback is visible.
LIGHT = {"text": "#102030", "link": "#0a4fb0", "heading": "#301040", "keyword": "#9a1020"}
DARK = {"text": "#f0f4f8", "link": "#8ab4ff", "heading": "#ffd0f0", "keyword": "#ff9e9e"}
# The built-in palette's other contrast warnings, fixed (keyword comes from LIGHT/DARK).
CLEAN = {("light", "builtIn"): "#8a3f00", ("light", "tag"): "#116329",
         ("light", "additionText"): "#116329", ("dark", "section"): "#79c0ff"}


class TestFailure(Exception):
    pass


def rgb(hex_colour: str) -> str:
    h = hex_colour.lstrip("#")
    return f"rgb({int(h[0:2], 16)}, {int(h[2:4], 16)}, {int(h[4:6], 16)})"


class TaggedApp:
    """One private instance of a tagged Debug build with its own home, torn down on exit."""

    def __init__(self, app_path: str) -> None:
        app = Path(app_path)
        info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
        bundle_id = str(info.get("CFBundleIdentifier", ""))
        if not re.fullmatch(r"com\.cmuxterm\.app\.debug\..+", bundle_id):
            raise TestFailure(f"refusing to drive {app}: bundle id {bundle_id!r} is not a tagged Debug build")
        if not app.name.startswith("cmux DEV ") or not app.name.endswith(".app"):
            raise TestFailure(f"refusing to drive {app}: expected an app named 'cmux DEV <tag>.app'")
        self.tag = re.sub(r"[^a-z0-9]+", "-", app.name[len("cmux DEV "):-len(".app")].lower()).strip("-")
        self.socket_path = f"/tmp/cmux-debug-{self.tag}.sock"
        self.executable = app / "Contents" / "MacOS" / "cmux DEV"
        self.cli = os.environ.get("CMUX_CLI_BIN") or str(app / "Contents" / "Resources" / "bin" / "cmux")
        for path in (self.executable, Path(self.cli)):
            if not os.access(path, os.X_OK):
                raise TestFailure(f"missing executable: {path}")
        self.tmp = Path(tempfile.mkdtemp(prefix="cmux-md-themes-"))
        # Short like a real home: the app derives Unix socket paths (104-byte limit) from it.
        self.home = Path(tempfile.mkdtemp(prefix="cmux-mt-", dir="/tmp"))
        self.themes = self.home / ".config" / "cmux" / "markdown-themes"
        self.process: "subprocess.Popen[bytes] | None" = None

    def env(self) -> dict:
        env = {k: v for k, v in os.environ.items() if not k.startswith(SCRUB_PREFIXES)}
        # Foundation's home ignores HOME; CFFIXED_USER_HOME moves it.
        env.update(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / ".config"))
        return env

    def __enter__(self) -> "TaggedApp":
        running = subprocess.run(["pgrep", "-f", "-x", f"{self.executable}.*"], capture_output=True, text=True)
        if running.stdout.strip():
            raise TestFailure(f"another instance of the app under test is already running ({self.executable})")
        Path(self.socket_path).unlink(missing_ok=True)
        env = self.env()
        env.update(CMUX_TAG=self.tag, CMUX_UI_TEST_MODE="1")
        log = open(self.tmp / "app.log", "wb")
        self.process = subprocess.Popen(
            [str(self.executable), "-socketControlMode", "full"], env=env, stdout=log, stderr=subprocess.STDOUT
        )
        log.close()
        try:
            self._wait_ready()
        except BaseException:
            self.__exit__(None, None, None)
            raise
        return self

    def _wait_ready(self) -> None:
        assert self.process is not None
        deadline = time.time() + 30
        while time.time() < deadline:
            if self.process.poll() is not None:
                raise TestFailure(f"app under test exited during launch: {(self.tmp / 'app.log').read_text(errors='replace')[-2000:]}")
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

    def run(self, *args: str) -> subprocess.CompletedProcess:
        env = self.env()
        env["CMUX_SOCKET_PATH"] = self.socket_path
        return subprocess.run([self.cli, *args], capture_output=True, text=True, env=env, timeout=30, check=False)

    def run_ok(self, *args: str) -> str:
        result = self.run(*args)
        if result.returncode != 0:
            raise TestFailure(f"`cmux {' '.join(args)}` exited {result.returncode}: {result.stderr.strip() or result.stdout.strip()}")
        return result.stdout


def open_viewer(app: TaggedApp, sample: Path, *flags: str) -> str:
    payload = json.loads(app.run_ok("--json", "--id-format", "uuids", "markdown", "open", str(sample), *flags))
    return payload["surface_id"]


def viewer_state(client: cmux, surface_id: str) -> dict:
    script = (
        "(function(probes) { var out = {}; Object.keys(probes).forEach(function(name) {"
        " var el = document.querySelector(probes[name][0]);"
        " out[name] = el ? getComputedStyle(el).getPropertyValue(probes[name][1]) : null; });"
        f" return out; }})({json.dumps(PROBES)})"
    )
    result = client._call("debug.markdown.eval", {"surface_id": surface_id, "script": script})
    state = json.loads(result["json"]) or {}
    state["theme_id"] = result["theme_id"]
    state["mode"] = result["mode"]
    state["theme_problem"] = result["theme_problem"]
    return state


def wait_for(description: str, client: cmux, surface_id: str, condition) -> dict:
    last: dict = {}
    deadline = time.time() + 15
    while time.time() < deadline:
        try:
            last = viewer_state(client, surface_id)
            if condition(last):
                return last
        except cmuxError as error:
            last = {"error": str(error)}
        time.sleep(0.2)
    raise TestFailure(f"timed out waiting for {description}; last state: {last}")


def write_theme(path: Path, light: dict, dark: dict, base: dict) -> None:
    theme = json.loads(json.dumps(base))
    theme["name"] = "End to end"
    for mode, colours in (("light", light), ("dark", dark)):
        theme[mode]["followTerminalBackground"] = False
        theme[mode].pop("mermaid", None)
        theme[mode].pop("vega", None)
        theme[mode]["colors"].update(text=colours["text"], link=colours["link"], heading=colours["heading"])
        theme[mode]["syntax"]["keyword"] = colours["keyword"]
    for (mode, key), value in CLEAN.items():
        theme[mode]["syntax"][key] = value
    # Write in place, as an editor or `>` does.
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(theme, indent=2))


def check(condition: bool, message: str) -> None:
    if not condition:
        raise TestFailure(message)


def main() -> int:
    app_path = os.environ.get("CMUX_APP_PATH", "")
    if not app_path:
        print("FAIL: set CMUX_APP_PATH to a tagged Debug build ('cmux DEV <tag>.app')")
        return 1
    try:
        with TaggedApp(app_path) as app, cmux(app.socket_path) as client:
            # Skill step 1: the themes folder.
            check(app.run_ok("markdown", "theme", "path").strip() == str(app.themes),
                  "`markdown theme path` does not point into the app's home")
            app.themes.mkdir(parents=True, exist_ok=True)

            # Steps 3-5: start from the built-in theme, write, validate strictly.
            base = json.loads(app.run_ok("markdown", "theme", "show", "default"))
            theme_file = app.themes / "e2e.json"
            write_theme(theme_file, LIGHT, DARK, base)
            validation = app.run("markdown", "theme", "validate", "--strict", str(theme_file))
            check(validation.returncode == 0, f"the test theme failed strict validation:\n{validation.stdout}")

            # Step 6: the sample, opened in both versions.
            sample = app.tmp / "sample.md"
            sample.write_text(app.run_ok("skills", "show", "markdown-themes", "sample.md"), encoding="utf-8")
            light_id = open_viewer(app, sample, "--theme", "e2e", "--mode", "light")
            dark_id = open_viewer(app, sample, "--theme", "e2e", "--mode", "dark")

            for surface_id, colours, mode, page in ((light_id, LIGHT, "light", base["light"]["background"]),
                                                    (dark_id, DARK, "dark", base["dark"]["background"])):
                state = wait_for(f"the {mode} viewer to render the theme", client, surface_id,
                                 lambda s: s.get("text") == rgb(colours["text"]))
                check(state["theme_id"] == "e2e" and state["mode"] == mode and state["theme_problem"] is None,
                      f"{mode} viewer state: {state}")
                for probe in ("link", "heading", "keyword"):
                    check(state[probe] == rgb(colours[probe]), f"{mode} {probe}: {state[probe]} != {rgb(colours[probe])}")
                check(state["page"] == rgb(page), f"{mode} page background {state['page']} != {rgb(page)}")

            # Saving the file recolours the open viewers.
            edited = dict(LIGHT, link="#6a1b9a")
            write_theme(theme_file, edited, DARK, base)
            wait_for("the edited link colour", client, light_id, lambda s: s.get("link") == rgb("#6a1b9a"))

            # A broken file falls back to the built-in theme and says why.
            theme_file.write_text("{ broken", encoding="utf-8")
            state = wait_for("the fallback to the built-in theme", client, light_id,
                             lambda s: s.get("theme_problem") is not None)
            check(state["link"] == rgb(base["light"]["colors"]["link"]), f"fallback link colour: {state['link']}")
            check("e2e" in state["theme_problem"], f"problem text does not name the theme: {state['theme_problem']}")
            listed = {e["id"]: e for e in json.loads(app.run_ok("markdown", "theme", "list", "--json")) if e["source"] == "user"}
            check(listed.get("e2e", {}).get("loaded") is False, f"theme list does not report the broken file: {listed}")

            # Fixing it brings the theme back without reopening.
            write_theme(theme_file, LIGHT, DARK, base)
            wait_for("the repaired theme", client, light_id,
                     lambda s: s.get("theme_problem") is None and s.get("link") == rgb(LIGHT["link"]))

            # Refusals.
            unknown = app.run("markdown", "open", str(sample), "--theme", "nope")
            check(unknown.returncode == 1 and "Unknown Markdown theme 'nope'" in unknown.stderr,
                  f"--theme nope: exit {unknown.returncode}, {unknown.stderr.strip()}")
            (app.themes / "broken.json").write_text("{", encoding="utf-8")
            time.sleep(1)
            broken = app.run("markdown", "open", str(sample), "--theme", "broken")
            check(broken.returncode == 1 and "has errors" in broken.stderr,
                  f"--theme broken: exit {broken.returncode}, {broken.stderr.strip()}")
            sideways = app.run("markdown", "open", str(sample), "--mode", "sideways")
            check(sideways.returncode == 2, f"--mode sideways: exit {sideways.returncode}")

            # The default from cmux.json: an open viewer that follows the default
            # switches, and new viewers start with it.
            following_id = open_viewer(app, sample)
            wait_for("a default viewer", client, following_id, lambda s: s.get("theme_id") == "default")
            settings = app.home / ".config" / "cmux" / "cmux.json"
            settings.write_text(json.dumps({"markdown": {"theme": "e2e"}}), encoding="utf-8")
            app.run_ok("reload-config")
            wait_for("the open viewer to follow the new default", client, following_id,
                     lambda s: s.get("theme_id") == "e2e" and s.get("theme_problem") is None)
            new_id = open_viewer(app, sample)
            wait_for("a new viewer to start with the new default", client, new_id, lambda s: s.get("theme_id") == "e2e")
    except (TestFailure, cmuxError, KeyError, json.JSONDecodeError) as error:
        print(f"FAIL: {error}")
        return 1
    print("PASS: Markdown viewer themes end to end")
    return 0


if __name__ == "__main__":
    sys.exit(main())
