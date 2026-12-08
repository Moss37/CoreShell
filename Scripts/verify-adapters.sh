#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${ROOT_DIR}/Adapters/sdk-versions.json"

echo "==> 1. Verifying CoreShell root Package.swift has ZERO external dependencies..."
ROOT_DUMP="$(swift package --package-path "${ROOT_DIR}" dump-package)"
ROOT_DEP_COUNT="$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print(len(d.get("dependencies", [])))' <<< "${ROOT_DUMP}")"
if [[ "${ROOT_DEP_COUNT}" -ne 0 ]]; then
  echo "ERROR: Root CoreShell Package.swift must have 0 external dependencies, found ${ROOT_DEP_COUNT}!"
  exit 1
fi
echo "   ✓ Root Package.swift has 0 external dependencies"

echo "==> 2. Validating Adapters/sdk-versions.json and every independent SPM adapter manifest..."
python3 - "${MANIFEST}" "${ROOT_DIR}" <<'PY'
import json, subprocess, sys, pathlib

manifest_path = pathlib.Path(sys.argv[1])
root_dir = pathlib.Path(sys.argv[2])
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

assert manifest.get("packageManager") == "SwiftPM", "Expected SwiftPM packageManager"
assert manifest.get("coreShellRootDependencies") == 0

adapters = manifest["adapters"]
for name, info in adapters.items():
    pkg_dir = root_dir / "Adapters" / name
    assert (pkg_dir / "Package.swift").is_file(), f"Missing Package.swift in {pkg_dir}"
    dump = json.loads(
        subprocess.check_output(
            ["swift", "package", "--package-path", str(pkg_dir), "dump-package"],
            text=True
        )
    )
    deps = dump.get("dependencies", [])
    dist = info["distribution"]
    if dist == "official-spm":
        expected = info.get("dependencies") or [{
            "repository": info["repository"],
            "exactVersion": info["exactVersion"],
            "product": info["product"],
        }]
        for exp in expected:
            matched = False
            for d in deps:
                sc = d.get("sourceControl", [])
                for item in sc:
                    loc = item.get("location", {}).get("remote", [])
                    reqs = item.get("requirement", {}).get("exact", [])
                    if any(r.get("urlString") == exp["repository"] for r in loc) and exp["exactVersion"] in reqs:
                        matched = True
            assert matched, f"{name} missing exact version lock {exp['repository']} == {exp['exactVersion']}"
        print(f"   ✓ {name}: official SPM exact version lock verified")
    else:
        print(f"   ✓ {name}: binaryTarget SPM manifest valid (locked version {info['lockedVersion']})")
PY

echo "==> 3. Building binaryTarget adapters for iOS Simulator (CoreShellWeChat / CoreShellAlipay / CoreShellOneClickAuth)..."
SIM_ID="${SIMULATOR_ID:-}"
if [[ -z "${SIM_ID}" ]]; then
  SIM_ID="$(xcrun simctl list devices available | grep " (Booted)" | head -n 1 | sed -E 's/.*\(([0-9A-F-]+)\) \(Booted\).*/\1/' || true)"
fi
if [[ -z "${SIM_ID}" ]]; then
  SIM_ID="$(xcrun simctl list devices available | grep "iPhone" | head -n 1 | sed -E 's/.*\(([0-9A-F-]+)\).*/\1/')"
fi

for ADAPTER in CoreShellWeChat CoreShellAlipay CoreShellOneClickAuth; do
  echo "   -> Building ${ADAPTER}..."
  (cd "${ROOT_DIR}/Adapters/${ADAPTER}" && xcodebuild build -scheme "${ADAPTER}" -destination "platform=iOS Simulator,id=${SIM_ID}" CODE_SIGNING_ALLOWED=NO)
  echo "   ✓ ${ADAPTER} compiled cleanly for iOS Simulator"
done

echo "==> ✓ All pure-SPM CoreShell Adapters verified!"
