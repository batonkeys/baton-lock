#!/usr/bin/env bash
set -euo pipefail

# Build, archive, sign, and upload Baton Lock for iOS to TestFlight (App Store Connect).
# Expects EXPO_ASC_API_KEY_PATH, EXPO_ASC_KEY_ID, and EXPO_ASC_ISSUER_ID in the environment.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT/build/ios-release"
ARCHIVE_PATH="$BUILD_DIR/BatonLock.xcarchive"
EXPORT_PATH="$BUILD_DIR/export"

: "${EXPO_ASC_API_KEY_PATH:?Missing EXPO_ASC_API_KEY_PATH}"
: "${EXPO_ASC_KEY_ID:?Missing EXPO_ASC_KEY_ID}"
: "${EXPO_ASC_ISSUER_ID:?Missing EXPO_ASC_ISSUER_ID}"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "==> Running Swift unit tests for BatonCardCore & BatonZipCore..."
(cd "$ROOT" && swift test)

echo "==> Archiving Baton Lock for iOS (Release)..."
xcodebuild \
  -project "$ROOT/iOS/BatonLock.xcodeproj" \
  -scheme BatonLock \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Apple Distribution: Lakpa, LLC (XAN9LAGAZM)" \
  PROVISIONING_PROFILE_SPECIFIER="Baton Lock App Store" \
  DEVELOPMENT_TEAM=XAN9LAGAZM \
  archive

echo "==> Exporting & uploading to App Store Connect (TestFlight)..."
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$ROOT/iOS/ExportOptions-AppStore.plist" \
  -exportPath "$EXPORT_PATH" \
  -authenticationKeyPath "$EXPO_ASC_API_KEY_PATH" \
  -authenticationKeyID "$EXPO_ASC_KEY_ID" \
  -authenticationKeyIssuerID "$EXPO_ASC_ISSUER_ID"

echo "==> Upload complete!"
