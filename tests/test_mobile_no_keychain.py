#!/usr/bin/env python3
"""
Regression test: the iPhone app and the Mac's mobile host never touch a
keychain.

The owner's rule: no keychain on the Mac or the phone. Pairing keys live in
files (the phone's device key is a Secure Enclave blob in Application
Support; the Mac's host key is a 0600 file), and the app has no
entitlements, so no keychain access group either.

Arrange: non-test Swift sources of the phone app and the Mac's mobile code;
the iOS app's directories.
Act: search for keychain APIs and entitlements files.
Assert: none.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ROOTS = ["Packages/iOS", "Packages/Shared/CMUXMobileCore", "ios", "Sources/Mobile"]
EXTRA_GLOBS = ["Sources/TerminalController+Mobile*.swift"]
KEYCHAIN = re.compile(r"\bSecItem[A-Z]\w*|\bkSecClass\w*|\bkSecAttrAccessGroup\b|\bSecKeychain\w*|keychain-access-groups|\bKeychain(Access|Store|Item)\b")


def sources():
    for root in ROOTS:
        yield from (REPO / root).rglob("*.swift")
    for pattern in EXTRA_GLOBS:
        yield from REPO.glob(pattern)


def main() -> int:
    hits = []
    scanned = 0
    for path in sources():
        rel = path.relative_to(REPO)
        if any(part in {"Tests", "tests"} or part.endswith("Tests") for part in rel.parts):
            continue
        scanned += 1
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if KEYCHAIN.search(line):
                hits.append(f"{rel}:{number}: {line.strip()[:120]}")
    for root in ["ios", "Packages/iOS"]:
        hits += [f"{p.relative_to(REPO)}: entitlements file" for p in (REPO / root).rglob("*.entitlements")]
    if scanned < 100:
        print(f"FAIL: only {scanned} mobile Swift files found; the source roots moved")
        return 1
    if hits:
        print("FAIL: keychain use in mobile code:")
        print("\n".join(hits))
        return 1
    print(f"PASS: {scanned} mobile Swift files use no keychain; the iOS app has no entitlements")
    return 0


if __name__ == "__main__":
    sys.exit(main())
