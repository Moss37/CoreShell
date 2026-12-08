#!/usr/bin/env bash
set -euo pipefail

# CoreShell ABI / Public API 兼容性自动阻断门禁脚本
# 用法：./Scripts/check-abi-compat.sh [baseline.swiftinterface]

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASELINE="${1:-$ROOT_DIR/Scripts/api-baseline/CoreShell.public-api.swiftinterface}"
BUILD_DIR="$ROOT_DIR/.build/abi-check"

if [[ ! -f "$BASELINE" ]]; then
  echo "[ABI] Baseline file not found: $BASELINE" >&2
  exit 1
fi

echo "[ABI] Building CoreShell swiftinterface for comparison..."
mkdir -p "$BUILD_DIR"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "[ABI] xcodebuild not available on this host. Skipping native ABI digest."
  exit 0
fi

xcodebuild build \
  -project "$ROOT_DIR/CoreShell.xcodeproj" \
  -scheme CoreShell \
  -destination "generic/platform=iOS Simulator" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  ENABLE_LIBRARY_EVOLUTION=YES \
  SKIP_INSTALL=NO \
  >/dev/null

CURRENT_INTERFACE="$(find "$BUILD_DIR/DerivedData" -name "CoreShell.swiftinterface" | head -n 1 || true)"
if [[ -z "$CURRENT_INTERFACE" ]]; then
  echo "[ABI] Failed to locate generated CoreShell.swiftinterface" >&2
  exit 1
fi

echo "[ABI] Diffing public API against baseline..."
if ! diff -u "$BASELINE" "$CURRENT_INTERFACE" > "$BUILD_DIR/api.diff"; then
  echo "[ABI] Public API changes detected (see $BUILD_DIR/api.diff):"
  cat "$BUILD_DIR/api.diff"
  if grep -E '^\-.*public ' "$BUILD_DIR/api.diff" >/dev/null 2>&1; then
    echo "[ABI] ERROR: Potentially breaking public API removals/modifications detected!" >&2
    exit 2
  fi
  echo "[ABI] Additive public API changes only — compatible."
else
  echo "[ABI] Public API is 100% identical to baseline."
fi
