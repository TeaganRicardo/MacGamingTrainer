from pathlib import Path
import subprocess
import sys
import time

root = Path.cwd()
runner = root / "Tools/run_macos_checks.sh"
source = runner.read_text()
hook = "# Run the original scheduled set exactly once."
assert source.count(hook) == 1
filter_tests = r'''
selected=()
while IFS= read -r test; do
  case "$test" in
    tests/test_backend_request_outcomes.py|tests/test_core_host_lifecycle_macos.py|\
    tests/test_delivered_archive_macos.py|tests/test_host_presentation_macos.py|\
    tests/test_multi_game_context_state.py|Modules/hades2/tests/test_hades2_model_flow.py|\
    Modules/hades2/tests/test_hades2_save_journeys_macos.py)
      selected+=("$test") ;;
  esac
done <<< "$tests"
expected=5
[ "$scope" != hades2 ] || expected=2
[ "${#selected[@]}" = "$expected" ] || { echo "Unexpected scope sample: $scope" >&2; exit 2; }
tests="$(printf '%s\n' "${selected[@]}")"
'''
temporary = runner.with_name(".mgt-graph-transport-test.sh")
temporary.write_text(source.replace(hook, filter_tests + hook, 1))
started = time.monotonic()
try:
    for scope in ("core", "hades2"):
        began = time.monotonic()
        subprocess.run(["bash", str(temporary), "--scope", scope, "--overlap-offline"], check=True)
        print(f"MGT_GRAPH_SCOPE_WALL {scope} {time.monotonic() - began:.6f}", flush=True)
finally:
    temporary.unlink()
print(f"MGT_GRAPH_TRIAL_WALL {sys.argv[1]} {time.monotonic() - started:.6f}", flush=True)
