#!/bin/bash
# Compile the selected shipping products alongside tests on the same runner.
# Only the producer writes the ZIPs. Mounts run after both sides have joined.
set -euo pipefail
unset MGT_PACK_FIXTURE_CORE MGT_WORKER_SDK_CACHE_DIR
cd "$(dirname "$0")/.."
verifier="$(bash Tools/BuildSupport/run.sh --tool-path)"
echo "MGT_VERIFICATION_TOOL=$verifier" >> "$GITHUB_ENV"

remove_checkout() {
  [ -n "$checkout" ] || return 0
  if [ -f "$checkout/.git" ]; then
    git worktree remove --force "$checkout"
  elif [ -d "$checkout" ]; then
    rmdir "$checkout"
  fi
}

build_app() {
  local archive="$RUNNER_TEMP/MacGamingTrainer.zip"
  # An independent index proves the real Core builds without any Modules.
  # The test checkout keeps its complete source and can never supply an
  # untracked input to the signed release candidate.
  # A synced RUNNER_TEMP can add Finder metadata to the signed App even
  # after verification. Only the ZIP and logs belong there. Keep the App
  # in the same private temporary storage as build.sh's signing stage.
  checkout=
  trap remove_checkout EXIT
  checkout="$(mktemp -d "${TMPDIR:-/tmp}/mgt-core-only.XXXXXX")"
  git worktree add --quiet --no-checkout --detach "$checkout" HEAD
  git -C "$checkout" sparse-checkout set --no-cone '/Sources/' '/Tools/' '/Native/' '/Resources/' '/app.json' '/Info.plist' '/build.sh' '/AppIcon.icns' '/.gitignore' '/tests/test_delivered_archive_macos.py' '/tests/build_support_fixture.py'
  git -C "$checkout" checkout --quiet --detach HEAD
  test "$(git rev-parse HEAD)" = "$(git -C "$checkout" rev-parse HEAD)"
  cd "$checkout"
  test ! -e Modules
  test ! -e ContractFixtures
  test -z "$(git status --porcelain)"
  export MGT_BUILD_TOOL="$verifier" MGT_BUILD_ROOT="$PWD"
  unset MGT_BUILD_OUTPUT_DIR
  ./build.sh --core-only | tee "$RUNNER_TEMP/app-build.log"
  grep -F "MGT_BUILD_TIMING mode=release selection=:core phase=swift-optimized-frontend " "$RUNNER_TEMP/app-build.log"
  "$verifier" verify-module-build core-only --archive "$archive" --linked-sdk "$MGT_PACKAGING_SDK" \
    --verify-host-selection --require-python-free --require-lldb-free
  shasum -a 256 "$archive" | tee -a "$GITHUB_STEP_SUMMARY"
  python3 tests/test_delivered_archive_macos.py --archive "$archive" --build-tool "$verifier"
  cd - >/dev/null
}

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
cleanup() {
  trap '' INT TERM
  local pid
  for pid in $(jobs -p); do
    kill -TERM -- "-$pid" 2>/dev/null || true
  done
  wait || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Give each job its own process group. A trapped signal interrupts wait
# even when only this driver receives the cancellation.
set -m
if [ "$app" = true ]; then
  [ "$packs" = 0 ] || exit 2
  # The process we wait for must also run the checkout's EXIT trap.
  (
    trap 'exit 143' TERM
    build_app
  ) &
  producer=$!
elif [ "$packs" -gt 0 ]; then
  # The Pack model and the later signed mounts can share their test-only
  # Core within this job. Never include it in a restored cache or archive.
  MGT_PACK_FIXTURE_CORE="$(mktemp -d "$RUNNER_TEMP/pack-fixture-core.XXXXXX")"
  export MGT_PACK_FIXTURE_CORE
  export MGT_WORKER_SDK_CACHE_DIR="$(mktemp -d "$RUNNER_TEMP/worker-sdk.XXXXXX")"
  echo "MGT_PACK_FIXTURE_CORE=$MGT_PACK_FIXTURE_CORE" >> "$GITHUB_ENV"
  echo "MGT_WORKER_SDK_CACHE_DIR=$MGT_WORKER_SDK_CACHE_DIR" >> "$GITHUB_ENV"
  build_packs &
  producer=$!
fi

status=0
selected="$(jq -r '.[]' <<< "$LANE_SCOPES")"
if [ -n "$selected" ]; then
  while IFS= read -r scope; do
    started=$SECONDS
    bash Tools/run_macos_checks.sh --scope "$scope" --overlap-offline </dev/null &
    result=0
    wait "$!" || result=$?
    case "$result" in
      0) outcome=success ;;
      130|143) exit "$result" ;;
      *) outcome=failure; status=1 ;;
    esac
    echo "macOS test ($scope) duration: $((SECONDS-started))s ($outcome)." | tee -a "$GITHUB_STEP_SUMMARY"
  done <<< "$selected"
fi
if [ -n "$producer" ]; then
  wait "$producer" || status=1
fi
exit "$status"
