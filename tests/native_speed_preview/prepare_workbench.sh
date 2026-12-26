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
declarations=("$root/Tools/BuildSupport/"{Manifest,ModuleManifestContract,MetadataJSON,SupportedBuild}.swift)
xcrun swiftc "${declarations[@]}" "$root/Tools/BuildSupport/BuildIO.swift" \
  "$root/tests/native_speed_preview/prepare_workbench.swift" -o "$tools/prepare"
"$tools/prepare" "$root" "$work"

build=(xcrun swift build --build-system native --sdk "$sdk" --configuration debug --disable-index-store
       --manifest-cache local --package-path "$work/staged-workbench/MacGamingTrainer"
       --scratch-path "$work/staged-workbench/build")
"${build[@]}" --product WorkbenchPreview
bin="$("${build[@]}" --show-bin-path)"
app="$work/WorkbenchPreview.app"
cp -p "$bin/WorkbenchPreview" "$app/Contents/MacOS/WorkbenchPreview"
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
