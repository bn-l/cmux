#!/usr/bin/env python3
"""
Regression test: no third-party telemetry, crash reporting, analytics or
feedback service in this fork's code (merge policy in CLAUDE.md, extended
with the iOS app's upstream names).

Upstream ships Sentry, PostHog, a Resend-backed feedback API and, on iOS,
CmuxMobileAnalytics/CmuxMobileCrashReporting/CmuxClientConfig plus APNs token
upload through PushRegistrationService. An upstream merge can bring any of
them back under the old names; this fails loudly when it does.

Arrange: every product code and build file in the repo (Swift, TS/JS,
manifests, project files, CI workflows), excluding vendored trees and test
code (tests may name a marker to assert it is gone). The iOS markers apply to
the phone's code only: the Mac app still uses CmuxAuthRuntime for its own
sign-in.
Act: search for each forbidden marker.
Assert: no file contains one; the feedback API route does not exist.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SUFFIXES = {".swift", ".ts", ".tsx", ".js", ".mjs", ".json", ".yml", ".yaml", ".pbxproj", ".xcconfig", ".plist", ".sh", ".py", ".zig"}
EXCLUDED_DIRS = {"ghostty", "vendor", "node_modules", ".git", "DerivedData", ".build", "tests_v2_fixtures"}
EXCLUDED_FILES = {Path(__file__).resolve()}
FORBIDDEN = [
    r"import\s+Sentry\b", r"import\s+PostHog\b", r"import\s+posthog\b",
    r"\bSentrySDK\b", r"\bsentryBreadcrumb\b", r"\bsentryCaptureError\b",
    r"\bPostHogAnalytics\b", r"posthog\.capture", r"\bPostHogProvider\b", r"posthog-js", r"posthog-ios",
    r"sentry-cocoa", r"\bFeedbackComposer", r"\bSidebarFeedbackComposerSheet\b", r"api/feedback",
    r"\bRESEND_API_KEY\b", r"\bCMUX_FEEDBACK_", r"\bTelemetrySettings\b", r"\bsendAnonymousTelemetry\b",
    r"\bCMUX_CLI_SENTRY_DISABLED\b", r"\bCMUX_CLAUDE_HOOK_SENTRY_DISABLED\b",
    r"\bCmuxSentryTelemetry\b",
]
PHONE_FORBIDDEN = [
    r"\bCmuxMobileAnalytics\b", r"\bCmuxMobileCrashReporting\b", r"\bCmuxClientConfig\b",
    r"\bPushRegistrationService\b", r"\bPushRegistering\b", r"\bCmuxAuthRuntime\b", r"\bCMUXAuthCore\b",
    r"\bStackAuth\b", r"stack-auth",
]
PHONE_ROOTS = ("Packages/iOS/", "Packages/Shared/CMUXMobileCore/", "ios/")
# Comment-only lines are skipped: a doc comment recalling a removed service is
# not the service coming back.
COMMENT_PREFIXES = ("//", "/*", "*", "#")
PATTERN = re.compile("|".join(f"(?:{p})" for p in FORBIDDEN))
PHONE_PATTERN = re.compile("|".join(f"(?:{p})" for p in PHONE_FORBIDDEN))


def candidate_files():
    for path in REPO.rglob("*"):
        rel = path.relative_to(REPO)
        if any(part in EXCLUDED_DIRS for part in rel.parts):
            continue
        if any(part in {"tests", "Tests"} or part.endswith(("Tests", "UITests")) for part in rel.parts) or path.stem.endswith("Tests"):
            continue
        if path.is_file() and path.suffix in SUFFIXES and path.resolve() not in EXCLUDED_FILES:
            yield path


def main() -> int:
    hits = []
    for path in candidate_files():
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        rel = path.relative_to(REPO).as_posix()
        is_phone = rel.startswith(PHONE_ROOTS)
        for number, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith(COMMENT_PREFIXES):
                continue
            if PATTERN.search(line) or (is_phone and PHONE_PATTERN.search(line)):
                hits.append(f"{path.relative_to(REPO)}:{number}: {line.strip()[:140]}")
    if (REPO / "web" / "app" / "api" / "feedback").exists():
        hits.append("web/app/api/feedback exists")
    if hits:
        print("FAIL: telemetry/feedback markers found (see the merge policy in CLAUDE.md):")
        print("\n".join(hits))
        return 1
    print("PASS: no telemetry, analytics, crash reporting or feedback service markers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
