#!/usr/bin/env bash
# Run every declared macOS or dual-platform test. Tests get a private HOME and
# TMPDIR so nothing can reach real saves or ~/Library. Tests run serially by
# default. --overlap-offline adds one slot for named, isolated headless fixtures;
# all other tests, including every native numeric journey, stay in sequence.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

usage() { echo "usage: run_macos_checks.sh [--scope <all|core|module_id>] [--shard K/N] [--overlap-offline]" >&2; exit 2; }
scope="${MGT_CI_SCOPE:-all}"
shard=
overlap_offline=0
while (($#)); do
  case "$1" in
    --scope)
      [ $# -ge 2 ] || usage
      scope="$2"; shift ;;
    --shard)
      [ $# -ge 2 ] || usage
      shard="$2"; shift ;;
    --overlap-offline) overlap_offline=1 ;;
    *) usage ;;
  esac
  shift
done

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
# Foundation (URL.resolvingSymlinksInPath) spells /private/var/... and
# /private/tmp/... without "/private". A TMPDIR that starts with /private would
# otherwise give Python and the Swift workers two spellings of one fixture path.
# Use the short spelling whenever it names the same directory.
case "$LANE_TMP" in
  /private/*) [ "${LANE_TMP#/private}" -ef "$LANE_TMP" ] && LANE_TMP="${LANE_TMP#/private}" ;;
esac
offline_pid=
cleanup() {
  if [ -n "$offline_pid" ]; then
    # The offline slot has its own process group, including compiler children.
    kill -TERM -- "-$offline_pid" 2>/dev/null || true
    wait "$offline_pid" 2>/dev/null || true
  fi
  rm -rf -- "$LANE_TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

receipt_checkout=
receipt_destination="${MGT_TEST_RECEIPT_DIR:-}"
unset MGT_TEST_RECEIPT_DIR
if [ -n "$receipt_destination" ]; then
  source Tools/ci_test_receipt.sh
  receipt_begin
fi

# Build the test list for the active scope, then optionally shard it.
if [ "$scope" = "all" ]; then
  tests="$(bash Tools/test_platform.sh macos --scope all)" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
else
  tests="$(bash Tools/test_platform.sh macos --scope "$scope")" || { echo "ERROR: macOS test discovery failed for scope '$scope'" >&2; exit 2; }
fi
if ! numeric_contracts="$(bash Tools/test_platform.sh macos --scope "$scope" --native-numeric-coverage)"; then
  echo "ERROR: required native numeric test discovery failed for scope '$scope'" >&2
  exit 2
fi
if [ -n "$receipt_checkout" ]; then
  printf '%s' "$numeric_contracts" > "$LANE_TMP/numeric-contracts" || receipt_checkout=
fi
printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
if [ -n "$shard" ] && [ "$shard" != "1/1" ]; then
  tests="$(bash Tools/test_platform.sh macos --scope "$scope" --shard "$shard")" ||
    { echo "ERROR: could not shard the macOS tests" >&2; exit 2; }
fi

shard_label="${shard:-1/1}"
export MGT_MACOS_TEST_SCOPE="$scope" MGT_MACOS_TEST_SHARD="$shard_label"
native_contract() {
  awk -F '\t' -v test="$1" '$1 == test { print $2 "\t" $3 }' <<< "$numeric_contracts"
}
run() {
  local started=$SECONDS journey completion contract
  local -a command=("${@:2}")
  if [ -n "$receipt_checkout" ]; then command=(receipt_capture "$1" "${command[@]}"); fi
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
  case "$1" in
    tests/test_backend_request_outcomes.py|tests/test_core_percent_fields.py|\
    tests/test_delivered_archive_macos.py|tests/test_development_worker_macos.py|\
    tests/test_swift_build_cache_macos.py|\
    Modules/hades/tests/test_hades_worker_save_replay.py) return 0 ;;
    *) return 1 ;;
  esac
}

run_list() {
  local list="$1" results="$2" slot="$3" test work status
  while IFS= read -r test; do
    if [ -n "$receipt_checkout" ]; then receipt_started "$test" "$LANE_TMP/$slot-started"; fi
    if [ "$slot" = offline ]; then
      if (
        work="$(mktemp -d "$LANE_TMP/offline.XXXXXX")" || exit 2
        export TMPDIR="$work" HOME="$work/home"
        mkdir -p "$HOME" || exit 2
        run "$test" python3 "$test"
      ); then status=pass; else status=fail; fi
    elif run "$test" python3 "$test"; then status=pass; else status=fail; fi
    printf '%s\t%s\n' "$status" "$test" >> "$results" || return 2
  done < "$list"
}

# Run the original scheduled set exactly once. Numeric coverage keeps the
# foreground slot, even if an allowlisted test acquires a native receipt later.
: > "$LANE_TMP/foreground"
: > "$LANE_TMP/offline"
: > "$LANE_TMP/foreground-results"
: > "$LANE_TMP/offline-results"
: > "$LANE_TMP/scheduled-tests"
if [ -n "$receipt_checkout" ]; then
  : > "$LANE_TMP/foreground-started" && : > "$LANE_TMP/offline-started" || receipt_checkout=
fi
if [ -n "$tests" ]; then
  while IFS= read -r test; do
    printf '%s\n' "$test" >> "$LANE_TMP/scheduled-tests" || exit 2
    if [ "$overlap_offline" = 1 ] && offline_eligible "$test"; then
      contract="$(native_contract "$test")" || exit 2
      if [ -z "$contract" ]; then
        printf '%s\n' "$test" >> "$LANE_TMP/offline" || exit 2
        continue
      fi
    fi
    printf '%s\n' "$test" >> "$LANE_TMP/foreground" || exit 2
  done <<< "$tests"
fi

if [ -s "$LANE_TMP/offline" ]; then
  echo "macOS offline slot ($scope, shard $shard_label): $(wc -l < "$LANE_TMP/offline" | tr -d ' ') isolated test(s)."
  set -m
  run_list "$LANE_TMP/offline" "$LANE_TMP/offline-results" offline > "$LANE_TMP/offline.log" 2>&1 &
  offline_pid=$!
  set +m
fi
run_list "$LANE_TMP/foreground" "$LANE_TMP/foreground-results" foreground || exit 2
if [ -n "$offline_pid" ]; then
  wait "$offline_pid"
  offline_status=$?
  offline_pid=
  cat "$LANE_TMP/offline.log" || exit 2
  [ "$offline_status" = 0 ] || exit 2
fi
cat "$LANE_TMP/foreground-results" "$LANE_TMP/offline-results" > "$LANE_TMP/test-results" || exit 2
scope_total="$(awk 'NF { n++ } END { print n + 0 }' "$LANE_TMP/full-tests")"
scheduled_count="$(wc -l < "$LANE_TMP/scheduled-tests" | tr -d ' ')"
executed_count="$(wc -l < "$LANE_TMP/test-results" | tr -d ' ')"
passed_count="$(awk -F'\t' '$1 == "pass" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
failed_count="$(awk -F'\t' '$1 == "fail" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
echo "macOS checks ($scope, shard $shard_label): executed $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed; scope total $scope_total)."
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "- macOS lane (\`$scope\`, shard \`$shard_label\`): ran $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed; scope total $scope_total)." >> "$GITHUB_STEP_SUMMARY"
fi
if [ "$executed_count" -ne "$scheduled_count" ]; then
  echo "ERROR: missing macOS test results ($executed_count of $scheduled_count)" >&2
  exit 2
fi
if [ "$failed_count" -ne 0 ]; then
  awk -F '\t' '$1 == "fail" { print "FAILED: " $2 }' "$LANE_TMP/test-results" >&2
  exit 1
fi
echo "macos_checks_ok"
if [ -n "$receipt_checkout" ]; then
  if cat "$LANE_TMP/foreground-started" "$LANE_TMP/offline-started" > "$LANE_TMP/receipt-started"; then
    receipt_finish macos "$shard_label"
  fi
fi
