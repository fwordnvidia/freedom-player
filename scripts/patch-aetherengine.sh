#!/usr/bin/env bash
# Apply the Xcode 26.6 Swift type-checker workaround to the pinned AetherEngine checkout.
# Usage: scripts/patch-aetherengine.sh <derived-data-path>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DERIVED_DATA="${1:?usage: patch-aetherengine.sh <derived-data-path>}"
PACKAGE_DIR="$DERIVED_DATA/SourcePackages/checkouts/AetherEngine"
PATCH="$ROOT_DIR/patches/aetherengine-7.83.1-typecheck.patch"

[[ -d "$PACKAGE_DIR" ]] || { echo "error: AetherEngine checkout not found at $PACKAGE_DIR" >&2; exit 1; }
if git -C "$PACKAGE_DIR" apply --reverse --check "$PATCH" >/dev/null 2>&1; then
  echo "AetherEngine type-check workaround already applied."
  exit 0
fi
git -C "$PACKAGE_DIR" apply "$PATCH"
echo "Applied AetherEngine type-check workaround."
