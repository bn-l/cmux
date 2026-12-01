# Build and release commands for cmux (personal fork)

# Run the unit test suite (brackets the run with the leaked-agent reaper)
test-unit *ARGS:
    ./scripts/test-unit.sh {{ARGS}}

# Show real agent processes leaked by a test run (dry run)
agents-leaked:
    ./scripts/reap-leaked-agents.sh --list

# Kill real agent processes leaked by a test run
agents-reap:
    ./scripts/reap-leaked-agents.sh --reap

# Print version from Xcode project
version:
    @grep -m1 'MARKETING_VERSION' cmux.xcodeproj/project.pbxproj | sed 's/.*= \(.*\);/\1/' | tr -d ' '

# Download pre-built GhosttyKit and init submodules
setup:
    git submodule update --init --recursive
    ./scripts/download-prebuilt-ghosttykit.sh

# Build release app
app-release: setup
    #!/usr/bin/env bash
    set -euo pipefail
    rm -rf build/
    xcodebuild -scheme cmux -configuration Release \
        -derivedDataPath build \
        -clonedSourcePackagesDirPath .spm-cache \
        CODE_SIGNING_ALLOWED=NO build
    APP_PLIST="build/Build/Products/Release/cmux.app/Contents/Info.plist"
    # Strip Sparkle auto-update (points to upstream)
    /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP_PLIST" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$APP_PLIST" 2>/dev/null || true
    # Ad-hoc sign so embedded binaries and frameworks pass validation
    codesign --force --deep -s - "build/Build/Products/Release/cmux.app"

# Build cmuxd-remote for darwin/linux arm64/amd64 and inject the manifest
daemon: app-release
    #!/usr/bin/env bash
    set -euo pipefail
    VERSION=$(just version)
    TAG="v${VERSION}"
    OUTPUT_DIR="build/daemon-assets"
    # Same script upstream's release uses: builds all four targets, writes
    # cmuxd-remote-checksums.txt and cmuxd-remote-manifest.json.
    ./scripts/build_remote_daemon_release_assets.sh \
        --version "$VERSION" \
        --release-tag "$TAG" \
        --repo bn-l/cmux \
        --output-dir "$OUTPUT_DIR"
    for asset in darwin-arm64 darwin-amd64 linux-arm64 linux-amd64; do
        test -x "$OUTPUT_DIR/cmuxd-remote-$asset"
    done
    MANIFEST=$(jq -c . "$OUTPUT_DIR/cmuxd-remote-manifest.json")
    test "$(jq '.entries | length' <<<"$MANIFEST")" -eq 4
    APP_PLIST="build/Build/Products/Release/cmux.app/Contents/Info.plist"
    plutil -remove CMUXRemoteDaemonManifestJSON "$APP_PLIST" 2>/dev/null || true
    plutil -insert CMUXRemoteDaemonManifestJSON -string "$MANIFEST" "$APP_PLIST"
    # Re-sign after plist modification
    codesign --force --deep -s - "build/Build/Products/Release/cmux.app"

# Create DMG from release build
dmg: daemon
    #!/usr/bin/env bash
    set -euo pipefail
    rm -f cmux-macos.dmg
    hdiutil create cmux-macos.dmg -volname "cmux" \
        -srcfolder build/Build/Products/Release/cmux.app -ov -format UDZO
    echo "cmux-macos.dmg"

# Create GitHub release with DMG and daemon binaries
release: dmg
    #!/usr/bin/env bash
    set -euo pipefail
    VERSION=$(just version)
    TAG="v${VERSION}"
    SHA=$(shasum -a 256 cmux-macos.dmg | cut -d' ' -f1)
    gh release create "$TAG" \
        cmux-macos.dmg \
        build/daemon-assets/cmuxd-remote-darwin-arm64 \
        build/daemon-assets/cmuxd-remote-darwin-amd64 \
        build/daemon-assets/cmuxd-remote-linux-arm64 \
        build/daemon-assets/cmuxd-remote-linux-amd64 \
        build/daemon-assets/cmuxd-remote-checksums.txt \
        build/daemon-assets/cmuxd-remote-manifest.json \
        --repo bn-l/cmux \
        --title "cmux v${VERSION}" \
        --notes "See assets to download and install."
    echo ""
    echo "SHA256: ${SHA}"
    echo "Update homebrew-tap/Casks/cmux.rb with version \"${VERSION}\" and sha256 \"${SHA}\""

# Clean build artifacts
clean:
    rm -rf build/ cmux-macos.dmg
