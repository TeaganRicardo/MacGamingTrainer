"""The extra-runner setup script refuses unsafe runs before it changes anything.

It only ever runs for real on the CI Mac, with sudo, by the owner. Here it is
checked for syntax, argument validation, its platform and root guards (with a
stub uname and id), and for keeping the registration token out of argv.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Tools" / "ci_runner" / "add_mac_runner.sh"
TEXT = SCRIPT.read_text(encoding="utf-8")


def run(*args, path=None):
    env = {key: value for key, value in os.environ.items() if not key.startswith("MGT_RUNNER_")}
    if path:
        env["PATH"] = f"{path}:{env['PATH']}"
    return subprocess.run(["bash", str(SCRIPT), *args], env=env, capture_output=True, text=True,
                          stdin=subprocess.DEVNULL, timeout=30)


subprocess.run(["bash", "-n", str(SCRIPT)], check=True)
if shutil.which("shellcheck"):
    subprocess.run(["shellcheck", "-S", "warning", str(SCRIPT)], check=True)

for bad in ([], ["1"], ["live"], ["5"], ["--remove"], ["--start"], ["2", "--token", "x"], ["--remove", "1"]):
    result = run(*bad)
    assert result.returncode == 2 and "usage:" in result.stderr, (bad, result)

if os.uname().sysname != "Darwin":
    result = run("2")
    assert result.returncode == 1 and "run this on the CI Mac" in result.stderr, result

with tempfile.TemporaryDirectory(prefix="mgt-add-runner-") as temporary:
    stubs = Path(temporary)
    (stubs / "uname").write_text("#!/bin/sh\necho Darwin\n")
    (stubs / "id").write_text("#!/bin/sh\n[ \"$1\" = -u ] && echo 501 && exit 0\nexit 1\n")
    for stub in ("uname", "id"):
        (stubs / stub).chmod(0o755)
    for args, again in ((["2", "3", "2"], "add_mac_runner.sh 2 3"), (["--remove", "3"], "add_mac_runner.sh --remove 3"),
                        (["--start", "2"], "add_mac_runner.sh --start 2"), (["--stop", "2"], "add_mac_runner.sh --stop 2")):
        result = run(*args, path=stubs)
        assert result.returncode == 1 and "run with sudo" in result.stderr and again in result.stderr, result

# The token reaches config.sh through stdin and the runner's input variable only.
assert "--token" not in TEXT
assert "ACTIONS_RUNNER_INPUT_TOKEN" in TEXT and "read -r -s" in TEXT
assert not re.search(r"echo[^\n]*\$token", TEXT), "the token must never be echoed"
# Same label, no default labels, and never the first runner's own files.
assert '--labels "$LABEL" --no-default-labels' in TEXT and 'LABEL="mgt-local-xcode-27-3"' in TEXT
for line in TEXT.splitlines():
    if re.search(r"\brm\b", line) and not line.lstrip().startswith("#"):
        assert "runner-live" not in line and "SOURCE_" not in line, line
assert '"$CI_ROOT"/runner-[2-4]) rm -rf' in TEXT
# Added instances stay stopped until --start: the routing accepts only mgt-mac-ci today.
add_body = TEXT[TEXT.index("add_one() {"):TEXT.index("start_one() {")]
assert "launchctl bootstrap" not in add_body and 'launchctl disable "system/$job"' in add_body
print("add_mac_runner_ok")
