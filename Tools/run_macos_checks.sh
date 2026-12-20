#!/usr/bin/env bash
# Run every macOS test (MGT_PLATFORM = "macos" or "both"). Tests get a private HOME and
# TMPDIR so nothing can reach real saves or ~/Library. Only git-tracked tests
# run, one at a time. --shard K/N runs part K of N parts with similar run time,
# so CI can split the lane across runners.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

usage() { echo "usage: run_macos_checks.sh [--scope <all|core|module_id>] [--shard K/N]" >&2; exit 2; }
scope="${MGT_CI_SCOPE:-all}"
shard=
while (($#)); do
  case "$1" in
    --scope)
      [ $# -ge 2 ] || usage
      scope="$2"; shift ;;
    --shard)
      [ $# -ge 2 ] || usage
      shard="$2"; shift ;;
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
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

# Build the test list for the active scope, then optionally shard it.
if [ "$scope" = "all" ]; then
  tests="$(python3 Tools/test_platform.py macos --scope all)" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
else
  tests="$(python3 Tools/test_platform.py macos --scope "$scope")" || { echo "ERROR: macOS test discovery failed for scope '$scope'" >&2; exit 2; }
fi
if ! numeric_contracts="$(python3 Tools/test_platform.py macos --scope "$scope" --native-numeric-coverage)"; then
  echo "ERROR: required native numeric test discovery failed for scope '$scope'" >&2
  exit 2
fi
printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
if [ -n "$shard" ] && [ "$shard" != "1/1" ]; then
  tests="$(python3 Tools/test_platform.py macos --scope "$scope" --shard "$shard")" ||
    { echo "ERROR: could not shard the macOS tests" >&2; exit 2; }
fi

shard_label="${shard:-1/1}"
export MGT_MACOS_TEST_SCOPE="$scope" MGT_MACOS_TEST_SHARD="$shard_label"
failures=()
run() {
  local started=$SECONDS journey completion contract
  echo "==> $1"
  if ! contract="$(awk -F '	' -v test="$1" '$1 == test { print $2 "	" $3 }' <<< "$numeric_contracts")"; then
    failures+=("$1")
    echo "ERROR: cannot read required native numeric coverage for $1" >&2
    return 1
  fi
  if [ -n "$contract" ]; then
    IFS=$'\t' read -r journey completion <<< "$contract"
    if MGT_MACOS_TEST_PATH="$1" "${@:2}" | tee "$LANE_TMP/native-numeric.log"; then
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
  elif MGT_MACOS_TEST_PATH="$1" "${@:2}"; then
    echo "PASS: $1 ($((SECONDS - started))s)"
    return 0
  fi
  failures+=("$1")
  echo "FAIL: $1 ($((SECONDS - started))s)" >&2
  return 1
}

# An empty shard is valid after scoping; full discovery above must find tests.
: > "$LANE_TMP/test-results"
: > "$LANE_TMP/scheduled-tests"
if [ -n "$tests" ]; then
  while IFS= read -r test; do
    printf '%s\n' "$test" >> "$LANE_TMP/scheduled-tests"
    if run "$test" python3 "$test"; then status=pass; else status=fail; fi
    printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/test-results"
  done <<< "$tests"
fi
scope_total="$(awk 'NF { n++ } END { print n + 0 }' "$LANE_TMP/full-tests")"
scheduled_count="$(wc -l < "$LANE_TMP/scheduled-tests" | tr -d ' ')"
executed_count="$(wc -l < "$LANE_TMP/test-results" | tr -d ' ')"
passed_count="$(awk -F'\t' '$1 == "pass" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
failed_count="$(awk -F'\t' '$1 == "fail" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
echo "macOS checks ($scope, shard $shard_label): executed $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed; scope total $scope_total)."
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "- macOS lane (\`$scope\`, shard \`$shard_label\`): ran $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed; scope total $scope_total)." >> "$GITHUB_STEP_SUMMARY"
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "macos_checks_ok"
