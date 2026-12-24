#!/bin/bash
# Stage and sign the isolated preview App without invoking its mock peer interpreter.
set -euo pipefail
if [[ $# -ne 1 ]]; then echo "Usage: $0 OUTPUT" >&2; exit 2; fi
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
work="$(cd "$1" && pwd -P)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT="$sdk"
triple="$(xcrun swiftc -print-target-info | plutil -extract target.triple raw -o - -)"
[[ "$triple" == *-apple-macosx* ]] || { echo "Expected a macOS preview toolchain" >&2; exit 2; }
platform="${triple##*-apple-macosx}"
tools="$(mktemp -d "${TMPDIR:-/tmp}/mgt-preview-tools.XXXXXXXX")"
trap 'rm -rf "$tools"' EXIT
declarations=("$root/Tools/BuildSupport/"{Manifest,ModuleManifestContract,MetadataJSON,SupportedBuild}.swift)
xcrun swiftc "${declarations[@]}" "$root/Tools/BuildSupport/BuildManifest.swift" \
  "$root"/Tools/BindingGenerator/*.swift -o "$tools/bindings"
xcrun swiftc "${declarations[@]}" "$root/Tools/BuildSupport/BuildIO.swift" \
  "$root/tests/native_speed_preview/prepare_workbench.swift" -o "$tools/prepare"
"$tools/prepare" "$root" "$work" "$tools/bindings" "$platform"

build=(xcrun swift build --build-system native --sdk "$sdk" --configuration debug --disable-index-store
       --manifest-cache local --package-path "$work/staged-workbench/MacGamingTrainer"
       --scratch-path "$work/staged-workbench/build")
"${build[@]}" --product WorkbenchPreview
bin="$("${build[@]}" --show-bin-path)"
app="$work/WorkbenchPreview.app"
cp -p "$bin/WorkbenchPreview" "$app/Contents/MacOS/WorkbenchPreview"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
