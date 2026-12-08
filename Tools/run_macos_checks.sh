#!/usr/bin/env bash
# Run every macOS test (MGT_PLATFORM = "macos"). Tests get a private HOME and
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
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

# Scope the complete lane first, then shard what was selected, so the report
# compares against the active scope and parts balance the selected set.
if [ "$scope" = "all" ]; then
  tests="$(python3 Tools/test_platform.py macos --scope all)" && [ -n "$tests" ] || { echo "ERROR: no macOS tests found or discovery failed" >&2; exit 2; }
else
  tests="$(python3 Tools/test_platform.py macos --scope "$scope")" || { echo "ERROR: macOS test discovery failed for scope '$scope'" >&2; exit 2; }
fi
printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
scope_base="${MGT_CI_SCOPE_BASE:-}"
if [ "$scope" = "all" ] && [ -n "$scope_base" ]; then
  if scoped="$(python3 Tools/ci_scope.py --base "$scope_base" --select --full "$LANE_TMP/full-tests")"; then
    tests="$scoped"
  else
    echo "Could not select tests; running the full macOS test set." >&2
  fi
fi
if [ -n "$shard" ]; then
  printf '%s\n' "$tests" > "$LANE_TMP/selected-tests"
  tests="$(python3 Tools/test_platform.py macos --scope "$scope" --only "$LANE_TMP/selected-tests" --shard "$shard")" ||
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
if [ "$scope" = "all" ] && [ -n "$scope_base" ]; then
  python3 Tools/ci_scope.py --base "$scope_base" --lane macOS \
    --full "$LANE_TMP/full-tests" --results "$LANE_TMP/test-results" \
    --scheduled "$LANE_TMP/scheduled-tests" ||
    echo "Could not report test scope." >&2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "macos_checks_ok"
