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
run "Compile backend" python3 -m compileall -q Backend Modules
run "Validate game modules" python3 Tools/validate_game_module.py --all
while IFS= read -r test; do
  if run "$test" python3 "$test"; then status=pass; else status=fail; fi
  printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/test-results"
done <<< "$tests"

if [ -n "${MGT_CI_SCOPE_BASE:-}" ]; then
  printf '%s\n' "$tests" > "$LANE_TMP/full-tests"
  python3 Tools/ci_scope.py --base "$MGT_CI_SCOPE_BASE" --lane linux \
    --full "$LANE_TMP/full-tests" --results "$LANE_TMP/test-results" ||
    echo "Could not report test scope; the full portable suite ran." >&2
fi

if ((${#failures[@]})); then printf 'FAILED: %s\n' "${failures[@]}" >&2; exit 1; fi
echo "linux_checks_ok"
