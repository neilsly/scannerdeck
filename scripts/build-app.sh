#!/bin/zsh
# Builds ScannerDeck.app (release) into ./build and signs it.
#
# Signing: uses SIGN_IDENTITY if set, else the first valid "Apple Development" identity in
# the keychain, else ad-hoc. A real identity matters: the keychain remembers "Always Allow"
# by the app's signing identity, so a stable certificate means no password prompt after
# each rebuild. Ad-hoc signatures change with every build, so macOS asks again.
set -euo pipefail
cd "$(dirname "$0")/.."

# UNIVERSAL=1 builds for Apple Silicon and Intel (used by scripts/release.sh).
ARCH_FLAGS=()
[[ "${UNIVERSAL:-0}" == 1 ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)
# Embed the web UI (WebUI/) so release builds always carry the current files.
scripts/embed-web.sh --strict
swift build -c release --product ScannerDeck $ARCH_FLAGS
BIN="$(swift build -c release $ARCH_FLAGS --show-bin-path)/ScannerDeck"

APP="build/ScannerDeck.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ScannerDeck"

# App icon, drawn by scripts/make-icon.swift.
ICONSET="$(mktemp -d)/ScannerDeck.iconset"
swift scripts/make-icon.swift "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/ScannerDeck.icns"
rm -rf "$(dirname "$ICONSET")"

# Build number: the commit count, so it goes up with every commit; the commit hash (with
# "+dirty" for uncommitted changes) is shown next to it in the app's sidebar.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
BUILD_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
[[ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]] && BUILD_COMMIT="$BUILD_COMMIT+dirty"
BUILD_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>ScannerDeck</string>
    <key>CFBundleDisplayName</key><string>ScannerDeck</string>
    <key>CFBundleIdentifier</key><string>local.scannerdeck</string>
    <key>CFBundleExecutable</key><string>ScannerDeck</string>
    <key>CFBundleIconFile</key><string>ScannerDeck</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.$BUILD_NUMBER</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>ScannerDeckCommit</key><string>$BUILD_COMMIT</string>
    <key>ScannerDeckBranch</key><string>$BUILD_BRANCH</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key><string>ScannerDeck listens to the scanner's audio from your USB audio input to play it, stream it to Web Access and record each call.</string>
    <key>NSLocalNetworkUsageDescription</key><string>ScannerDeck serves its web interface to devices on your network when you turn on Web Access.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>ScannerDeck transcribes recorded scanner calls on this Mac so you can read and search them. Audio never leaves the Mac.</string>
</dict>
</plist>
PLIST

# Try each Apple Development identity, newest listing order, and keep the first one Apple
# hasn't revoked. `find-identity -v` only checks locally; a revoked certificate makes macOS
# treat the app as malware and move it to the Trash, so ask Gatekeeper (online) after signing.
# "rejected" from spctl is expected (not notarized) and fine for a local build; only
# CSSMERR_TP_CERT_REVOKED (or any other CSSMERR) disqualifies an identity.
CANDIDATES=(${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -v REVOKED | grep '"Apple Development' | awk '{print $2}')})
SIGNED=""
# RELEASE=1 adds the hardened runtime and a secure timestamp, both required for notarization.
SIGN_FLAGS=()
if [[ "${RELEASE:-0}" == 1 ]]; then
    # The hardened runtime blocks audio input unless the app is entitled to it (live audio
    # from the scanner's USB line input). Local builds aren't hardened and don't need it.
    ENTITLEMENTS="$(mktemp -d)/ScannerDeck.entitlements"
    cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
ENT
    SIGN_FLAGS=(--options runtime --timestamp --entitlements "$ENTITLEMENTS")
fi
KEY_LOCKED=""
for ID in $CANDIDATES; do
    if ! SIGN_OUT="$(codesign --force --sign "$ID" --identifier local.scannerdeck $SIGN_FLAGS "$APP" 2>&1)"; then
        # errSecInternalComponent: the certificate is fine but codesign wasn't allowed to use
        # its private key (the "allow codesign to use key" dialog couldn't be shown here).
        [[ "$SIGN_OUT" == *errSecInternalComponent* ]] && KEY_LOCKED="$ID"
        continue
    fi
    # Capture first: spctl exits non-zero for "rejected", which pipefail would turn into a miss.
    ASSESS="$(spctl --assess -vv --type execute "$APP" 2>&1 || true)"
    if [[ "$ASSESS" == *CSSMERR* ]]; then
        echo "Skipping revoked/invalid signing identity $ID"
        continue
    fi
    SIGNED="$ID"
    break
done
if [[ -n "$SIGNED" ]]; then
    echo "Signed with $(codesign -dvv "$APP" 2>&1 | grep -m1 '^Authority=' | cut -d= -f2) ($SIGNED)"
else
    if [[ -n "$KEY_LOCKED" && "${ALLOW_ADHOC:-0}" != 1 ]]; then
        # A valid certificate exists but its key can't be used from this session (e.g. a
        # shell without access to the login keychain's UI). An ad-hoc build would replace
        # the signed app and bring back the Keychain prompt, so stop instead.
        echo "error: your signing certificate ($KEY_LOCKED) is valid, but codesign was refused access" >&2
        echo "  to its private key from this session. Run ./scripts/build-app.sh from Terminal (click" >&2
        echo "  \"Always Allow\" if macOS asks), or set ALLOW_ADHOC=1 to build an ad-hoc copy anyway" >&2
        echo "  (the Keychain will then ask for the RadioReference login again)." >&2
        exit 1
    fi
    codesign --force --sign - "$APP" >/dev/null
    echo "Ad-hoc signed (no usable Apple Development identity; the keychain will ask again after each rebuild)"
fi

# The bundle is recreated from scratch, so nudge Finder/LaunchServices to re-read the icon.
touch "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
# `open` only brings a running app to the front, so quit the old copy; otherwise the
# new build wouldn't actually run.
if pgrep -xq ScannerDeck; then
    echo "Quitting the running ScannerDeck so the new build starts…"
    osascript -e 'tell application id "local.scannerdeck" to quit' >/dev/null 2>&1 || true
    for _ in {1..50}; do pgrep -xq ScannerDeck || break; sleep 0.1; done
    pgrep -xq ScannerDeck && pkill -x ScannerDeck || true
fi
echo "Built $PWD/$APP — build $BUILD_NUMBER ($BUILD_COMMIT, $BUILD_BRANCH)"
