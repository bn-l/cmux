#!/usr/bin/env bash
# Build the cmux iPhone app (Debug), install it and launch it, on the paired
# iPhone or on a simulator. This is the personal, server-free build
# (PLAN_ios_app_without_servers.md): one bundle id on a free Apple ID team, so
# every install replaces the previous one and keeps its data and pairings.
#
# A free team's install expires after 7 days. Re-run this script to renew it.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ios/scripts/reload.sh [--device <id|udid|name>] [--simulator [<name>]]
                             [--pair <cmux-benp://pair URL> | --pair-mac-tag <tag>]
                             [--tag <label>] [--no-launch]

Builds with Xcode's signed-in Apple ID (automatic signing, team from
ios/Config/Shared.xcconfig), installs and launches.

  (default)          the first paired iPhone that devicectl lists
  --device X         a specific paired iPhone (devicectl identifier, UDID or name)
  --simulator [N]    a simulator instead (default "iPhone 17", or $IOS_SIMULATOR_NAME)
  --pair URL         open this pairing URL at launch, as if its QR code was scanned
  --pair-mac-tag T   fetch a fresh pairing URL from the tagged Mac build T
                     (./scripts/reload.sh --tag T) through its DEBUG socket
  --tag L            shown with the version in Settings > About
  --no-launch        install only

Environment: IOS_DEVICE_ID, IOS_SIMULATOR_NAME, CMUX_IOS_DERIVED_DATA.
EOF
}

require_value() {
  if [[ -z "${2:-}" || "${2:-}" == --* ]]; then
    echo "error: $1 needs a value" >&2
    usage >&2
    exit 2
  fi
}

TARGET="device"
DEVICE="${IOS_DEVICE_ID:-}"
SIMULATOR_NAME="${IOS_SIMULATOR_NAME:-iPhone 17}"
PAIR_URL=""
PAIR_MAC_TAG=""
DEV_TAG=""
LAUNCH=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device) require_value "$1" "${2:-}"; DEVICE="$2"; TARGET="device"; shift 2 ;;
    --simulator)
      TARGET="simulator"
      if [[ -n "${2:-}" && "${2:-}" != --* ]]; then SIMULATOR_NAME="$2"; shift; fi
      shift ;;
    --pair) require_value "$1" "${2:-}"; PAIR_URL="$2"; shift 2 ;;
    --pair-mac-tag) require_value "$1" "${2:-}"; PAIR_MAC_TAG="$2"; shift 2 ;;
    --tag) require_value "$1" "${2:-}"; DEV_TAG="$2"; shift 2 ;;
    --no-launch) LAUNCH=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -n "$PAIR_URL" && -n "$PAIR_MAC_TAG" ]]; then
  echo "error: use --pair or --pair-mac-tag, not both" >&2
  exit 2
fi
if [[ $LAUNCH -eq 0 && ( -n "$PAIR_URL" || -n "$PAIR_MAC_TAG" ) ]]; then
  echo "error: pairing happens at launch; drop --no-launch" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IOS_DIR="$ROOT/ios"
DERIVED="${CMUX_IOS_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/cmux-ios-reload}"
BUNDLE_ID="$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER = //p' "$IOS_DIR/Config/Shared.xcconfig")"
if [[ -z "$BUNDLE_ID" ]]; then
  echo "error: no PRODUCT_BUNDLE_IDENTIFIER in ios/Config/Shared.xcconfig" >&2
  exit 1
fi
mkdir -p "$DERIVED"

# The phone needs GhosttyKit's iOS slices. The Mac's ./scripts/reload.sh points
# GhosttyKit.xcframework at the macOS-only build; the mobile build has every slice.
CMUX_GHOSTTYKIT_VARIANT=mobile "$ROOT/scripts/ensure-ghosttykit.sh"

GIT_SHA="$(git -C "$ROOT" rev-parse --short HEAD)"
if [[ -n "$(git -C "$ROOT" status --porcelain --untracked-files=normal -- ios Packages)" ]]; then
  GIT_SHA="${GIT_SHA}+"
fi

# The code lives five minutes, so it is fetched only once the build is done.
fetch_mac_offer() {
  [[ -n "$PAIR_MAC_TAG" ]] || return 0
  local socket cli offer_json
  socket="/tmp/cmux-debug-${PAIR_MAC_TAG}.sock"
  cli="$HOME/Library/Developer/Xcode/DerivedData/cmux-${PAIR_MAC_TAG}/Build/Products/Debug/cmux DEV ${PAIR_MAC_TAG}.app/Contents/Resources/bin/cmux"
  [[ -x "$cli" ]] || cli=""
  if [[ -z "$cli" || ! -S "$socket" ]]; then
    echo "error: tagged Mac build '$PAIR_MAC_TAG' is not running (socket $socket, CLI ${cli:-missing})" >&2
    exit 1
  fi
  offer_json="$(CMUX_SOCKET_PATH="$socket" "$cli" rpc debug.mobile.pairing_offer)"
  PAIR_URL="$(jq -r '.url // empty' <<<"$offer_json")"
  if [[ -z "$PAIR_URL" ]]; then
    echo "error: the Mac issued no pairing code: $(jq -r '.unavailable_reason // .' <<<"$offer_json")" >&2
    exit 1
  fi
  echo "==> Pairing code issued by '$PAIR_MAC_TAG' (valid 5 minutes)"
}

build() {
  local destination="$1"
  xcodebuild \
    -workspace "$IOS_DIR/cmux.xcworkspace" \
    -scheme cmux-ios \
    -configuration Debug \
    -destination "$destination" \
    -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates \
    CMUX_GIT_SHA="$GIT_SHA" \
    CMUX_DEV_TAG="$DEV_TAG" \
    build
}

if [[ "$TARGET" == "device" ]]; then
  devices_json="$DERIVED/devicectl-devices.json"
  xcrun devicectl list devices --json-output "$devices_json" >/dev/null
  # identifier (devicectl), UDID (xcodebuild), name
  read -r DEVICE_ID DEVICE_UDID DEVICE_NAME < <(
    jq -r --arg want "$DEVICE" '
      .result.devices[]
      | select(.hardwareProperties.reality == "physical"
               and .hardwareProperties.platform == "iOS"
               and .connectionProperties.pairingState == "paired")
      | select($want == "" or .identifier == $want
               or .hardwareProperties.udid == $want or .deviceProperties.name == $want)
      | [.identifier, .hardwareProperties.udid, .deviceProperties.name] | @tsv' "$devices_json" | head -1
  ) || true
  if [[ -z "${DEVICE_ID:-}" ]]; then
    echo "error: no paired iPhone matching '${DEVICE:-any}' (see xcrun devicectl list devices)" >&2
    exit 1
  fi
  echo "==> Building for $DEVICE_NAME ($DEVICE_UDID)"
  build "id=$DEVICE_UDID"
  APP="$DERIVED/Build/Products/Debug-iphoneos/cmux.app"
  fetch_mac_offer
  echo "==> Installing $APP"
  xcrun devicectl device install app --device "$DEVICE_ID" "$APP"
  if [[ $LAUNCH -eq 1 ]]; then
    echo "==> Launching $BUNDLE_ID"
    launch=(xcrun devicectl device process launch --terminate-existing --device "$DEVICE_ID")
    [[ -n "$PAIR_URL" ]] && launch+=(--payload-url "$PAIR_URL")
    "${launch[@]}" "$BUNDLE_ID"
  fi
else
  SIM_UDID="$(xcrun simctl list devices available -j \
    | jq -r --arg name "$SIMULATOR_NAME" '[.devices[][] | select(.name == $name)][0].udid // empty')"
  if [[ -z "$SIM_UDID" ]]; then
    echo "error: no available simulator named '$SIMULATOR_NAME'" >&2
    exit 1
  fi
  xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null
  echo "==> Building for $SIMULATOR_NAME ($SIM_UDID)"
  build "platform=iOS Simulator,id=$SIM_UDID"
  APP="$DERIVED/Build/Products/Debug-iphonesimulator/cmux.app"
  fetch_mac_offer
  echo "==> Installing $APP"
  xcrun simctl install "$SIM_UDID" "$APP"
  if [[ $LAUNCH -eq 1 ]]; then
    echo "==> Launching $BUNDLE_ID"
    # `simctl openurl` stops at an "Open in cmux?" prompt for a custom scheme,
    # so the simulator gets the URL through the Debug build's auto-pair
    # variable (UITestConfig.dogfoodAttachURL) instead.
    SIMCTL_CHILD_CMUX_DOGFOOD_ATTACH_URL="$PAIR_URL" \
      xcrun simctl launch --terminate-running-process "$SIM_UDID" "$BUNDLE_ID" >/dev/null
  fi
fi
echo "==> Done ($GIT_SHA${DEV_TAG:+, tag $DEV_TAG})"
