#!/usr/bin/env python3
"""
Regression test: the iPhone app and the Mac's mobile host talk to no server.

The personal phone app (PLAN_ios_app_without_servers.md) reaches only the
paired Mac over Tailscale. Upstream's app called cmux's servers (Stack auth,
device registry, presence, paired-Mac backup, feedback, push registration);
any of those coming back shows up as a URL literal for a network host.

Arrange: non-test, non-comment Swift lines in the phone's code and the Mac's
mobile code.
Act: collect every http(s)/ws(s) URL literal's host.
Assert: each host is on the allowlist below, where every entry is a link the
user opens themselves (nothing the app fetches on its own).
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ROOTS = ["Packages/iOS", "Packages/Shared/CMUXMobileCore", "ios", "Sources/Mobile"]
EXTRA_GLOBS = ["Sources/TerminalController+Mobile*.swift"]
ALLOWED_HOSTS = {
    "apps.apple.com": "Tailscale's App Store page, opened by the user from onboarding/setup help",
    "tailscale.com": "Tailscale's download page, opened by the user from onboarding/setup help",
    "duckduckgo.com": "the in-app browser's search engine, used only when the user searches there",
}
URL_LITERAL = re.compile(r'"(?:[^"\\]|\\.)*?\b(?:https?|wss?)://([A-Za-z0-9.\-]+)')
COMMENT_PREFIXES = ("//", "/*", "*")


def is_test_or_preview(path: Path) -> bool:
    return any(part in {"Tests", "tests", "Previews"} or part.endswith("Tests") for part in path.parts)


def sources():
    for root in ROOTS:
        yield from (REPO / root).rglob("*.swift")
    for pattern in EXTRA_GLOBS:
        yield from REPO.glob(pattern)


def allowed(host: str) -> bool:
    host = host.lower()
    if host == "example.com" or host.endswith(".example.com"):
        return True  # reserved documentation domain; never resolves to a server
    return any(host == h or host.endswith("." + h) for h in ALLOWED_HOSTS)


def main() -> int:
    hits = []
    scanned = 0
    for path in sources():
        rel = path.relative_to(REPO)
        if is_test_or_preview(rel):
            continue
        scanned += 1
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if line.lstrip().startswith(COMMENT_PREFIXES):
                continue
            for match in URL_LITERAL.finditer(line):
                if not allowed(match.group(1)):
                    hits.append(f"{rel}:{number}: {match.group(1)}")
    if scanned < 100:
        print(f"FAIL: only {scanned} mobile Swift files found; the source roots moved")
        return 1
    if hits:
        print("FAIL: network hosts in mobile code (the phone app must not talk to any server):")
        print("\n".join(hits))
        return 1
    print(f"PASS: {scanned} mobile Swift files name no server")
    return 0


if __name__ == "__main__":
    sys.exit(main())
