#!/usr/bin/env bash
# Builds "Hands Off.app" into ./build and signs it.
#
#   ./scripts/build-app.sh                       # release build, ad-hoc signed
#   CONFIGURATION=debug ./scripts/build-app.sh    # debug build
#   CODESIGN_IDENTITY="WalkPadControl Dev" ./scripts/build-app.sh   # stable identity (Accessibility persists)
#   HARDENED_RUNTIME=1 ./scripts/build-app.sh     # sign with hardened runtime + camera entitlement
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIGURATION="${CONFIGURATION:-release}"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  IDENTITY="$CODESIGN_IDENTITY"
elif security find-identity -p codesigning 2>/dev/null | grep -q '"Hands Off Dev"'; then
  IDENTITY="Hands Off Dev"
else
  IDENTITY="-"
fi
APP_NAME="Hands Off"
EXECUTABLE_NAME="HandsOff"
PRODUCT="WalkPadControlApp"
BUNDLE_ID="com.handsoff.app"
APP="$ROOT/build/$APP_NAME.app"

echo "==> swift build -c $CONFIGURATION --product $PRODUCT"
swift build -c "$CONFIGURATION" --product "$PRODUCT"
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Copy any SwiftPM resource bundles (none today, but keeps future resources working).
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
  cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

plutil -lint "$APP/Contents/Info.plist" >/dev/null

SIGN_ARGS=(--force --sign "$IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none)
if [[ "${HARDENED_RUNTIME:-0}" == "1" ]]; then
  SIGN_ARGS+=(--options runtime --entitlements "$ROOT/Resources/WalkPadControl.entitlements")
fi

if [[ "$IDENTITY" == "-" ]]; then
  echo "==> Signing ad-hoc (set CODESIGN_IDENTITY for a stable identity so Accessibility permission survives rebuilds)"
else
  echo "==> Signing with identity: $IDENTITY"
fi
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "==> Built $APP"
echo "    Launch with: open \"$APP\""
