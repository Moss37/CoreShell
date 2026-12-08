#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <AppName> <OutputDir> [BundlePrefix]"
  echo "Example: $0 DemoApp ../DemoApp com.company"
  exit 1
fi

APP_NAME="$1"
OUTPUT_DIR="$2"
BUNDLE_PREFIX="${3:-com.enterprise}"
APP_NAME_LOWER="$(echo "${APP_NAME}" | tr '[:upper:]' '[:lower:]')"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

mkdir -p "${OUTPUT_DIR}/Sources"
cp -R "${SCRIPT_DIR}/Sources/"* "${OUTPUT_DIR}/Sources/"

sed \
  -e "s|__APP_NAME__|${APP_NAME}|g" \
  -e "s|__APP_NAME_LOWER__|${APP_NAME_LOWER}|g" \
  -e "s|__BUNDLE_PREFIX__|${BUNDLE_PREFIX}|g" \
  -e "s|__CORESHELL_PATH__|${ROOT_DIR}|g" \
  "${SCRIPT_DIR}/project.yml" > "${OUTPUT_DIR}/project.yml"

sed -i '' "s|__APP_NAME__|${APP_NAME}|g" "${OUTPUT_DIR}/Sources/AppDelegate.swift"

if command -v xcodegen >/dev/null 2>&1; then
  (cd "${OUTPUT_DIR}" && xcodegen generate)
  echo "Created ${APP_NAME}.xcodeproj at ${OUTPUT_DIR}"
else
  echo "Scaffold created at ${OUTPUT_DIR}. Install xcodegen (brew install xcodegen) to generate .xcodeproj."
fi
