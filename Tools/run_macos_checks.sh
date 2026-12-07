#!/usr/bin/env bash
# Run every macOS test (MGT_PLATFORM = "macos"). Tests get a private HOME and
# TMPDIR so nothing can reach real saves or ~/Library. Only git-tracked tests
# run, one at a time. --skip-foreground leaves out the journeys that need
# foreground activation; they fail on a busy desktop, and --foreground-only
# runs just them. --shard K/N runs part K of N parts with similar run time, so
# CI can split the lane across runners.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

usage() { echo "usage: run_macos_checks.sh [--skip-foreground | --foreground-only] [--shard K/N]" >&2; exit 2; }
foreground=include
shard=
while (($#)); do
  case "$1" in
    --skip-foreground|--foreground-only)
      [ "$foreground" = include ] || usage
      foreground="$1" ;;
    --shard)
      [ $# -ge 2 ] || usage
      shard="$2"; shift ;;
    *) usage ;;
  esac
  shift
done
selection=(--foreground include)
if [ "$foreground" = --skip-foreground ]; then
  selection=(--foreground exclude)
elif [ "$foreground" = --foreground-only ]; then
  selection=(--foreground only)
fi

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

# Scope the complete lane first, then shard what was selected, so the report
# compares against every macOS test and the halves balance the scoped set.
tests="$(python3 Tools/test_platform.py macos "${selection[@]}")" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
scope_base="${MGT_CI_SCOPE_BASE:-}"
if [ "$foreground" = --foreground-only ]; then scope_base=; fi
if [ -n "$scope_base" ]; then
  if scoped="$(python3 Tools/ci_scope.py --base "$scope_base" --select --full "$LANE_TMP/full-tests")"; then
    tests="$scoped"
  else
    echo "Could not select tests; running the full macOS test set." >&2
  fi
fi
if [ -n "$shard" ]; then
  printf '%s\n' "$tests" > "$LANE_TMP/selected-tests"
  tests="$(python3 Tools/test_platform.py macos "${selection[@]}" --only "$LANE_TMP/selected-tests" --shard "$shard")" ||
    { echo "ERROR: could not shard the selected macOS tests" >&2; exit 2; }
fi

failures=()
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
if [ "$foreground" = --foreground-only ] && [ ! -s "$LANE_TMP/scheduled-tests" ]; then
  echo "ERROR: no macOS foreground tests found" >&2
  exit 2
fi
if [ -n "$scope_base" ]; then
  python3 Tools/ci_scope.py --base "$scope_base" --lane macOS \
    --full "$LANE_TMP/full-tests" --results "$LANE_TMP/test-results" \
    --scheduled "$LANE_TMP/scheduled-tests" ||
    echo "Could not report test scope." >&2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "macos_checks_ok"
