#!/usr/bin/env bash
set -euo pipefail

# Runs tests_v2 (or, with --suite tests, the tests/ suite; see run-tests-v1.sh)
# against its own tagged Debug build of cmux, and only that build.
#
# Containment: this script builds (scripts/reload.sh --tag), launches, kills and
# talks to exactly one app instance — "cmux DEV <tag>.app" with bundle id
# com.cmuxterm.app.debug.<tag> and socket /tmp/cmux-debug-<tag>.sock. It never
# touches another cmux process (the user's own cmux, other tagged builds) or any
# other socket, and it scrubs every inherited CMUX_*/CLAUDE*/GHOSTTY_* variable so
# a run started from inside a cmux terminal cannot reach the outer app.
#
# SSH tests: the docker ones start their own sshd container; the rest need a host in
# CMUX_SSH_TEST_HOST (with CMUX_SSH_TEST_PORT/_IDENTITY/_OPTIONS), which is passed through.
#
# Usage: ./scripts/run-tests-v2.sh [--suite tests_v2|tests] [--tag <tag>] [--derived-data <path>] [--no-build] [test files ...]
#   --suite <dir>           Suite whose cmux.py client bootstraps the app and whose
#                           test_*.py run by default (default: tests_v2).
#   --tag <tag>             Tag for the test build (default: tests-v2).
#   --derived-data <path>   DerivedData for the build (default: reload.sh's per-tag path).
#   --no-build              Reuse an existing build of that tag.
#   With no test files, runs every <suite>/test_*.py.
#   A file that fails is relaunched and retried (3 attempts); a pass after a retry
#   prints FLAKY so flakiness stays visible.

cd "$(dirname "$0")/.."

SUITE="tests_v2"
TAG="tests-v2"
DERIVED_DATA=""
BUILD=1
FILES=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --tag)
      TAG="${2:-}"
      shift 2
      ;;
    --derived-data)
      DERIVED_DATA="${2:-}"
      shift 2
      ;;
    --no-build)
      BUILD=0
      shift
      ;;
    --suite)
      SUITE="${2:-}"
      shift 2
      ;;
    -h|--help)
      sed -n '2,25p' "$0"
      exit 0
      ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done

case "$SUITE" in
  tests_v2|tests) ;;
  *) echo "ERROR: --suite must be tests_v2 or tests" >&2; exit 2 ;;
esac

# Same sanitizers as scripts/reload.sh, so the paths below are the ones it builds.
TAG_SLUG="$(echo "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//; s/-+/-/g')"
TAG_ID="$(echo "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//; s/\.+/./g')"
if [ -z "$TAG_SLUG" ] || [ -z "$TAG_ID" ]; then
  echo "ERROR: --tag must contain at least one letter or digit" >&2
  exit 2
fi

APP_NAME="cmux DEV ${TAG_SLUG}"
DERIVED_DATA="${DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/cmux-${TAG_SLUG}}"
APP="$DERIVED_DATA/Build/Products/Debug/${APP_NAME}.app"
EXE="$APP/Contents/MacOS/cmux DEV"
CLI="$APP/Contents/Resources/bin/cmux"
SOCK="/tmp/cmux-debug-${TAG_SLUG}.sock"
BUNDLE_ID="com.cmuxterm.app.debug.${TAG_ID}"
APP_LOG="/tmp/cmux-tests-v2-${TAG_SLUG}.log"

# Remove every inherited cmux/Claude/Ghostty variable from the app and test environments.
# CMUX_SSH_TEST_* stay: they are inputs the caller sets for the SSH tests (the host to
# connect to), never context inherited from a cmux terminal.
SCRUB=()
while IFS= read -r name; do
  SCRUB+=(-u "$name")
done < <(env | grep -E -o '^(CMUX|CLAUDE|GHOSTTY)[A-Za-z0-9_]*=' | grep -v '^CMUX_SSH_TEST_' | sed 's/=$//')
scrubbed() {
  env ${SCRUB[@]+"${SCRUB[@]}"} "$@"
}

if [ "$BUILD" -eq 1 ]; then
  echo "== build ($APP_NAME) =="
  scrubbed ./scripts/reload.sh --tag "$TAG" --derived-data "$DERIVED_DATA" --no-global-cli-links
fi
if [ ! -x "$EXE" ]; then
  echo "ERROR: tagged app not found at $APP (build it with ./scripts/reload.sh --tag $TAG)" >&2
  exit 1
fi

APP_PID=""

# A tagged build launched by reload.sh or `open` gets the dev-only environment from its
# Info.plist LSEnvironment; this script execs the binary directly, so it passes the part
# the tests need itself. Without CMUX_REMOTE_DAEMON_ALLOW_LOCAL_BUILD a Debug build has no
# cmuxd-remote for the remote host ("does not include a verified cmuxd-remote manifest"),
# so every SSH test that needs the remote daemon fails. The app's throwaway HOME would
# give that `go build` an empty module and build cache on every launch, so the build
# reads the developer's Go module cache and keeps its build cache in a runner-owned dir.
APP_DEV_ENV=(CMUX_REMOTE_DAEMON_ALLOW_LOCAL_BUILD=1 CMUXTERM_REPO_ROOT="$PWD")
if command -v go >/dev/null 2>&1; then
  APP_DEV_ENV+=(GOMODCACHE="$(go env GOMODCACHE)" GOCACHE="${TMPDIR:-/tmp}/cmux-tests-v2-gocache")
fi

# PIDs of this tag's app executable, matched by its full path (never by process name).
own_app_pids() {
  pgrep -f -x "${EXE}.*" 2>/dev/null || true
}

stop_app() {
  local pids
  pids="$( { [ -n "$APP_PID" ] && echo "$APP_PID"; own_app_pids; } | sort -u)"
  if [ -n "$pids" ]; then
    # shellcheck disable=SC2086
    kill $pids 2>/dev/null || true
    for _ in {1..50}; do
      [ -z "$(own_app_pids)" ] && break
      sleep 0.1
    done
    pids="$(own_app_pids)"
    # shellcheck disable=SC2086
    [ -z "$pids" ] || kill -9 $pids 2>/dev/null || true
  fi
  APP_PID=""
  # Only this tag's socket; the app recreates it on launch.
  rm -f "$SOCK"
  # Only the throwaway home and ZDOTDIR this script created for the stopped app.
  local dir
  for dir in "${TEST_HOME:-}" "${TEST_ZDOTDIR:-}"; do
    case "$dir" in
      */cmux-tests-v2-home.*|*/cmux-tests-v2-zdotdir.*) rm -rf "$dir" ;;
    esac
  done
  TEST_HOME=""
  TEST_ZDOTDIR=""
}

launch_and_wait() {
  stop_app

  # Launch directly with UI test mode enabled so startup follows deterministic test codepaths.
  # Terminals get an empty ZDOTDIR: a developer's zsh startup files (plugins, prompts) made
  # shells swallow early Ctrl+D in the split/ctrl+d stress tests.
  TEST_ZDOTDIR="$(mktemp -d "${TMPDIR:-/tmp}/cmux-tests-v2-zdotdir.XXXXXX")"
  # The app gets a throwaway home so it never reads or writes the developer's
  # ~/.config/cmux, ~/.config/ghostty, ~/.local/state/cmux or preferences.
  # CFFIXED_USER_HOME moves Foundation's home (it ignores HOME). Socket mode comes
  # from the argument domain instead of a `defaults write` into the real home.
  # Short like a real home: the app derives Unix socket paths (104-byte limit) from it.
  TEST_HOME="$(mktemp -d /tmp/cmux-tests-v2-home.XXXXXX)"
  HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" XDG_CONFIG_HOME="$TEST_HOME/.config" \
    ZDOTDIR="$TEST_ZDOTDIR" scrubbed CMUX_TAG="$TAG_SLUG" CMUX_UI_TEST_MODE=1 \
    ${APP_DEV_ENV[@]+"${APP_DEV_ENV[@]}"} \
    "$EXE" -socketControlMode full >"$APP_LOG" 2>&1 &
  APP_PID=$!

  for _ in {1..120}; do
    [ -S "$SOCK" ] && break
    if ! kill -0 "$APP_PID" 2>/dev/null; then
      echo "ERROR: $APP_NAME exited during launch; log: $APP_LOG" >&2
      tail -n 40 "$APP_LOG" >&2 || true
      exit 1
    fi
    sleep 0.25
  done
  if [ ! -S "$SOCK" ]; then
    echo "ERROR: Socket not ready at $SOCK; log: $APP_LOG" >&2
    exit 1
  fi

  echo "== wait ready =="
  scrubbed CMUX_SOCKET_PATH="$SOCK" CMUX_TEST_SUITE_DIR="$SUITE" uv run --no-project python - <<'PY'
import time
import os
import sys

sys.path.insert(0, os.path.join(os.getcwd(), os.environ["CMUX_TEST_SUITE_DIR"]))
from cmux import cmux  # type: ignore

socket_path = os.environ["CMUX_SOCKET_PATH"]
deadline = time.time() + 30.0
last = None
client = None
while time.time() < deadline:
    try:
        client = cmux(socket_path)
        client.connect()
        break
    except Exception as e:
        last = e
        time.sleep(0.1)
else:
    raise SystemExit(f"ERROR: Socket path exists but connect keeps failing: {last}")

workspace_ready = False
while time.time() < deadline:
    try:
        _ = client.current_workspace()
        # Many focus-sensitive tests require the main window to be key.
        try:
            client.activate_app()
        except Exception:
            pass
        workspace_ready = True
        break
    except Exception as e:
        last = e
        time.sleep(0.1)

if not workspace_ready:
    print(f"WARN: continuing without workspace-ready state: {last}")

# Use a fresh connection to avoid stale-listener races where the first connection succeeds but
# immediate reconnects fail with ECONNREFUSED.
probe_deadline = time.time() + 10.0
while time.time() < probe_deadline:
    probe = None
    try:
        probe = cmux(socket_path)
        probe.connect()
        if not probe.ping():
            raise RuntimeError("ping returned false")
        print("ready")
        break
    except Exception as e:
        last = e
        time.sleep(0.1)
    finally:
        if probe is not None:
            try:
                probe.close()
            except Exception:
                pass
else:
    raise SystemExit(f"ERROR: Ready-check reconnect/ping failed: {last}")

# Force a single fresh workspace so startup-state restoration doesn't leave tests
# focused on non-terminal panels (which breaks read_screen/read_terminal_text assumptions)
# or with extra pre-existing workspaces that make ordering-dependent tests flaky.
bootstrap_last = None
for _ in range(3):
    try:
        existing_ids = []
        try:
            existing_ids = [row[1] for row in client.list_workspaces() if len(row) >= 2]
        except Exception:
            existing_ids = []

        ws_id = client.new_workspace()
        client.select_workspace(ws_id)

        for old_id in existing_ids:
            if old_id == ws_id:
                continue
            try:
                client.close_workspace(old_id)
            except Exception:
                pass

        surfaces = client.list_surfaces()
        if not surfaces:
            raise RuntimeError("new workspace has no surfaces")
        client.focus_surface(0)
        break
    except Exception as e:
        bootstrap_last = e
        time.sleep(0.2)
else:
    raise SystemExit(f"ERROR: Failed to bootstrap fresh terminal workspace: {bootstrap_last}")

window_last = None
window_deadline = time.time() + 10.0
while time.time() < window_deadline:
    try:
        health = client.surface_health()
        if any(bool(row.get("in_window")) for row in health):
            break
        client.activate_app()
    except Exception as e:
        window_last = e
    time.sleep(0.1)
else:
    print(f"WARN: no in-window terminal surface detected before test start: {window_last}")

if client is not None:
    try:
        client.close()
    except Exception:
        pass
PY
}

run_test() {
  scrubbed \
    CMUX_SOCKET_PATH="$SOCK" \
    CMUX_TAG="$TAG_SLUG" \
    CMUX_BUNDLE_ID="$BUNDLE_ID" \
    CMUX_CLI_BIN="$CLI" \
    CMUX_BUNDLED_CLI_PATH="$CLI" \
    CMUX_APP_PATH="$APP" \
    uv run --no-project python "$1"
}

run_test_with_retry() {
  local f="$1"
  local attempts=3
  local n=1

  while [ "$n" -le "$attempts" ]; do
    echo "RUN  $f (attempt $n/$attempts)"
    if run_test "$f"; then
      [ "$n" -gt 1 ] && echo "FLAKY $f (passed on attempt $n/$attempts)"
      return 0
    fi

    if [ "$n" -ge "$attempts" ]; then
      return 1
    fi

    echo "WARN: attempt $n failed for $f; relaunching and retrying" >&2
    echo "== relaunch (retry) =="
    prepare_app_for "$f"
    n=$((n + 1))
  done

  return 1
}

# A file whose header carries this marker launches its own instance of the build
# from CMUX_APP_PATH (with its own home and config) and refuses to run while another
# instance is up, so the runner stops its app instead of launching one for it.
SELF_LAUNCH_MARKER='# cmux-tests-v2: launches-own-app'

prepare_app_for() {
  if grep -qxF "$SELF_LAUNCH_MARKER" "$1"; then
    stop_app
  else
    launch_and_wait
  fi
}

trap stop_app EXIT

if [ "${#FILES[@]}" -eq 0 ]; then
  for f in "$SUITE"/test_*.py; do
    FILES+=("$f")
  done
fi

echo "== tests (v2) against $APP_NAME ($SOCK) =="
# Every file runs; a failure is reported, not a reason to stop the suite.
failed=()
for f in "${FILES[@]}"; do
  echo "== launch ($(basename "$f")) =="
  prepare_app_for "$f"
  if ! run_test_with_retry "$f"; then
    echo "FAIL $f" >&2
    failed+=("$f")
  fi
done

echo "== summary: $(( ${#FILES[@]} - ${#failed[@]} ))/${#FILES[@]} passed =="
for f in ${failed[@]+"${failed[@]}"}; do
  echo "FAILED $f"
done
[ "${#failed[@]}" -eq 0 ]
