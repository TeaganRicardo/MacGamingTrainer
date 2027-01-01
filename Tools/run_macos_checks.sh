#!/usr/bin/env bash
# Run every declared macOS or dual-platform test. Tests get a private HOME and
# TMPDIR so nothing can reach real saves or ~/Library. Tests run serially by
# default. --overlap-offline adds one slot for named, isolated headless fixtures;
# all other tests, including every native numeric journey, stay in sequence.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
# Python fixtures use assert for required checks, including in child processes.
unset PYTHONOPTIMIZE

usage() { echo "usage: run_macos_checks.sh [--scope <all|core|@native|@sdk|@tool|module_id>] [--overlap-offline]" >&2; exit 2; }
scope="${MGT_CI_SCOPE:-all}"
overlap_offline=0
while (($#)); do
  case "$1" in
    --scope)
      [ $# -ge 2 ] || usage
      scope="$2"; shift ;;
    --overlap-offline) overlap_offline=1 ;;
    *) usage ;;
  esac
  shift
done

source Tools/verification_slots.sh || exit 2

# Build the test list for the active scope.
if [ "$scope" = "all" ]; then
  tests="$(bash Tools/test_platform.sh macos --scope all)" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
else
  tests="$(bash Tools/test_platform.sh macos --scope "$scope")" || { echo "ERROR: macOS test discovery failed for scope '$scope'" >&2; exit 2; }
fi
if ! numeric_contracts="$(bash Tools/test_platform.sh macos --scope "$scope" --native-numeric-coverage)"; then
  echo "ERROR: required native numeric test discovery failed for scope '$scope'" >&2
  exit 2
fi

# One immutable package graph across both process groups. Standalone
# invocations do not inherit the marker left by another lane or checkout.
export MGT_MACOS_TEST_SCOPE="$scope" MGT_SWIFT_TEST_SESSION="$LANE_TMP"
native_contract() {
  awk -F '\t' -v test="$1" '$1 == test { print $2 "\t" $3 }' <<< "$numeric_contracts"
}
run() {
  local started=$SECONDS journey completion contract
  local -a command=("${@:2}")
  echo "==> $1"
  if ! contract="$(native_contract "$1")"; then
    echo "ERROR: cannot read required native numeric coverage for $1" >&2
    return 1
  fi
  if [ -n "$contract" ]; then
    IFS=$'\t' read -r journey completion <<< "$contract"
    if MGT_MACOS_TEST_PATH="$1" "${command[@]}" | tee "$LANE_TMP/native-numeric.log"; then
      if awk -v journey="$journey" -v completion="$completion" '
        $1 == "macos_fixture_watchdog_done" && $2 == "journey=" journey {
          completed = verified = 0
          for (i = 3; i <= NF; i++) {
            if ($i == "returncode=0") completed = 1
            if ($i == "native_completion=" completion) verified = 1
          }
          if (completed && verified) found = 1
        }
        END { exit !found }
      ' "$LANE_TMP/native-numeric.log"; then
        echo "PASS: $1 ($((SECONDS - started))s)"
        return 0
      fi
      echo "ERROR: $1 did not complete required native numeric journey '$journey' ($completion)" >&2
    fi
  elif MGT_MACOS_TEST_PATH="$1" "${command[@]}"; then
    echo "PASS: $1 ($((SECONDS - started))s)"
    return 0
  fi
  echo "FAIL: $1 ($((SECONDS - started))s)" >&2
  return 1
}

# These exact fixtures use only temporary data and do not mount UI, take focus,
# or depend on an earlier foreground test. Never infer this from a filename.
offline_eligible() {
  local contract
  case "$1" in
    tests/test_backend_request_outcomes.py|tests/test_core_backend_swiftpm.py|\
    tests/test_delivered_archive_macos.py|\
    tests/test_reference_host_macos.py|tests/test_tool_swift_build_cache_macos.py|\
    Modules/dave_the_diver/tests/test_dave_the_diver_offline_saves.py|\
    Modules/deadcells/tests/test_deadcells_worker_offline.py|\
    Modules/demonic_mahjong/tests/test_profile_save.py|\
    Modules/hades/tests/test_hades_save_value_wire.py|\
    Modules/hades/tests/test_hades_worker_catalog.py|\
    Modules/hades/tests/test_hades_worker_save_replay.py|\
    Modules/hades2/tests/test_hades2_cheats.py|\
    Modules/hades2/tests/test_hades2_direct_attach_macos.py|\
    Modules/hades2/tests/test_hades2_rendezvous_time_warp_macos.py|\
    Modules/hades2/tests/test_hades2_scene_recovery_macos.py|\
    Modules/hades2/tests/test_hades2_shortcut_semantics.py|\
    Modules/hades2/tests/test_hades2_worker_reads.py|\
    Modules/hades2/tests/test_hades2_worker_save_selection.py|\
    Modules/hades2/tests/test_hades2_worker_settings_oracle.py|\
    Modules/lies_of_p/tests/test_lies_of_p_save.py|\
    Modules/vampire_survivors/tests/test_vampire_survivors_offline_saves.py)
      # A required numeric journey always stays in the foreground.
      contract="$(native_contract "$1")" || exit 2
      [ -z "$contract" ] ;;
    *) return 1 ;;
  esac
}

run_scheduled_tests macOS "$scope" "$overlap_offline" "$tests"
echo "macos_checks_ok"
