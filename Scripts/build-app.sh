#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$MACOS_DIR/build"
APP_BUNDLE="$BUILD_DIR/Baton Lock.app"
CONTENTS="$APP_BUNDLE/Contents"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
UNIVERSAL="${UNIVERSAL:-0}"
KEYCHAIN="${KEYCHAIN:-}"
KEYCHAIN_PASSWORD_FILE="${KEYCHAIN_PASSWORD_FILE:-}"

echo "==> Running unit tests..."
(cd "$MACOS_DIR" && swift test)

if [[ "$UNIVERSAL" == "1" ]]; then
  echo "==> Building universal (arm64 + x86_64) release binary..."
  (cd "$MACOS_DIR" && swift build -c release --arch arm64 --arch x86_64)
  BIN_DIR="$(cd "$MACOS_DIR" && swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  echo "==> Building release binary..."
  (cd "$MACOS_DIR" && swift build -c release)
  BIN_DIR="$(cd "$MACOS_DIR" && swift build -c release --show-bin-path)"
fi

BIN_PATH="$BIN_DIR/BatonLock"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: expected release binary at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling Baton Lock.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN_PATH" "$CONTENTS/MacOS/BatonLock"
cp "$MACOS_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
if [[ -f "$MACOS_DIR/Resources/AppIcon.icns" ]]; then
  cp "$MACOS_DIR/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$CONTENTS/PkgInfo"

echo "==> Code signing (identity: $SIGN_IDENTITY) with zero-network sandbox..."
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - \
    --entitlements "$MACOS_DIR/Resources/BatonLock.entitlements" \
    "$APP_BUNDLE"
else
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
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
    "${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"}" \
    --entitlements "$MACOS_DIR/Resources/BatonLock.entitlements" \
    "$APP_BUNDLE"
fi

echo "==> Verifying signature and zero network entitlements..."
codesign --verify --deep --strict "$APP_BUNDLE"
ENTITLEMENTS_OUT="$(codesign -d --entitlements - --xml "$APP_BUNDLE" 2>/dev/null || true)"
if echo "$ENTITLEMENTS_OUT" | grep -qi "network"; then
  echo "SECURITY ERROR: unexpected network entitlement found!" >&2
  exit 1
fi
if ! echo "$ENTITLEMENTS_OUT" | grep -q "com.apple.security.app-sandbox"; then
  echo "SECURITY ERROR: App Sandbox entitlement missing!" >&2
  exit 1
fi

echo "==> Done: $APP_BUNDLE"
lipo -info "$CONTENTS/MacOS/BatonLock"
echo "    App Sandbox: ENABLED"
echo "    Network access: NONE (kernel-enforced)"
