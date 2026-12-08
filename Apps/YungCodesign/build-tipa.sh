#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${APP_DIR}/.build-tipa"
DIST_DIR="${APP_DIR}/dist"
ENTITLEMENTS="${APP_DIR}/TrollStore.entitlements"
TIPA_OUT="${DIST_DIR}/YungCodesign.tipa"

echo "==> 1. Regenerating YungCodesign.xcodeproj via XcodeGen..."
(cd "${APP_DIR}" && xcodegen generate)

echo "==> 2. Building Release arm64 iOS Device App (with real-device Root Persona bridge)..."
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}" "${DIST_DIR}"

xcodebuild build \
  -project "${APP_DIR}/YungCodesign.xcodeproj" \
  -scheme YungCodesign \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "${BUILD_DIR}/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  -quiet

APP_BUNDLE="${BUILD_DIR}/DerivedData/Build/Products/Release-iphoneos/YungCodesign.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "ERROR: Built app bundle not found at ${APP_BUNDLE}"
  exit 1
fi

echo "==> 3. Staging Payload/YungCodesign.app..."
PAYLOAD_DIR="${BUILD_DIR}/Payload"
mkdir -p "${PAYLOAD_DIR}"
cp -R "${APP_BUNDLE}" "${PAYLOAD_DIR}/YungCodesign.app"
STAGED_APP="${PAYLOAD_DIR}/YungCodesign.app"

if [[ -n "${TROLLSTORE_HELPER_PATH:-}" && -f "${TROLLSTORE_HELPER_PATH}" ]]; then
  echo "==> Embedding custom trollstorehelper from ${TROLLSTORE_HELPER_PATH}..."
  cp "${TROLLSTORE_HELPER_PATH}" "${STAGED_APP}/trollstorehelper"
  chmod 0755 "${STAGED_APP}/trollstorehelper"
fi

echo "==> 4. Applying TrollStore entitlements via Apple codesign (ad-hoc XML + DER)..."
codesign --force --sign - --entitlements "${ENTITLEMENTS}" --timestamp=none "${STAGED_APP}"

echo "==> 5. Verifying arm64 architecture & embedded entitlements..."
file "${STAGED_APP}/YungCodesign"
codesign -d --entitlements - --xml "${STAGED_APP}" 2>/dev/null | grep -E "persona-mgmt|no-sandbox|platform-application"

echo "==> 6. Packaging ${TIPA_OUT}..."
rm -f "${TIPA_OUT}"
(cd "${BUILD_DIR}" && zip -r -q "${TIPA_OUT}" Payload)

echo "SUCCESS! Ready for TrollStore installation: ${TIPA_OUT}"
ls -lh "${TIPA_OUT}"
