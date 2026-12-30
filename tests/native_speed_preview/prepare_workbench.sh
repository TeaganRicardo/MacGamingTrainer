#!/bin/bash
# Stage and sign the Core-only preview App and its isolated native pack peers.
set -euo pipefail
if [[ $# -ne 1 ]]; then echo "Usage: $0 OUTPUT" >&2; exit 2; fi
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
work="$(cd "$1" && pwd -P)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT="$sdk"
tools="$(mktemp -d "${TMPDIR:-/tmp}/mgt-preview-tools.XXXXXXXX")"
trap 'rm -rf "$tools"' EXIT
declarations=("$root/Tools/BuildSupport/"{Manifest,ProductInputPaths,ModuleManifestContract,MetadataJSON,SupportedBuild}.swift)
xcrun swiftc -whole-module-optimization -num-threads 4 "${declarations[@]}" "$root/Tools/BuildSupport/BuildIO.swift" \
  "$root/tests/native_speed_preview/prepare_workbench.swift" -o "$tools/prepare"
"$tools/prepare" "$root" "$work"

app="$work/WorkbenchPreview.app"
bin="$app/Contents/MacOS"
PYTHONPATH="$root/tests" python3 - "$app" <<'PYTHON'
from pathlib import Path
import plistlib
import sys
from swift_build import ROOT, build_probe

host = Path(sys.argv[1]) / "Contents"
floor = plistlib.loads((host / "Info.plist").read_bytes())["LSMinimumSystemVersion"]
scripts = ROOT / "tests/native_speed_preview"
build_probe("WorkbenchPreview", core=True, minimum=floor, output=host / "MacOS/WorkbenchPreview", harness_sources=[
    scripts / "HostedSpeedPreview.swift", scripts / "WorkbenchPreviewHost.swift",
    scripts / "PackSpeedPreviewWorker.swift", ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
])
PYTHON
codesign --force --sign - "$app"
codesign --verify --strict "$app"

# The same signed native executable is a peer in each independently sealed pack.
verifier="$(cd "$root" && bash Tools/BuildSupport/run.sh --tool-path)"
for folder in "$work"/peers/*; do
  pack="$folder/pack"
  mkdir -p "$pack/worker"
  cp -p "$bin/WorkbenchPreview" "$pack/worker/preview-worker"
  codesign --force --sign - "$pack/worker/preview-worker"
  codesign --verify --strict "$pack/worker/preview-worker"
  "$verifier" emit-pack-manifest --manifest "$folder/source/module.json" --pack-dir "$pack" --worker worker/preview-worker
  "$verifier" verify-pack "$pack"
done
