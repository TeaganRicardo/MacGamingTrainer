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

source Tools/verification_slots.sh || exit 2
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
  echo "FAIL: $1" >&2
  return 1
}

preflight() {
  run "$@" || failures+=("$1")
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

preflight "Compile host Python ($scope)" compile_host_python
# Only the Host and Pack owners declare a numeric control surface.
if [[ "$scope" != @* ]]; then
  printf '%s\n' "$tests" > "$LANE_TMP/portable-numeric-plan"
  preflight "Validate numeric declarations and generated bindings ($scope)" env MGT_BINDING_TOOL="$binding_tool" bash Tools/generate_module_commands.sh \
    --check --scope "$scope" --require-portable-numeric --portable-plan "$LANE_TMP/portable-numeric-plan"
  preflight "Verify scheduled native numeric coverage ($scope)" bash Tools/test_platform.sh macos --scope "$scope" --native-numeric-coverage
case "$scope" in
  all)
    preflight "Validate game modules" env MGT_BINDING_TOOL="$binding_tool" bash Tools/validate_game_module.sh --all
    ;;
  core) ;;
  *)
    preflight "Validate game module ($scope)" env MGT_BINDING_TOOL="$binding_tool" bash Tools/validate_game_module.sh "$scope"
    ;;
esac
fi

offline_eligible() {
  local header
  IFS= read -r header < "$1" && [ "$header" = '# mgt-portable: isolated' ]
}

if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; fi
run_scheduled_tests Portable "$scope" "$overlap_offline" "$tests"
if ((${#failures[@]})); then exit 1; fi
echo "linux_checks_ok"
