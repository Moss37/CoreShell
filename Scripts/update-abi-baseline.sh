#!/usr/bin/env bash
set -euo pipefail

# 重新生成并刷新 CoreShell.public-api.swiftinterface 基线文件
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASELINE="$ROOT_DIR/Scripts/api-baseline/CoreShell.public-api.swiftinterface"
BUILD_DIR="$ROOT_DIR/.build/abi-refresh"

mkdir -p "$BUILD_DIR" "$(dirname "$BASELINE")"

xcodebuild build   -project "$ROOT_DIR/CoreShell.xcodeproj"   -scheme CoreShell   -destination "generic/platform=iOS Simulator"   -derivedDataPath "$BUILD_DIR/DerivedData"   BUILD_LIBRARY_FOR_DISTRIBUTION=YES   ENABLE_LIBRARY_EVOLUTION=YES   SKIP_INSTALL=NO   >/dev/null

GENERATED="$(find "$BUILD_DIR/DerivedData" -name "CoreShell.swiftinterface" | head -n 1 || true)"
if [[ -z "$GENERATED" ]]; then
  echo "[ABI] Could not locate generated CoreShell.swiftinterface" >&2
  exit 1
fi

cp "$GENERATED" "$BASELINE"
echo "[ABI] Updated baseline -> $BASELINE"
