#!/usr/bin/env bash
# Operate the paired iPhone from the Mac and see its screen: runs actions
# through the PhoneRemoteUITests UI test on the device and copies the
# screenshots and element trees it attaches into an output folder.
#
#   ios/scripts/phone.sh 'shot:now'
#   ios/scripts/phone.sh 'app:com.apple.Preferences;; tapContains:Privacy;; shot:privacy'
#
# Actions are listed in ios/cmuxUITests/PhoneRemoteUITests.swift. The phone
# must be unlocked. The first run builds the test runner (a few minutes);
# later runs reuse it unless you pass --rebuild.
set -euo pipefail

REBUILD=0
if [[ "${1:-}" == "--rebuild" ]]; then REBUILD=1; shift; fi
ACTIONS="${1:?usage: ios/scripts/phone.sh [--rebuild] '<actions>'}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DERIVED="${CMUX_IOS_PHONE_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/cmux-ios-phone-remote}"
OUT="${CMUX_PHONE_OUT:-${TMPDIR:-/tmp}/cmux-phone}"
mkdir -p "$DERIVED" "$OUT"

devices_json="$DERIVED/devicectl-devices.json"
xcrun devicectl list devices --json-output "$devices_json" >/dev/null
read -r DEVICE_ID DEVICE_UDID < <(
  jq -r '.result.devices[]
    | select(.hardwareProperties.reality == "physical" and .hardwareProperties.platform == "iOS"
             and .connectionProperties.pairingState == "paired")
    | [.identifier, .hardwareProperties.udid] | @tsv' "$devices_json" | head -1
) || true
[[ -n "${DEVICE_UDID:-}" ]] || { echo "error: no paired iPhone" >&2; exit 1; }

XCODEBUILD=(
  xcodebuild
  -workspace "$ROOT/ios/cmux.xcworkspace"
  -scheme cmux-ios
  -destination "id=$DEVICE_UDID"
  -derivedDataPath "$DERIVED"
  -allowProvisioningUpdates
  -only-testing:cmuxUITests/PhoneRemoteUITests/testRunPhoneActions
)
if [[ $REBUILD -eq 1 ]] || ! ls "$DERIVED"/Build/Products/*.xctestrun >/dev/null 2>&1; then
  echo "==> Building the phone test runner"
  CMUX_GHOSTTYKIT_VARIANT=mobile "$ROOT/scripts/ensure-ghosttykit.sh" >/dev/null
  # $(inherited) is Xcode build-setting syntax, not shell.
  # shellcheck disable=SC2016
  "${XCODEBUILD[@]}" 'OTHER_LDFLAGS=$(inherited) -lc++' build-for-testing > "$OUT/build.log" 2>&1 \
    || { tail -30 "$OUT/build.log" >&2; exit 1; }
fi

if xcrun devicectl device info lockState --device "$DEVICE_ID" 2>/dev/null | grep -q 'passcodeRequired: true'; then
  echo "error: the iPhone is locked; unlock it and run again" >&2
  exit 1
fi

RESULT="$OUT/run-$(date +%Y%m%d-%H%M%S).xcresult"
status=0
# On a failed run xcodebuild otherwise collects a sysdiagnose, which runs sudo
# and pops a Touch ID / password prompt on the Mac.
TEST_RUNNER_CMUX_PHONE_ACTIONS="$ACTIONS" "${XCODEBUILD[@]}" -resultBundlePath "$RESULT" \
  -collect-test-diagnostics never test-without-building \
  > "$OUT/run.log" 2>&1 || status=$?
grep -E "error: |Test Case .*(passed|failed)" "$OUT/run.log" | sed 's/^.*error: /error: /' | tail -5 || true

ATTACH="$RESULT.attachments"
mkdir -p "$ATTACH"
xcrun xcresulttool export attachments --path "$RESULT" --output-path "$ATTACH" >/dev/null 2>&1 || true
# Name the exported files after their attachment names.
if [[ -f "$ATTACH/manifest.json" ]]; then
  jq -r '.[] | .attachments[]? | [.exportedFileName, .suggestedHumanReadableName] | @tsv' "$ATTACH/manifest.json" |
    while IFS=$'\t' read -r file name; do
      clean="${name%%_0_*}"
      ext="${file##*.}"
      [[ "$file" == *.* ]] || ext="png"
      cp "$ATTACH/$file" "$OUT/${clean// /-}.$ext"
      echo "$OUT/${clean// /-}.$ext"
    done
fi
exit $status
