#!/bin/zsh
# Builds a universal, Developer ID signed, notarized ScannerDeck.app and attaches the zip
# to the GitHub release for the current version.
#
# One-time setup (see README → Releasing):
#   1. A "Developer ID Application" certificate in the login keychain.
#   2. Notary credentials saved under the profile name below:
#        xcrun notarytool store-credentials scannerdeck --apple-id <id> --team-id <team>
#      (it prompts for an app-specific password from account.apple.com).
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-scannerdeck}"

IDENTITY="$(security find-identity -v -p codesigning | grep -v REVOKED \
    | grep -m1 '"Developer ID Application' | awk '{print $2}' || true)"
[[ -n "$IDENTITY" ]] || { echo "No Developer ID Application certificate in the keychain."; exit 1; }
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || { echo "Notary profile '$PROFILE' not found; run xcrun notarytool store-credentials $PROFILE …"; exit 1; }

UNIVERSAL=1 RELEASE=1 SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh
APP="build/ScannerDeck.app"
SIG="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIG" == *"Authority=Developer ID Application"* ]] \
    || { echo "The app wasn't signed with Developer ID; stopping."; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ZIP="build/ScannerDeck-$VERSION.zip"

echo "Notarizing (usually a few minutes)…"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess -vv --type execute "$APP"
lipo -archs "$APP/Contents/MacOS/ScannerDeck"

TAG="v$VERSION"
if [[ "${PUBLISH:-1}" == 1 ]]; then
    if gh release view "$TAG" >/dev/null 2>&1; then
        gh release upload "$TAG" "$ZIP" --clobber
    else
        gh release create "$TAG" "$ZIP" --title "ScannerDeck $VERSION" --verify-tag \
            --notes "Universal (Apple Silicon + Intel), signed and notarized. macOS 14 or later. Unzip and drag ScannerDeck to Applications. RadioReference features need your own Premium account and API key (see README)."
    fi
    echo "Published $ZIP to release $TAG"
fi
