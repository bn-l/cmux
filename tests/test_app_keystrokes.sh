#!/bin/bash
# Ctrl+C and Ctrl+D typed on the real keyboard path (System Events -> AppKit ->
# Ghostty key encoding -> PTY) reach the foreground job of a cmux terminal.
#
# Drives only its own tagged Debug build (CMUX_APP_PATH, see tagged_app_harness.sh)
# and refuses to type unless that app is frontmost. Needs Accessibility, so run it
# from Terminal.app, e.g. `CMUX_APP_PATH=".../cmux DEV <tag>.app" bash tests/test_app_keystrokes.sh`.

set -euo pipefail
. "$(dirname "$0")/tagged_app_harness.sh"

harness_init
harness_launch
OUT="$HARNESS_TMP/out"
mkdir -p "$OUT"

# Arrange: the terminal's shell is ready to run commands.
harness_cli send "echo ok > '$OUT/ready'\n" >/dev/null
harness_wait_file "$OUT/ready" "the terminal shell never ran a command" 30
harness_activate

# Ctrl+C interrupts a foreground `sleep 30`.
harness_cli send "echo started > '$OUT/sleep-started'; sleep 30\n" >/dev/null
harness_wait_file "$OUT/sleep-started" "sleep 30 did not start" 10
sleep 0.5
harness_key 'keystroke "c" using control down'
harness_cli send "echo \$? > '$OUT/sigint-rc'\n" >/dev/null
harness_wait_file "$OUT/sigint-rc" "Ctrl+C did not interrupt sleep 30" 10
sigint_rc="$(cat "$OUT/sigint-rc")"
[ "$sigint_rc" = "130" ] || harness_fail "expected sleep to end by SIGINT (status 130), got status $sigint_rc"

# Ctrl+D ends `cat` with EOF after the line it already read.
harness_cli send "echo started > '$OUT/cat-started'; cat > '$OUT/cat-out'; echo \$? > '$OUT/cat-rc'\n" >/dev/null
harness_wait_file "$OUT/cat-started" "cat did not start" 10
sleep 0.5
harness_cli send "hello from cmux\n" >/dev/null
sleep 0.3
harness_key 'keystroke "d" using control down'
harness_wait_file "$OUT/cat-rc" "Ctrl+D did not end cat with EOF" 10
cat_rc="$(cat "$OUT/cat-rc")"
[ "$cat_rc" = "0" ] || harness_fail "expected cat to exit 0 on EOF, got status $cat_rc"
[ "$(cat "$OUT/cat-out")" = "hello from cmux" ] || harness_fail "cat read unexpected input: $(cat "$OUT/cat-out" | od -c | head -3)"

echo "PASS: Ctrl+C interrupts and Ctrl+D ends input on the real keyboard path"
