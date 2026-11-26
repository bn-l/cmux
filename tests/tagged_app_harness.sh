#!/usr/bin/env bash
# Shared harness for tests that drive a running cmux app (sourced, not run).
#
# Containment rules it enforces:
#   - The app under test is a tagged Debug build ("cmux DEV <tag>.app", bundle id
#     com.cmuxterm.app.debug.<tag>) named by CMUX_APP_PATH. Anything else (the
#     user's /Applications/cmux.app, an untagged "cmux DEV.app") is refused.
#   - Only the process this harness launched is killed, and only its socket
#     (/tmp/cmux-debug-<tag>.sock; a tagged bundle derives it from its bundle id)
#     is used or removed. If that build is already running (another runner's
#     instance), the test fails instead of sharing or killing it.
#   - Every inherited CMUX_*/CLAUDE*/GHOSTTY_* variable is scrubbed from the app
#     and CLI environments, and the CLI gets an empty Foundation home so no saved
#     socket password is sent.
#   - Ghostty config comes from a test-owned XDG_CONFIG_HOME, not the user's.
#   - A synthetic keystroke is only sent after System Events reports the launched
#     app process (by PID) as frontmost, checked in the same AppleScript call that
#     types it.
#
# Keystrokes need Accessibility for the responsible process. Run keystroke tests
# from Terminal.app (which holds that permission), never from inside cmux.

harness_fail() {
  echo "FAIL: $*" >&2
  exit 1
}

harness_init() {
  [ -n "${CMUX_APP_PATH:-}" ] || harness_fail "CMUX_APP_PATH must name a tagged Debug build (cmux DEV <tag>.app, built with ./scripts/reload.sh --tag <tag>)"
  [ -d "$CMUX_APP_PATH" ] || harness_fail "CMUX_APP_PATH does not exist: $CMUX_APP_PATH"
  HARNESS_APP="${CMUX_APP_PATH%/}"
  HARNESS_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$HARNESS_APP/Contents/Info.plist" 2>/dev/null || true)"
  case "$HARNESS_BUNDLE_ID" in
    com.cmuxterm.app.debug.?*) ;;
    *) harness_fail "refusing to drive $HARNESS_APP: bundle id '$HARNESS_BUNDLE_ID' is not a tagged Debug build (com.cmuxterm.app.debug.<tag>)" ;;
  esac
  local app_name
  app_name="$(basename "$HARNESS_APP" .app)"
  case "$app_name" in
    "cmux DEV "?*) HARNESS_TAG="${app_name#cmux DEV }" ;;
    *) harness_fail "refusing to drive $HARNESS_APP: expected an app named 'cmux DEV <tag>'" ;;
  esac
  HARNESS_EXE="$HARNESS_APP/Contents/MacOS/cmux DEV"
  HARNESS_CLI_BIN="$HARNESS_APP/Contents/Resources/bin/cmux"
  HARNESS_SOCK="/tmp/cmux-debug-${HARNESS_TAG}.sock"
  [ -x "$HARNESS_EXE" ] || harness_fail "missing app executable: $HARNESS_EXE"
  [ -x "$HARNESS_CLI_BIN" ] || harness_fail "missing bundled CLI: $HARNESS_CLI_BIN"

  HARNESS_TMP="$(mktemp -d "${TMPDIR:-/tmp}/cmux-tagged-app-test.XXXXXX")"
  mkdir -p "$HARNESS_TMP/xdg/ghostty" "$HARNESS_TMP/foundation-home"
  # The app's own throwaway home, short like a real one: the app derives Unix socket
  # paths (104-byte limit) from it.
  HARNESS_HOME="$(mktemp -d /tmp/cmux-tagged-home.XXXXXX)"
  : > "$HARNESS_TMP/xdg/ghostty/config"
  HARNESS_APP_PID=""

  HARNESS_SCRUB=()
  local name
  while IFS= read -r name; do
    HARNESS_SCRUB+=(-u "$name")
  done < <(env | grep -E -o '^(CMUX|CLAUDE|GHOSTTY)[A-Za-z0-9_]*=' | sed 's/=$//')
  trap harness_cleanup EXIT
}

# Extra Ghostty config lines for the app under test (call before harness_launch).
harness_ghostty_config() {
  printf '%s\n' "$@" >> "$HARNESS_TMP/xdg/ghostty/config"
}

harness_stop_app() {
  if [ -n "${HARNESS_APP_PID:-}" ]; then
    kill "$HARNESS_APP_PID" 2>/dev/null || true
    local _
    for _ in $(seq 1 50); do
      kill -0 "$HARNESS_APP_PID" 2>/dev/null || break
      sleep 0.1
    done
    kill -9 "$HARNESS_APP_PID" 2>/dev/null || true
    wait "$HARNESS_APP_PID" 2>/dev/null || true
    rm -f "$HARNESS_SOCK"
  fi
  HARNESS_APP_PID=""
}

harness_cleanup() {
  harness_stop_app
  [ -n "${HARNESS_TMP:-}" ] && rm -rf "$HARNESS_TMP"
  case "${HARNESS_HOME:-}" in /tmp/cmux-tagged-home.*) rm -rf "$HARNESS_HOME" ;; esac
}

harness_cli() {
  env ${HARNESS_SCRUB[@]+"${HARNESS_SCRUB[@]}"} CFFIXED_USER_HOME="$HARNESS_TMP/foundation-home" \
    "$HARNESS_CLI_BIN" --socket "$HARNESS_SOCK" "$@"
}

harness_launch() {
  [ -z "${HARNESS_APP_PID:-}" ] || harness_stop_app
  if pgrep -f -x "${HARNESS_EXE}.*" >/dev/null 2>&1; then
    harness_fail "another instance of the app under test is already running ($HARNESS_EXE); refusing to share or kill it"
  fi
  rm -f "$HARNESS_SOCK"
  # The app never sees the developer's home or preferences: HOME/CFFIXED_USER_HOME
  # point at a throwaway home and the socket mode comes from the argument domain.
  env ${HARNESS_SCRUB[@]+"${HARNESS_SCRUB[@]}"} \
    HOME="$HARNESS_HOME" CFFIXED_USER_HOME="$HARNESS_HOME" \
    XDG_CONFIG_HOME="$HARNESS_TMP/xdg" CMUX_TAG="$HARNESS_TAG" CMUX_UI_TEST_MODE=1 \
    "$HARNESS_EXE" -socketControlMode full > "$HARNESS_TMP/app.log" 2>&1 &
  HARNESS_APP_PID=$!
  local _
  for _ in $(seq 1 120); do
    if [ -S "$HARNESS_SOCK" ] && harness_cli ping >/dev/null 2>&1; then
      return 0
    fi
    kill -0 "$HARNESS_APP_PID" 2>/dev/null || harness_fail "app under test exited during launch: $(tail -n 20 "$HARNESS_TMP/app.log")"
    sleep 0.25
  done
  harness_fail "app under test never answered ping on $HARNESS_SOCK"
}

# Prints "<pid> <bundle id>" of the frontmost application process.
harness_frontmost() {
  osascript -e 'tell application "System Events" to tell (first application process whose frontmost is true) to return ((unix id) as text) & " " & bundle identifier' 2>/dev/null
}

harness_activate() {
  osascript -e "tell application \"System Events\" to set frontmost of (first application process whose unix id is $HARNESS_APP_PID) to true" >/dev/null 2>&1 || true
  local _ front=""
  for _ in $(seq 1 50); do
    front="$(harness_frontmost)"
    [ "${front%% *}" = "$HARNESS_APP_PID" ] && return 0
    sleep 0.1
  done
  harness_fail "app under test (pid $HARNESS_APP_PID, $HARNESS_BUNDLE_ID) did not become frontmost (frontmost: '${front:-unknown}'); refusing to send keystrokes"
}

# Sends one System Events key action (e.g. 'keystroke "c" using control down') to the
# app under test: brings it to the front, then types only if it is still the
# frontmost process, failing instead of typing into anything else.
harness_key() {
  local action="$1" out
  if ! out="$(osascript 2>&1 <<APPLESCRIPT
tell application "System Events"
  set frontmost of (first application process whose unix id is $HARNESS_APP_PID) to true
  delay 0.3
  set frontProcess to first application process whose frontmost is true
  if (unix id of frontProcess) is not $HARNESS_APP_PID then error "frontmost app is " & (bundle identifier of frontProcess) & " (pid " & (unix id of frontProcess) & "), not the app under test"
  $action
end tell
APPLESCRIPT
)"; then
    case "$out" in
      *"not allowed to send keystrokes"*|*"not allowed assistive access"*)
        harness_fail "System Events may not send keystrokes from this process (Accessibility). Run this test from Terminal.app. ($out)" ;;
      *) harness_fail "keystroke '$action' not sent: $out" ;;
    esac
  fi
}

# Waits until a file exists (and is non-empty), failing with $2 after $3 seconds.
harness_wait_file() {
  local path="$1" message="$2" timeout="${3:-10}" _
  for _ in $(seq 1 $((timeout * 10))); do
    [ -s "$path" ] && return 0
    sleep 0.1
  done
  harness_fail "$message (no $path after ${timeout}s; screen: $(harness_cli read-screen 2>/dev/null | tail -n 8 | tr '\n' '|'))"
}
