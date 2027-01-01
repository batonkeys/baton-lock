#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Baton Lock.app"

VERSION="${VERSION:-1.0.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:?Set SIGN_IDENTITY to your Developer ID Application certificate}"
NOTARY_PROFILE="${NOTARY_PROFILE:?Set NOTARY_PROFILE to your xcrun notarytool keychain profile}"
KEYCHAIN="${KEYCHAIN:-}"
KEYCHAIN_PASSWORD_FILE="${KEYCHAIN_PASSWORD_FILE:-}"
DMG_NAME="Baton-Lock-${VERSION}.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"
STAGE_DIR="$BUILD_DIR/dmg-stage"

KEYCHAIN_ARGS=()
if [[ -n "$KEYCHAIN" ]]; then
  if [[ -n "$KEYCHAIN_PASSWORD_FILE" ]]; then
    if [[ ! -f "$KEYCHAIN_PASSWORD_FILE" ]]; then
      echo "Error: KEYCHAIN_PASSWORD_FILE not found: $KEYCHAIN_PASSWORD_FILE" >&2
      exit 1
    fi
    KC_PW="$(tr -d '\r\n' < "$KEYCHAIN_PASSWORD_FILE")"
    security unlock-keychain -p "$KC_PW" "$KEYCHAIN"
    unset KC_PW
  fi
  KEYCHAIN_ARGS=(--keychain "$KEYCHAIN")
fi

echo "==> Building universal Developer ID-signed Baton Lock.app ($VERSION)..."
UNIVERSAL=1 SIGN_IDENTITY="$SIGN_IDENTITY" KEYCHAIN="$KEYCHAIN" KEYCHAIN_PASSWORD_FILE="$KEYCHAIN_PASSWORD_FILE" "$SCRIPT_DIR/build-app.sh"

echo "==> Creating DMG staging folder..."
rm -rf "$STAGE_DIR" "$DMG_PATH" "${DMG_PATH}.sha256"
mkdir -p "$STAGE_DIR"
cp -R "$APP_BUNDLE" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> Building compressed DMG..."
hdiutil create \
  -volname "Baton Lock" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"
rm -rf "$STAGE_DIR"

echo "==> Signing DMG..."
codesign --force --timestamp --sign "$SIGN_IDENTITY" \
  "${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"}" \
  "$DMG_PATH"
codesign --verify --verbose=2 "$DMG_PATH"

echo "==> Submitting DMG to Apple notarization service (profile: $NOTARY_PROFILE)..."
xcrun notarytool submit "$DMG_PATH" \
  --keychain-profile "$NOTARY_PROFILE" \
  "${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"}" \
  --wait

echo "==> Stapling notarization ticket to DMG..."
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"

echo "==> Verifying Gatekeeper acceptance..."
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"

(cd "$BUILD_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
cp "$DMG_PATH" "$BUILD_DIR/Baton-Lock.dmg"

echo ""
echo "==> Release artifacts ready:"
echo "    $DMG_PATH"
echo "    $BUILD_DIR/Baton-Lock.dmg"
cat "${DMG_PATH}.sha256"
