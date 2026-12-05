#!/usr/bin/env bash
# Run every macOS test (MGT_PLATFORM = "macos"). Tests get a private HOME and
# TMPDIR so nothing can reach real saves or ~/Library. Only git-tracked tests
# run, one at a time. --skip-foreground leaves out the journeys that need
# foreground activation; they fail on a busy desktop, and --foreground-only
# runs just them. --shard K/N runs part K of N parts with similar run time, so
# CI can split the lane across runners.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

FOREGROUND="tests/test_hades2_view_state_flow.py tests/test_multi_game_contexts.py tests/test_runtime_text_edit_completion.py"
usage() { echo "usage: run_macos_checks.sh [--skip-foreground | --foreground-only] [--shard K/N]" >&2; exit 2; }
foreground=include
selection=()
while (($#)); do
  case "$1" in
    --skip-foreground|--foreground-only)
      [ "$foreground" = include ] || usage
      foreground="$1" ;;
    --shard)
      [ $# -ge 2 ] || usage
      selection+=(--shard "$2"); shift ;;
    *) usage ;;
  esac
  shift
done
if [ "$foreground" = --skip-foreground ]; then
  for test in $FOREGROUND; do selection+=(--exclude "$test"); echo "SKIP (foreground): $test"; done
fi

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

tests="$(python3 Tools/test_platform.py macos ${selection[@]+"${selection[@]}"})" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
failures=()
executed=0
run() {
  local started=$SECONDS
  echo "==> $1"
  if "${@:2}"; then
    echo "PASS: $1 ($((SECONDS - started))s)"
    return 0
  fi
  failures+=("$1")
  echo "FAIL: $1 ($((SECONDS - started))s)" >&2
  return 1
}

while IFS= read -r test; do
  if [ "$foreground" = --foreground-only ] && [[ " $FOREGROUND " != *" $test "* ]]; then continue; fi
  ((executed+=1))
  printf '%s\n' "$test" >> "$LANE_TMP/full-tests"
  if run "$test" python3 "$test"; then status=pass; else status=fail; fi
  printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/test-results"
done <<< "$tests"

if ((executed == 0)); then echo "ERROR: no macOS tests executed" >&2; exit 2; fi
if [ -n "${MGT_CI_SCOPE_BASE:-}" ]; then
  python3 Tools/ci_scope.py --base "$MGT_CI_SCOPE_BASE" --lane macOS \
    --full "$LANE_TMP/full-tests" --results "$LANE_TMP/test-results" ||
    echo "Could not report test scope; the full macOS test set ran." >&2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "macos_checks_ok"
