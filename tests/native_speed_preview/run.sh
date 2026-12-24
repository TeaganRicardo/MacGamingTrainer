#!/bin/bash
# Keep the foreground XCTest journey identical for manual and scoped CI runs.
set -euo pipefail
if [[ $# -ne 3 ]]; then
  echo 'Usage: run.sh WORK_DIRECTORY DERIVED_DATA XCRESULT' >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
work="$1"
peer_python="$(command -v python3)"
if [[ "$peer_python" == /usr/bin/python3 ]]; then peer_python="$(xcrun --find python3)"; fi
mkdir -p "$work"
bash "$root/tests/native_speed_preview/prepare_workbench.sh" "$work"
# The XCTest target inherits the already-staged App deployment minimum.
xcrun swift "$root/tests/native_speed_preview/prepare_project.swift" "$work" "$peer_python"
xcodebuild -project "$work/NativeSpeedPreview.xcodeproj" -scheme NativeSpeedPreview \
  -destination 'platform=macOS' -parallel-testing-enabled NO \
  -derivedDataPath "$2" -resultBundlePath "$3" \
  -only-testing:PreviewUITests/PreviewUITests/testBilingualHostedSpeedPreviews test
