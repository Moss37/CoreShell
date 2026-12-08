#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/.build/xcframework"
RELEASE_DIR="${ROOT_DIR}/CoreShell-Release/SDK"
DSYM_ARCHIVE_DIR="${RELEASE_DIR}/dSYMs"
BASELINE_API_FILE="${ROOT_DIR}/Scripts/api-baseline/CoreShell.public-api.swiftinterface"
CURRENT_API_FILE="${RELEASE_DIR}/CoreShell.public-api.swiftinterface"
API_DIFF_FILE="${RELEASE_DIR}/api-diff.txt"
PROJECT_PATH="${BUILD_DIR}/CoreShellFramework.xcodeproj"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

echo "==> 1. Generating Xcode project via XcodeGen..."
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}" "${RELEASE_DIR}"
rm -rf "${DSYM_ARCHIVE_DIR}"
mkdir -p "${DSYM_ARCHIVE_DIR}"
xcodegen generate --spec "${ROOT_DIR}/Scripts/xcframework-project.yml" --project "${BUILD_DIR}"

echo "==> 2. Archiving CoreShell for iOS Device (arm64)..."
IOS_ARCHIVE="${BUILD_DIR}/CoreShell-iOS.xcarchive"
xcodebuild archive \
  -project "${PROJECT_PATH}" \
  -scheme CoreShell \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "${IOS_ARCHIVE}" \
  SKIP_INSTALL=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO

echo "==> 3. Archiving CoreShell for iOS Simulator (arm64 + x86_64)..."
SIM_ARCHIVE="${BUILD_DIR}/CoreShell-Sim.xcarchive"
xcodebuild archive \
  -project "${PROJECT_PATH}" \
  -scheme CoreShell \
  -configuration Release \
  -destination "generic/platform=iOS Simulator" \
  -archivePath "${SIM_ARCHIVE}" \
  SKIP_INSTALL=NO \
  BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO

IOS_DSYM="${IOS_ARCHIVE}/dSYMs/CoreShell.framework.dSYM"
SIM_DSYM="${SIM_ARCHIVE}/dSYMs/CoreShell.framework.dSYM"

if [[ ! -d "${IOS_DSYM}" || ! -d "${SIM_DSYM}" ]]; then
  echo "ERROR: Expected dSYM bundles missing from archive outputs!"
  exit 1
fi

echo "==> 4. Creating CoreShell.xcframework (auto-embedding archive dSYMs & BCSymbolMaps)..."
XCFRAMEWORK_OUT="${RELEASE_DIR}/CoreShell.xcframework"
rm -rf "${XCFRAMEWORK_OUT}"
xcodebuild -create-xcframework \
  -archive "${IOS_ARCHIVE}" -framework CoreShell.framework \
  -archive "${SIM_ARCHIVE}" -framework CoreShell.framework \
  -output "${XCFRAMEWORK_OUT}"

echo "==> 5. Verifying PrivacyInfo.xcprivacy, DEBUG stripping & dSYM UUID match across EVERY slice..."
SLICE_COUNT=0
SLICE_NAMES=()
for SLICE_DIR in "${XCFRAMEWORK_OUT}"/ios-*; do
  if [[ -d "${SLICE_DIR}" ]]; then
    SLICE_COUNT=$((SLICE_COUNT + 1))
    SLICE_NAME="$(basename "${SLICE_DIR}")"
    SLICE_NAMES+=("${SLICE_NAME}")

    PRIVACY_FILE="${SLICE_DIR}/CoreShell.framework/PrivacyInfo.xcprivacy"
    if [[ ! -f "${PRIVACY_FILE}" ]]; then
      echo "ERROR: Missing PrivacyInfo.xcprivacy in slice ${SLICE_NAME}!"
      exit 1
    fi
    plutil -lint "${PRIVACY_FILE}" >/dev/null

    BINARY_FILE="${SLICE_DIR}/CoreShell.framework/CoreShell"
    if nm -gU "${BINARY_FILE}" 2>/dev/null | grep -E "ShellDebugHub|ShellFLEXExplorer|ShellNetworkFaultInjector" >/dev/null; then
      echo "ERROR: DEBUG-only symbol leaked into Release slice ${SLICE_NAME}!"
      exit 1
    fi

    SLICE_DSYM="${SLICE_DIR}/dSYMs/CoreShell.framework.dSYM"
    if [[ ! -d "${SLICE_DSYM}" ]]; then
      echo "ERROR: Missing embedded dSYM in slice ${SLICE_NAME}!"
      exit 1
    fi

    BIN_UUIDS="$(dwarfdump --uuid "${BINARY_FILE}" | awk '{print $2}' | sort)"
    DSYM_UUIDS="$(dwarfdump --uuid "${SLICE_DSYM}" | awk '{print $2}' | sort)"
    if [[ -z "${BIN_UUIDS}" || "${BIN_UUIDS}" != "${DSYM_UUIDS}" ]]; then
      echo "ERROR: Mach-O UUID (${BIN_UUIDS}) does not match dSYM UUID (${DSYM_UUIDS}) in slice ${SLICE_NAME}!"
      exit 1
    fi

    mkdir -p "${DSYM_ARCHIVE_DIR}/${SLICE_NAME}"
    cp -R "${SLICE_DSYM}" "${DSYM_ARCHIVE_DIR}/${SLICE_NAME}/"
    echo "   ✓ Slice ${SLICE_NAME}: PrivacyInfo valid, 0 DEBUG symbols leaked, dSYM UUID matched"
  fi
done
if [[ "${SLICE_COUNT}" -lt 2 ]]; then
  echo "ERROR: Expected at least 2 slices (device + simulator), found ${SLICE_COUNT}"
  exit 1
fi

echo "==> 6. Extracting normalized Public API snapshot & computing API diff..."
DEVICE_INTERFACE="$(find "${XCFRAMEWORK_OUT}/ios-arm64/CoreShell.framework/Modules/CoreShell.swiftmodule" -name "*.swiftinterface" ! -name "*.private.swiftinterface" | sort | head -n 1)"
if [[ -z "${DEVICE_INTERFACE}" || ! -f "${DEVICE_INTERFACE}" ]]; then
  echo "ERROR: Public .swiftinterface not found in ios-arm64 slice!"
  exit 1
fi

grep -v -E '^// swift-(interface-format-version|compiler-version|module-flags)' "${DEVICE_INTERFACE}" > "${CURRENT_API_FILE}"

API_BREAKING_CHANGES=0
API_ADDED_LINES=0
if [[ -f "${BASELINE_API_FILE}" ]]; then
  if [[ "${UPDATE_API_BASELINE:-0}" == "1" ]]; then
    cp "${CURRENT_API_FILE}" "${BASELINE_API_FILE}"
    echo "Baseline updated from current build." > "${API_DIFF_FILE}"
    echo "   ✓ Updated public API baseline at ${BASELINE_API_FILE}"
  elif diff -u "${BASELINE_API_FILE}" "${CURRENT_API_FILE}" > "${API_DIFF_FILE}"; then
    echo "No public API changes against baseline." > "${API_DIFF_FILE}"
    echo "   ✓ Public API matches baseline (0 changes)"
  else
    read -r API_ADDED_LINES API_BREAKING_CHANGES < <(
      awk '
        /^\+[^+]/ { added++ }
        /^-[^-]/  { removed++ }
        END       { printf "%d %d\n", added + 0, removed + 0 }
      ' "${API_DIFF_FILE}"
    )
    echo "   ✓ Public API diff written to ${API_DIFF_FILE} (+${API_ADDED_LINES} / -${API_BREAKING_CHANGES} lines)"
    if [[ "${API_BREAKING_CHANGES}" -gt 0 && "${ALLOW_BREAKING_API_CHANGES:-0}" != "1" ]]; then
      echo "ERROR: Detected ${API_BREAKING_CHANGES} removed/modified public API line(s) against baseline!"
      echo "Review ${API_DIFF_FILE}. Set ALLOW_BREAKING_API_CHANGES=1 if intentional, or UPDATE_API_BASELINE=1 to update baseline."
      exit 1
    fi
  fi
else
  mkdir -p "$(dirname "${BASELINE_API_FILE}")"
  cp "${CURRENT_API_FILE}" "${BASELINE_API_FILE}"
  echo "Baseline initialized from current build." > "${API_DIFF_FILE}"
  echo "   ✓ Initialized public API baseline at ${BASELINE_API_FILE}"
fi

if [[ -n "${SIGN_IDENTITY}" ]]; then
  echo "==> 7. Signing XCFramework with identity: ${SIGN_IDENTITY}"
  codesign --timestamp -v --sign "${SIGN_IDENTITY}" "${XCFRAMEWORK_OUT}"
else
  echo "==> 7. Skipping codesign (set CODESIGN_IDENTITY env var to sign for distribution)."
fi

echo "==> 8. Packaging XCFramework & dSYMs archives, computing SPM checksum & writing build-manifest.json..."
ZIP_OUT="${RELEASE_DIR}/CoreShell.xcframework.zip"
DSYM_ZIP_OUT="${RELEASE_DIR}/CoreShell.dSYMs.zip"
rm -f "${ZIP_OUT}" "${DSYM_ZIP_OUT}"
(cd "${RELEASE_DIR}" && zip -r -y "$(basename "${ZIP_OUT}")" "CoreShell.xcframework" >/dev/null)
(cd "${RELEASE_DIR}" && zip -r -y "$(basename "${DSYM_ZIP_OUT}")" "dSYMs" >/dev/null)
CHECKSUM="$(swift package compute-checksum "${ZIP_OUT}")"

GIT_REV="$(git -C "${ROOT_DIR}" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
SWIFT_VER="$(swift --version | head -n 1 | tr -d '\r')"
XCODE_VER="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
BUILT_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
SLICES_JSON="$(printf '"%s",' "${SLICE_NAMES[@]}" | sed 's/,$//')"

cat > "${RELEASE_DIR}/build-manifest.json" <<EOF
{
  "artifact": "CoreShell.xcframework",
  "dSYMArchive": "CoreShell.dSYMs.zip",
  "publicAPISnapshot": "CoreShell.public-api.swiftinterface",
  "publicAPIDiff": "api-diff.txt",
  "addedPublicAPILines": ${API_ADDED_LINES},
  "removedPublicAPILines": ${API_BREAKING_CHANGES},
  "builtAtUTC": "${BUILT_AT}",
  "gitRevision": "${GIT_REV}",
  "swiftVersion": "${SWIFT_VER}",
  "xcodeVersion": "${XCODE_VER}",
  "slices": [${SLICES_JSON}],
  "spmBinaryChecksum": "${CHECKSUM}"
}
EOF

echo "Done! XCFramework: ${XCFRAMEWORK_OUT}"
echo "dSYMs Archive: ${DSYM_ZIP_OUT}"
echo "Public API Snapshot: ${CURRENT_API_FILE}"
echo "Manifest: ${RELEASE_DIR}/build-manifest.json"
echo "SPM Binary Checksum: ${CHECKSUM}"
