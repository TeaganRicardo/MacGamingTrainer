#!/bin/bash
# Compile the selected shipping products alongside tests on the same runner.
# Only the producer writes the ZIPs. Mounts run after both sides have joined.
set -euo pipefail
cd "$(dirname "$0")/.."
verifier="$(bash Tools/BuildSupport/run.sh --tool-path)"
echo "MGT_VERIFICATION_TOOL=$verifier" >> "$GITHUB_ENV"

build_app() (
  set -euo pipefail
  local checkout="$RUNNER_TEMP/core-only" archive="$RUNNER_TEMP/MacGamingTrainer.zip"
  # An independent index proves the real Core builds without any Modules.
  # The test checkout keeps its complete source and can never supply an
  # untracked input to the signed release candidate.
  git worktree add --quiet --no-checkout --detach "$checkout" HEAD
  trap 'git worktree remove --force "$checkout"' EXIT
  git -C "$checkout" sparse-checkout set --no-cone '/Sources/' '/Tools/' '/Native/' '/Resources/' '/app.json' '/Info.plist' '/build.sh' '/AppIcon.icns' '/.gitignore' '/tests/test_delivered_archive_macos.py' '/tests/build_support_fixture.py'
  git -C "$checkout" checkout --quiet --detach HEAD
  test "$(git rev-parse HEAD)" = "$(git -C "$checkout" rev-parse HEAD)"
  cd "$checkout"
  test ! -e Modules
  test ! -e ContractFixtures
  test -z "$(git status --porcelain)"
  export MGT_BUILD_TOOL="$verifier" MGT_BUILD_ROOT="$PWD"
  ./build.sh --core-only | tee "$RUNNER_TEMP/app-build.log"
  grep -F "MGT_BUILD_TIMING mode=release selection=:core phase=swift-optimized-frontend " "$RUNNER_TEMP/app-build.log"
  "$verifier" verify-module-build core-only --archive "$archive" --linked-sdk "$MGT_PACKAGING_SDK" \
    --verify-host-selection --probe-local-swift-workers --require-python-free --require-lldb-free
  shasum -a 256 "$archive" | tee -a "$GITHUB_STEP_SUMMARY"
  python3 tests/test_delivered_archive_macos.py --archive "$archive" --build-tool "$verifier"
  cd - >/dev/null
)

build_packs() {
  local receipts="$RUNNER_TEMP/pack-candidates.receipts" module log selected
  selected="$(jq -er '.[]' <<< "$PACKS_JSON")"
  : > "$receipts"
  while IFS= read -r module; do
    log="$RUNNER_TEMP/pack-$module.log"
    MGT_BUILD_TOOL="$verifier" bash Tools/prepare_release_artifact.sh pack "Modules/$module" "$RUNNER_TEMP/pack-candidates" | tee "$log"
    grep '^MGT_ARTIFACT_RESULT ' "$log" | tee -a "$receipts" >> "$GITHUB_STEP_SUMMARY"
  done <<< "$selected"
}

app="$(jq -er '.app | tostring' <<< "$MAC_JOB")"
packs="$(jq -er 'length' <<< "$PACKS_JSON")"
producer=
if [ "$app" = true ]; then
  [ "$packs" = 0 ] || exit 2
  build_app &
  producer=$!
elif [ "$packs" -gt 0 ]; then
  build_packs &
  producer=$!
fi

status=0
selected="$(jq -r '.[]' <<< "$LANE_SCOPES")"
if [ -n "$selected" ]; then
  while IFS= read -r scope; do
    started=$SECONDS
    if bash Tools/run_macos_checks.sh --scope "$scope" --overlap-offline; then
      outcome=success
    else
      outcome=failure
      status=1
    fi
    echo "macOS test ($scope) duration: $((SECONDS-started))s ($outcome)." | tee -a "$GITHUB_STEP_SUMMARY"
  done <<< "$selected"
fi
if [ -n "$producer" ]; then
  wait "$producer" || status=1
fi
exit "$status"
