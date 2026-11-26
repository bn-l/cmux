#!/bin/bash
# Ctrl+C pressed in a cmux terminal delivers SIGINT to the foreground process
# group: a script trapping INT around `sleep 30` must run its trap and exit 0
# instead of finishing the sleep.
#
# Drives only its own tagged Debug build (CMUX_APP_PATH, see tagged_app_harness.sh)
# and refuses to type unless that app is frontmost. Needs Accessibility, so run it
# from Terminal.app, e.g. `CMUX_APP_PATH=".../cmux DEV <tag>.app" bash tests/test_ctrl_signals.sh`.

set -euo pipefail
. "$(dirname "$0")/tagged_app_harness.sh"

harness_init
harness_launch
OUT="$HARNESS_TMP/out"
mkdir -p "$OUT"

# The scenario this test used to ask a person to run by hand.
cat > "$OUT/scenario.sh" <<'SCENARIO'
#!/bin/bash
trap 'echo "SIGINT received! Ctrl+C is working correctly."; exit 0' INT
echo started > "$1/scenario-started"
sleep 30
echo "ERROR: Sleep completed without interruption. Ctrl+C may not be working!"
exit 1
SCENARIO

# Arrange: the terminal's shell is ready to run commands.
harness_cli send "echo ok > '$OUT/ready'\n" >/dev/null
harness_wait_file "$OUT/ready" "the terminal shell never ran a command" 30
harness_activate

# Act: run the scenario in the foreground and press Ctrl+C.
harness_cli send "bash '$OUT/scenario.sh' '$OUT' > '$OUT/scenario.log' 2>&1; echo \$? > '$OUT/scenario-rc'\n" >/dev/null
harness_wait_file "$OUT/scenario-started" "the scenario script did not start" 10
sleep 0.5
harness_key 'keystroke "c" using control down'

# Assert: the trap ran and the script exited 0 well before the 30 s sleep.
harness_wait_file "$OUT/scenario-rc" "Ctrl+C did not interrupt the scenario's sleep 30" 10
rc="$(cat "$OUT/scenario-rc")"
[ "$rc" = "0" ] || harness_fail "scenario exited $rc, expected 0 from its INT trap; log: $(cat "$OUT/scenario.log")"
grep -q "SIGINT received!" "$OUT/scenario.log" || harness_fail "INT trap output missing; log: $(cat "$OUT/scenario.log")"

echo "PASS: Ctrl+C delivers SIGINT to the foreground job"
