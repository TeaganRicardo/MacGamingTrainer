#!/usr/bin/env bash
# Run every portable test. Tests get a private HOME and TMPDIR so nothing can
# reach real saves or ~/Library. Only git-tracked tests run.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
# Python fixtures use assert for required checks, including in child processes.
unset PYTHONOPTIMIZE

usage() { echo "usage: run_linux_checks.sh [--scope <all|core|@native|@sdk|@tool|module_id>]" >&2; exit 2; }
scope="${MGT_CI_SCOPE:-all}"
while (($#)); do
  case "$1" in
    --scope)
      [ $# -ge 2 ] || usage
      scope="$2"; shift ;;
    *) usage ;;
  esac
  shift
done

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2
binding_tool="${MGT_BINDING_TOOL:-$LANE_TMP/binding-tool}"
unset MGT_BINDING_TOOL

failures=()
run() {
  local started=$SECONDS
  echo "==> $1"
  if "${@:2}"; then
    echo "PASS: $1 ($((SECONDS - started))s)"
    return 0
  fi
  failures+=("$1")
  echo "FAIL: $1" >&2
  return 1
}

if [ "$scope" = "all" ]; then
  tests="$(bash Tools/test_platform.sh linux --scope all)" && [ -n "$tests" ] || { echo "ERROR: no portable tests found or discovery failed" >&2; exit 2; }
else
  tests="$(bash Tools/test_platform.sh linux --scope "$scope")" || { echo "ERROR: portable test discovery failed for scope '$scope'" >&2; exit 2; }
fi

compile_host_python() {
  local listing owner="$scope"
  case "$owner" in @*) owner=core ;; esac
  listing="$(python3 Tools/python_static_checks.py --list --scope "$owner")" || return
  printf '%s\n' "$listing" | python3 -c '
import json
import sys
from pathlib import Path

for path in json.load(sys.stdin)["sources"]:
    compile(Path(path).read_bytes(), path, "exec")
'
}

run "Compile host Python ($scope)" compile_host_python
# Only the Host and Pack owners declare a numeric control surface.
if [[ "$scope" != @* ]]; then
  printf '%s\n' "$tests" > "$LANE_TMP/portable-numeric-plan"
run "Validate numeric declarations and generated bindings ($scope)" env MGT_BINDING_TOOL="$binding_tool" bash Tools/generate_module_commands.sh \
  --check --scope "$scope" --require-portable-numeric --portable-plan "$LANE_TMP/portable-numeric-plan"
run "Verify scheduled native numeric coverage ($scope)" bash Tools/test_platform.sh macos --scope "$scope" --native-numeric-coverage
case "$scope" in
  all)
    run "Validate game modules" env MGT_BINDING_TOOL="$binding_tool" bash Tools/validate_game_module.sh --all
    ;;
  core) ;;
  *)
    run "Validate game module ($scope)" env MGT_BINDING_TOOL="$binding_tool" bash Tools/validate_game_module.sh "$scope"
    ;;
esac
fi
# An empty test list for an isolated scope is valid; full discovery above must find tests.
: > "$LANE_TMP/test-results"
: > "$LANE_TMP/scheduled-tests"
if [ -n "$tests" ]; then
  while IFS= read -r test; do
    printf '%s\n' "$test" >> "$LANE_TMP/scheduled-tests"
  done <<< "$tests"
  while IFS= read -r test; do
    if run "$test" python3 "$test"; then status=pass; else status=fail; fi
    printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/test-results"
  done <<< "$tests"
fi
scheduled_count="$(wc -l < "$LANE_TMP/scheduled-tests" | tr -d ' ')"
executed_count="$(wc -l < "$LANE_TMP/test-results" | tr -d ' ')"
passed_count="$(awk -F'\t' '$1 == "pass" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
failed_count="$(awk -F'\t' '$1 == "fail" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
echo "Portable checks ($scope): executed $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)."
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "- Portable lane (\`$scope\`): ran $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)." >> "$GITHUB_STEP_SUMMARY"
fi
if [ "$scheduled_count" -ne "$executed_count" ] || [ "$executed_count" -ne "$((passed_count + failed_count))" ]; then
  echo "ERROR: missing portable results for $scope" >&2
  exit 2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "linux_checks_ok"
