#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$ROOT_DIR"

MODE="sign-only"
INSTALL_APP=0
NOTARY_PROFILE="${NOTARY_PROFILE:-localvox-notary}"
DEVELOPER_ID_APP="${DEVELOPER_ID_APP:-}"

if [[ -z "$DEVELOPER_ID_APP" ]]; then
    DEVELOPER_ID_APP="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)"
fi

if [[ -z "$DEVELOPER_ID_APP" ]]; then
    echo "No Developer ID Application signing identity found. Set DEVELOPER_ID_APP explicitly." >&2
    exit 1
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign-only)
            MODE="sign-only"
            shift
            ;;
        --notarize)
            MODE="notarize"
            shift
            ;;
        --install)
            INSTALL_APP=1
            shift
            ;;
        --notary-profile)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --notary-profile" >&2
                exit 2
            fi
            NOTARY_PROFILE="$2"
            shift 2
            ;;
        --identity)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --identity" >&2
                exit 2
            fi
            DEVELOPER_ID_APP="$2"
            shift 2
            ;;
        -h|--help)
            cat <<'EOF'
Usage: scripts/release-notarize.sh [--sign-only | --notarize] [--install] [--notary-profile <name>] [--identity <name>]
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
    esac
done

PLIST_PATH="VoiceInput/VoiceInput/Info.plist"
ENTITLEMENTS_PATH="VoiceInput/VoiceInput/VoiceInput.entitlements"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST_PATH")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST_PATH")"

DERIVED="build/LocalVox-Release-v${VERSION}/DerivedData"
DMG_ROOT="build/LocalVox-Release-v${VERSION}/dmg-root"
ZIP_OUT="dist/LocalVox-macOS-arm64-v${VERSION}.zip"
DMG_OUT="dist/LocalVox-macOS-arm64-v${VERSION}.dmg"
APP_PATH="${DERIVED}/Build/Products/Release/VoiceInput.app"

mkdir -p "$DERIVED" dist

echo "==> Building VoiceInput v${VERSION} (${BUILD_NUMBER}) Release (arm64)..."
xcodebuild -project VoiceInput/VoiceInput.xcodeproj \
    -scheme VoiceInput \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    ENABLE_HARDENED_RUNTIME=YES \
    build

if [[ ! -d "$APP_PATH" ]]; then
    echo "Expected app bundle not found at: $APP_PATH" >&2
    exit 1
fi

echo "==> Signing app with Developer ID + Hardened Runtime + Timestamp..."
codesign --force --deep \
    --options runtime \
    --timestamp \
    --entitlements "$ENTITLEMENTS_PATH" \
    --sign "$DEVELOPER_ID_APP" \
    "$APP_PATH"

echo "==> Verifying app code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign -dv --verbose=4 "$APP_PATH" 2>&1 | grep -E "^(Authority|TeamIdentifier|Timestamp|Signature|CodeDirectory|Info\.plist|Sealed Resources)=" || true
echo "==> Embedded entitlements:"
codesign -d --entitlements - --xml "$APP_PATH"

package_zip() {
    rm -f "$ZIP_OUT"
    ditto -c -k --keepParent "$APP_PATH" "$ZIP_OUT"
}

package_and_sign_dmg() {
    rm -rf "$DMG_ROOT"
    mkdir -p "$DMG_ROOT"
    ditto "$APP_PATH" "${DMG_ROOT}/VoiceInput.app"
    ln -s /Applications "${DMG_ROOT}/Applications"
    rm -f "$DMG_OUT"
    hdiutil create -volname "VoiceInput ${VERSION}" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG_OUT"
    rm -rf "$DMG_ROOT"
    codesign --force --timestamp --sign "$DEVELOPER_ID_APP" "$DMG_OUT"
}

if [[ "$MODE" == "notarize" ]]; then
    echo "==> Packaging initial ZIP for Apple Notarization..."
    package_zip

    echo "==> Submitting app ZIP to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
    xcrun notarytool submit "$ZIP_OUT" --keychain-profile "$NOTARY_PROFILE" --wait

    echo "==> Stapling notarization ticket to .app..."
    xcrun stapler staple "$APP_PATH"
    xcrun stapler validate "$APP_PATH"

    echo "==> Re-creating ZIP from stapled .app and building signed DMG..."
    package_zip
    package_and_sign_dmg

    echo "==> Submitting DMG to Apple Notary Service..."
    xcrun notarytool submit "$DMG_OUT" --keychain-profile "$NOTARY_PROFILE" --wait

    echo "==> Stapling and validating DMG..."
    xcrun stapler staple "$DMG_OUT"
    xcrun stapler validate "$DMG_OUT"

    echo "==> Verifying Gatekeeper acceptance (spctl)..."
    spctl -a -vv -t exec "$APP_PATH"
    spctl -a -vv -t open --context context:primary-signature "$DMG_OUT"
else
    echo "==> Packaging ZIP and signed DMG (--sign-only)..."
    package_zip
    package_and_sign_dmg
    codesign --verify --verbose=2 "$DMG_OUT"
fi

if [[ "$INSTALL_APP" -eq 1 ]]; then
    echo "==> Installing to /Applications/VoiceInput.app..."
    pkill -x VoiceInput || true
    sleep 1
    rm -rf /Applications/VoiceInput.app
    ditto "$APP_PATH" /Applications/VoiceInput.app
    codesign --verify --deep --strict --verbose=2 /Applications/VoiceInput.app
    open -a /Applications/VoiceInput.app
    sleep 2
fi

ls -lh "$ZIP_OUT" "$DMG_OUT"
echo "==> Done (mode=${MODE}, install=${INSTALL_APP})."
