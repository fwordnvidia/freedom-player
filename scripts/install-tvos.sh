#!/usr/bin/env bash
# Build a signed Release app with temporary command-line overrides and install it on Apple TV.
# Usage:
#   cp .env.local.example .env.local   # fill in your team / bundle / device values
#   ./scripts/install-tvos.sh
#
# No signing values are written into tracked project files.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -f "$ROOT_DIR/.env.local" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT_DIR/.env.local"
  set +a
fi

TEAM_ID="${FP_TEAM_ID:-${DEVELOPMENT_TEAM:-}}"
BUNDLE_ID="${FP_BUNDLE_ID:-}"
DEVICE_UDID="${FP_DEVICE_UDID:-}"
DERIVED_DATA="${FP_DERIVED_DATA:-/tmp/FreedomPlayer-release}"

fail() {
  echo "error: $*" >&2
  exit 1
}

[[ -n "$TEAM_ID" ]] || fail "FP_TEAM_ID is empty. Copy .env.local.example to .env.local and fill it in."
[[ "$TEAM_ID" != YOUR_* ]] || fail "FP_TEAM_ID still contains the placeholder."
[[ -n "$BUNDLE_ID" ]] || fail "FP_BUNDLE_ID is empty."
[[ "$BUNDLE_ID" == *.* ]] || fail "FP_BUNDLE_ID must be a reverse-DNS bundle identifier."
[[ -n "$DEVICE_UDID" ]] || fail "FP_DEVICE_UDID is empty."
[[ "$DEVICE_UDID" != YOUR_* ]] || fail "FP_DEVICE_UDID still contains the placeholder."

cd "$ROOT_DIR"

TRAITS=(
  TrueHDObjectAudio
  DTSXObjectAudio
  DualLayerDolbyVision
  DolbyVisionFelCurves
)

# Preflight: the local AetherBridge package must keep all four optional components enabled.
for trait in "${TRAITS[@]}"; do
  grep -Fq "\"$trait\"" Packages/AetherBridge/Package.swift \
    || fail "AetherBridge/Package.swift is missing the $trait trait."
done

mkdir -p "$DERIVED_DATA"
BUILD_LOG="$DERIVED_DATA/xcodebuild.log"

echo "==> Resolving Swift packages"
xcodebuild \
  -resolvePackageDependencies \
  -project TVPlayer.xcodeproj \
  -scheme TVPlayer \
  -derivedDataPath "$DERIVED_DATA" >/dev/null

"$SCRIPT_DIR/patch-aetherengine.sh" "$DERIVED_DATA"

echo "==> Building Release-appletvos (team=$TEAM_ID, bundle=$BUNDLE_ID)"
set -o pipefail
xcodebuild \
  -project TVPlayer.xcodeproj \
  -scheme TVPlayer \
  -configuration Release \
  -destination "id=$DEVICE_UDID" \
  -derivedDataPath "$DERIVED_DATA" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  clean build 2>&1 | tee "$BUILD_LOG"

for trait in "${TRAITS[@]}"; do
  grep -Fq -- "-D$trait" "$BUILD_LOG" \
    || fail "Build log does not contain -D$trait; the AetherEngine package traits were not preserved."
  echo "    trait OK: $trait"
done

APP_PATH="$DERIVED_DATA/Build/Products/Release-appletvos/TVPlayer.app"
[[ -d "$APP_PATH" ]] || fail "Product not found: $APP_PATH"

echo "==> Installing $APP_PATH"
xcrun devicectl device install app --device "$DEVICE_UDID" "$APP_PATH"

echo "==> Launching $BUNDLE_ID"
if ! xcrun devicectl device process launch --device "$DEVICE_UDID" --terminate-existing "$BUNDLE_ID"; then
  echo "Installed, but launch failed (the device may be asleep). Open Freedom Player with the remote." >&2
fi

echo "==> Done"
