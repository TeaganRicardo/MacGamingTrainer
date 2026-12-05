#!/usr/bin/env bash
# Run every portable test. Tests get a private HOME and TMPDIR so nothing can
# reach real saves or ~/Library. Only git-tracked tests run.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
trap 'rm -rf -- "$LANE_TMP"' EXIT
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

failures=()
run() {
  echo "==> $1"
  if "${@:2}"; then
    echo "PASS: $1"
    return 0
  fi
  failures+=("$1")
  echo "FAIL: $1" >&2
  return 1
}

tests="$(python3 Tools/test_platform.py linux)" && [ -n "$tests" ] || { echo "ERROR: no portable tests found or discovery failed" >&2; exit 2; }
scope_base="${MGT_CI_SCOPE_BASE:-}"
if [ -n "$scope_base" ]; then
  printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
  if scoped="$(python3 Tools/ci_scope.py --base "$scope_base" --select --full "$LANE_TMP/full-tests")"; then
    tests="$scoped"
  else
    echo "Could not select tests; running the full linux test set." >&2
  fi
fi

run "Compile backend" python3 -m compileall -q Backend Modules
run "Validate game modules" python3 Tools/validate_game_module.py --all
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
if [ -n "$scope_base" ]; then
  python3 Tools/ci_scope.py --base "$scope_base" --lane linux \
    --full "$LANE_TMP/full-tests" --results "$LANE_TMP/test-results" \
    --scheduled "$LANE_TMP/scheduled-tests" ||
    echo "Could not report test scope." >&2
fi
if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "linux_checks_ok"
