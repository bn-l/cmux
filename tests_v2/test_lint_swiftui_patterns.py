#!/usr/bin/env python3
"""
Lint test to catch SwiftUI patterns that cause performance issues.

This test checks for:
1. Text(_:style:) with auto-updating date styles (.time, .timer, .relative)
   These cause continuous view updates and can lead to high CPU usage.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from typing import List, Tuple


def get_repo_root():
    """Get the repository root directory."""
    # Try git first
    result = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
    )
    if result.returncode == 0:
        return Path(result.stdout.strip())

    # Fall back to finding cmux directory
    cwd = Path.cwd()
    if cwd.name == "cmux" or (cwd / "Sources").exists():
        return cwd
    if (cwd.parent / "cmux").exists():
        return cwd.parent / "cmux"

    # Last resort: use current directory
    return cwd


def find_swift_files(repo_root: Path) -> List[Path]:
    """Find all Swift files in Sources directory (excluding vendored code)."""
    sources_dir = repo_root / "Sources"
    if not sources_dir.exists():
        return []
    return list(sources_dir.rglob("*.swift"))


def check_autoupdating_text_styles(files: List[Path]) -> List[Tuple[Path, int, str]]:
    """
    Check for Text(_:style:) with auto-updating date styles.

    These patterns cause continuous SwiftUI view updates:
    - Text(date, style: .time)      - updates every second/minute
    - Text(date, style: .timer)     - updates continuously
    - Text(date, style: .relative)  - updates periodically
    - Text(date, style: .offset)    - updates periodically

    Instead, use static formatting:
    - Text(date.formatted(date: .omitted, time: .shortened))
    """
    violations = []

    # Patterns that indicate auto-updating Text with Date
    # The key patterns are: Text(something, style: .time/timer/relative/offset)
    problematic_patterns = [
        "style: .time",
        "style: .timer",
        "style: .relative",
        "style: .offset",
        "style:.time",
        "style:.timer",
        "style:.relative",
        "style:.offset",
    ]

    for file_path in files:
        try:
            content = file_path.read_text()
            lines = content.split('\n')

            for line_num, line in enumerate(lines, start=1):
                # Skip comments
                stripped = line.strip()
                if stripped.startswith("//"):
                    continue

                for pattern in problematic_patterns:
                    if pattern in line:
                        violations.append((file_path, line_num, line.strip()))
                        break
        except Exception as e:
            print(f"Warning: Could not read {file_path}: {e}", file=sys.stderr)

    return violations


def check_command_palette_caret_tint(repo_root: Path) -> List[str]:
    """Ensure command palette text inputs keep a caret that is visible in light and dark mode.

    A hard-coded `.tint(.white)` caret disappeared on the light palette background
    (upstream 7b59954a881), so the rename field tints its caret with the theme-aware
    sidebar foreground, and the search field (native AppKit NSTextField since upstream
    48ec60946fc) keeps AppKit's appearance-aware default caret.
    """
    content_view = repo_root / "Sources" / "ContentView.swift"
    if not content_view.exists():
        return [f"Missing expected file: {content_view}"]

    try:
        content = content_view.read_text()
    except Exception as e:
        return [f"Could not read {content_view}: {e}"]

    adaptive_tint = ".tint(Color(nsColor: sidebarActiveForegroundNSColor(opacity: 1.0)))"
    violations: List[str] = []

    if not re.search(
        r"CommandPaletteSearchFieldRepresentable\(\s*placeholder: commandPaletteSearchPlaceholder,\s*text: \$commandPaletteQuery,",
        content,
    ):
        violations.append(
            "Could not locate the command palette search input (CommandPaletteSearchFieldRepresentable bound to $commandPaletteQuery)"
        )

    search_field_blocks = [
        ("CommandPaletteNativeTextField", r"private final class CommandPaletteNativeTextField: NSTextField \{(?P<body>.*?)\n    \}\n"),
        ("CommandPaletteSearchFieldRepresentable", r"private struct CommandPaletteSearchFieldRepresentable: NSViewRepresentable \{(?P<body>.*?)\n    \}\n"),
    ]
    for label, pattern in search_field_blocks:
        match = re.search(pattern, content, flags=re.DOTALL)
        if not match:
            violations.append(f"Could not locate {label} in Sources/ContentView.swift")
            continue
        body = match.group("body")
        fixed_caret = re.search(r"insertionPointColor\s*=\s*(\.white|\.black|NSColor\.(white|black))|\.tint\(\.(white|black)\)", body)
        if fixed_caret:
            violations.append(
                f"{label} hard-codes a fixed caret color ({fixed_caret.group(0)}); it must stay appearance-aware"
            )

    if not re.search(
        r"style: \.singleLine\(\s*accessibilityIdentifier: \"CommandPaletteRenameField\",.*?text: \$commandPaletteRenameDraft,",
        content,
        flags=re.DOTALL,
    ):
        violations.append(
            "Could not locate the command palette rename input (.singleLine commandPaletteEditorField bound to $commandPaletteRenameDraft)"
        )

    single_line = re.search(
        r"case \.singleLine\(let accessibilityIdentifier, let focus, let onDeleteBackward\):\s*"
        r"TextField\(placeholder, text: text\)(?P<body>.*?)\.focused\(focus\)",
        content,
        flags=re.DOTALL,
    )
    if not single_line:
        violations.append("Could not locate the single-line commandPaletteEditorField TextField block in Sources/ContentView.swift")
    elif adaptive_tint not in single_line.group("body"):
        violations.append(f"Command palette single-line (rename) TextField must use `{adaptive_tint}`")

    return violations


def main():
    """Run the lint checks."""
    repo_root = get_repo_root()
    swift_files = find_swift_files(repo_root)

    print(f"Checking {len(swift_files)} Swift files for performance issues...")

    # Check for auto-updating Text styles
    style_violations = check_autoupdating_text_styles(swift_files)
    tint_violations = check_command_palette_caret_tint(repo_root)
    has_failures = False

    if style_violations:
        has_failures = True
        print("\n❌ LINT FAILURES: Auto-updating Text styles found")
        print("=" * 60)
        print("These patterns cause continuous SwiftUI view updates and high CPU usage:")
        print()

        for file_path, line_num, line in style_violations:
            rel_path = file_path.relative_to(repo_root)
            print(f"  {rel_path}:{line_num}")
            print(f"    {line}")
            print()

        print("FIX: Replace with static formatting:")
        print("  Instead of:  Text(date, style: .time)")
        print("  Use:         Text(date.formatted(date: .omitted, time: .shortened))")
        print()

    if tint_violations:
        has_failures = True
        print("\n❌ LINT FAILURES: Command palette caret tint drifted")
        print("=" * 60)
        print("The command palette search and rename text fields must keep an appearance-aware caret:")
        print()
        for message in tint_violations:
            print(f"  {message}")
        print()
        print("FIX: Tint the rename TextField with sidebarActiveForegroundNSColor and keep the search field's default AppKit caret.")
        print()

    if has_failures:
        return 1

    print("✅ No linted SwiftUI pattern regressions found")
    return 0


if __name__ == "__main__":
    sys.exit(main())
