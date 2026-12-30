#!/usr/bin/env bash
# Run every portable test. Tests get a private HOME and TMPDIR so nothing can
# reach real saves or ~/Library. Only git-tracked tests run.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
# Python fixtures use assert for required checks, including in child processes.
unset PYTHONOPTIMIZE

usage() { echo "usage: run_linux_checks.sh [--scope <all|core|@native|@sdk|@tool|module_id>] [--overlap-offline]" >&2; exit 2; }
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

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
offline_pid=
foreground_pid=
cleanup() {
  trap '' INT TERM
  local pid
  # A dead leader disappears from the shell job table while its test can
  # still be running. Keep each group until we observe a successful wait.
  for pid in "$offline_pid" "$foreground_pid"; do
    [ -n "$pid" ] || continue
    kill -TERM -- "-$pid" 2>/dev/null || true
  done
  wait || true
  rm -rf -- "$LANE_TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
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
# Only explicitly isolated readers may share a checkout. The complete plan
# above still drives the numeric gate and every scheduled path needs a result.
run_list() {
  local slot="$1" test work status
  local failures=()
  while IFS= read -r test; do
    # The driver waits for the foreground first. Stop dispatching if the
    # other coordinator died without finishing its results.
    if [ -n "$offline_pid" ] && ! kill -0 "$offline_pid" 2>/dev/null && [ ! -f "$LANE_TMP/offline-complete" ]; then
      return 2
    fi
    set -- python3 "$test"
    if [ "$slot" = offline ]; then
      work="$(mktemp -d "$LANE_TMP/offline.XXXXXX")" || return 2
      mkdir "$work/home" || return 2
      set -- env HOME="$work/home" TMPDIR="$work" PYTHONDONTWRITEBYTECODE=1 "$@"
    fi
    if run "$test" "$@" </dev/null; then status=pass; else status=fail; fi
    printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/$slot-results" || return 2
  done < "$LANE_TMP/$slot"
  if [ "$slot" = offline ]; then : > "$LANE_TMP/offline-complete" || return 2; fi
}

for file in scheduled-tests foreground offline foreground-results offline-results; do
  : > "$LANE_TMP/$file" || exit 2
done
if [ -n "$tests" ]; then
  while IFS= read -r test; do
    printf '%s\n' "$test" >> "$LANE_TMP/scheduled-tests" || exit 2
    slot=foreground
    if [ "$overlap_offline" = 1 ] && IFS= read -r header < "$test" && [ "$header" = '# mgt-portable: isolated' ]; then
      slot=offline
    fi
    printf '%s\n' "$test" >> "$LANE_TMP/$slot" || exit 2
  done <<< "$tests"
fi
if [ -s "$LANE_TMP/offline" ]; then
  # Give both slots process groups so a cancelled wait can retire their children.
  # Defer cancellation across the tiny gap between a fork and recording $!.
  interrupted=0
  trap 'interrupted=130' INT
  trap 'interrupted=143' TERM
  set -m
  run_list offline > "$LANE_TMP/offline.log" 2>&1 &
  offline_pid=$!
  run_list foreground &
  foreground_pid=$!
  set +m
  trap 'exit 130' INT
  trap 'exit 143' TERM
  [ "$interrupted" = 0 ] || exit "$interrupted"
  wait "$foreground_pid" || exit 2
  foreground_pid=
  wait "$offline_pid" || exit 2
  offline_pid=
  cat "$LANE_TMP/offline.log" || exit 2
else
  run_list foreground || exit 2
fi
cat "$LANE_TMP/foreground-results" "$LANE_TMP/offline-results" > "$LANE_TMP/test-results" || exit 2
scheduled_count="$(wc -l < "$LANE_TMP/scheduled-tests" | tr -d ' ')"
executed_count="$(wc -l < "$LANE_TMP/test-results" | tr -d ' ')"
passed_count="$(awk -F'\t' '$1 == "pass" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
failed_count="$(awk -F'\t' '$1 == "fail" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
echo "Portable checks ($scope): executed $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)."
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "- Portable lane (\`$scope\`): ran $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)." >> "$GITHUB_STEP_SUMMARY"
fi
cut -f2- "$LANE_TMP/test-results" | LC_ALL=C sort > "$LANE_TMP/reported" || exit 2
if [ "$scheduled_count" -ne "$executed_count" ] || [ "$executed_count" -ne "$((passed_count + failed_count))" ] ||
   ! LC_ALL=C sort "$LANE_TMP/scheduled-tests" | cmp -s - "$LANE_TMP/reported"; then
  echo "ERROR: missing portable results for $scope" >&2
  exit 2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; fi
if [ "$failed_count" -ne 0 ]; then
  awk -F '\t' '$1 == "fail" { print "FAILED: " $2 }' "$LANE_TMP/test-results" >&2
  exit 1
fi
if ((${#failures[@]})); then exit 1; fi
echo "linux_checks_ok"
