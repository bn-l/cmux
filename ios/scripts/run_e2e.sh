#!/usr/bin/env bash
# End-to-end test of the phone app against a real Mac: a tagged cmux Debug
# build on this Mac (./scripts/reload.sh --tag <tag>), listening on loopback
# for the simulator (PLAN_ios_app_without_servers.md, phase 4).
#
# Everything it changes belongs to the tagged build or the simulator: the
# tagged build's own defaults domain and socket, and a fresh install of the
# phone app. Your cmux app is never touched.
#
# Needs the transcription server for the dictation step (ectoboy on
# 127.0.0.1:9477, or $CMUX_E2E_DICTATION_SERVER) and fails if it is down.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ios/scripts/run_e2e.sh [--mac-tag <tag>] [--simulator <name>]

  --mac-tag T      the tagged Mac build to test against (default main10-mobile)
  --simulator N    default "iPhone 17", or $IOS_SIMULATOR_NAME
EOF
}

MAC_TAG="main10-mobile"
SIMULATOR_NAME="${IOS_SIMULATOR_NAME:-iPhone 17}"
DICTATION_SERVER="${CMUX_E2E_DICTATION_SERVER:-http://127.0.0.1:9477/v1}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac-tag) MAC_TAG="${2:?--mac-tag needs a value}"; shift 2 ;;
    --simulator) SIMULATOR_NAME="${2:?--simulator needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="${TMPDIR:-/tmp}/cmux-e2e-${MAC_TAG}"
mkdir -p "$WORK"
MAC_APP="$HOME/Library/Developer/Xcode/DerivedData/cmux-${MAC_TAG}/Build/Products/Debug/cmux DEV ${MAC_TAG}.app"
SOCKET="/tmp/cmux-debug-${MAC_TAG}.sock"
CLI="$MAC_APP/Contents/Resources/bin/cmux"
[[ -x "$CLI" ]] || { echo "error: no tagged Mac build at $MAC_APP (run ./scripts/reload.sh --tag $MAC_TAG)" >&2; exit 1; }
MAC_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$MAC_APP/Contents/Info.plist")"
PHONE_BUNDLE_ID="$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER = //p' "$ROOT/ios/Config/Shared.xcconfig")"

echo "==> Dictation server $DICTATION_SERVER"
curl -fsS -m 5 "$DICTATION_SERVER/models" >/dev/null \
  || { echo "error: the dictation server at $DICTATION_SERVER is not answering; start it first" >&2; exit 1; }

echo "==> Mac build $MAC_BUNDLE_ID: pairing on, notify iPhones always, dictation through $DICTATION_SERVER"
defaults write "$MAC_BUNDLE_ID" mobile.iOSPairingHost.enabled -bool true
defaults write "$MAC_BUNDLE_ID" mobile.phoneNotifications -string always
defaults write "$MAC_BUNDLE_ID" mobile.dictation.serverURL -string "$DICTATION_SERVER"

# Restart it on loopback (the simulator reaches the Mac at 127.0.0.1). The
# loopback listener exists only in DEBUG builds with this variable set.
if pgrep -f "cmux DEV ${MAC_TAG}.app/Contents/MacOS/" >/dev/null; then
  osascript -e "tell application id \"$MAC_BUNDLE_ID\" to quit" >/dev/null
  for _ in $(seq 1 20); do pgrep -f "cmux DEV ${MAC_TAG}.app/Contents/MacOS/" >/dev/null || break; sleep 0.5; done
fi
open -n --env CMUX_UI_TEST_MOBILE_LOOPBACK=1 "$MAC_APP"
for _ in $(seq 1 60); do
  lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | grep -q '127.0.0.1:.*cmux\|cmux.*127.0.0.1:' && [[ -S "$SOCKET" ]] && break
  sleep 0.5
done

echo "==> Dictation clip"
say -o "$WORK/clip.aiff" "Echo hello from the phone"
afconvert -f m4af -d aac@16000 -c 1 "$WORK/clip.aiff" "$WORK/clip.m4a"

SIM_UDID="$(xcrun simctl list devices available -j \
  | jq -r --arg name "$SIMULATOR_NAME" '[.devices[][] | select(.name == $name)][0].udid // empty')"
[[ -n "$SIM_UDID" ]] || { echo "error: no available simulator named '$SIMULATOR_NAME'" >&2; exit 1; }
xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null
# A fresh install: no stored pairing, and iOS asks for notification permission.
# Also drop the simulator's device-wide defaults for the app (written by
# `simctl spawn … defaults write`): the app reads them as a fallback, and they
# survive an uninstall.
if xcrun simctl get_app_container "$SIM_UDID" "$PHONE_BUNDLE_ID" >/dev/null 2>&1; then
  xcrun simctl uninstall "$SIM_UDID" "$PHONE_BUNDLE_ID"
fi
xcrun simctl spawn "$SIM_UDID" defaults delete "$PHONE_BUNDLE_ID" >/dev/null 2>&1 || true

CMUX_GHOSTTYKIT_VARIANT=mobile "$ROOT/scripts/ensure-ghosttykit.sh" >/dev/null

XCODEBUILD=(
  xcodebuild
  -workspace "$ROOT/ios/cmux.xcworkspace"
  -scheme cmux-ios
  -destination "platform=iOS Simulator,id=$SIM_UDID"
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/cmux-ios-e2e"
  -only-testing:cmuxUITests/MobileMacEndToEndUITests
)
echo "==> Building the app and the UI test"
# $(inherited) is Xcode build-setting syntax, not shell. The UI test plan also
# builds the ShellUI test bundle, whose manifest doesn't link libc++.
# shellcheck disable=SC2016
"${XCODEBUILD[@]}" 'OTHER_LDFLAGS=$(inherited) -lc++' build-for-testing

# The code lives five minutes, so it is issued only once the build is done.
OFFER="$(CMUX_SOCKET_PATH="$SOCKET" "$CLI" rpc debug.mobile.pairing_offer | jq -r '.url // empty')"
[[ "$OFFER" == cmux-benp://pair* ]] || { echo "error: the Mac build issued no pairing code" >&2; exit 1; }
echo "==> Pairing code issued (${OFFER%%&c=*}…)"

echo "==> Running the end-to-end UI test on $SIMULATOR_NAME"
TEST_RUNNER_CMUX_E2E_PAIR_URL="$OFFER" \
TEST_RUNNER_CMUX_E2E_DICTATION_CLIP="$WORK/clip.m4a" \
  "${XCODEBUILD[@]}" -collect-test-diagnostics never test-without-building
