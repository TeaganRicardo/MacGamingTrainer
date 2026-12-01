"""The Core Save running-target probe sees a long-path game from a terminal-less worker.

The backend worker runs with piped stdio and no terminal. The probe must still
identify a running Steam-style install whose path is long and contains spaces
and whose executable name exceeds the kernel's 16-byte process name.
"""

MGT_PLATFORM = "macos"

import os
import select
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

if sys.platform != "darwin":
    raise SystemExit("macOS-only Core Save target probe test")
ROOT = Path(__file__).resolve().parents[1]
PROBE = (
    "import sys\n"
    "sys.path.insert(0, sys.argv[1])\n"
    "from core.target_probe import target_process_running\n"
    "print(target_process_running(sys.argv[2], sys.argv[3]))\n"
)
READY = b"ready\n"
SLEEPER = r"""
#include <unistd.h>

int main(void) {
    const char ready[] = "ready\n";
    if (write(STDOUT_FILENO, ready, sizeof(ready) - 1) != sizeof(ready) - 1) {
        return 1;
    }
    for (;;) {
        pause();
    }
}
"""


def probe(process_name, executable_path_suffix=""):
    """Run the probe the way the worker does: no terminal on any stdio, no COLUMNS."""
    environ = {key: value for key, value in os.environ.items() if key != "COLUMNS"}
    result = subprocess.run(
        [sys.executable, "-c", PROBE, str(ROOT / "Backend"), process_name, executable_path_suffix],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, env=environ, timeout=30,
    )
    assert result.returncode == 0, result.stderr
    return result.stdout.strip()


with tempfile.TemporaryDirectory(prefix="mgt-save-probe-") as temporary:
    name = "Mac Gaming Trainer Probe Target"
    suffix = f"{name}/{name}.app/Contents/MacOS/{name}"
    executable = Path(temporary, "Library/Application Support/Steam/steamapps/common", suffix)
    executable.parent.mkdir(parents=True)
    source = Path(temporary, "target.c")
    source.write_text(SLEEPER, encoding="utf-8")
    subprocess.run(["/usr/bin/xcrun", "clang", str(source), "-o", str(executable)], check=True, timeout=60)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(executable)], check=True, timeout=30)
    assert len(str(executable)) > 120 and len(name.encode()) > 16
    with subprocess.Popen([str(executable)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as target:
        try:
            ready, _, _ = select.select([target.stdout], [], [], 5)
            assert ready and os.read(target.stdout.fileno(), len(READY)) == READY and target.poll() is None, (
                f"synthetic target did not become ready (exit status: {target.poll()})"
            )
            assert probe(name) == "True", "a running long-path target was reported stopped (executable name)"
            assert probe(name, suffix) == "True", "a running long-path target was reported stopped (path suffix)"
        finally:
            target.kill()
            target.wait(timeout=10)
    assert probe(name) == "False", "a stopped target was reported running"

sys.path.insert(0, str(ROOT / "Backend"))
import core.target_probe as target_probe  # noqa: E402

def _mock_ps(comm_stdout, pid_comm_stdout):
    def _run(argv, *_args, **_kwargs):
        if argv == ["/bin/ps", "-axo", "comm="]:
            return subprocess.CompletedProcess(argv, 0, comm_stdout, "")
        if argv == ["/bin/ps", "-axo", "pid=,comm="]:
            return subprocess.CompletedProcess(argv, 0, pid_comm_stdout, "")
        raise AssertionError(f"unexpected argv: {argv}")

    return _run


with patch.object(
    target_probe,
    "bounded_run",
    side_effect=_mock_ps("Contents/MacOS/ProbeGameTargetName\n", "   4321 Contents/MacOS/ProbeGameTargetName\n"),
), patch.object(
    target_probe,
    "process_executable_path",
    return_value="/tmp/Library/Application Support/Steam/steamapps/common/GameDir/Game.app/Contents/MacOS/ProbeGameTargetName",
):
    assert target_probe.target_process_running("ProbeGameTargetName", "GameDir/Game.app/Contents/MacOS/ProbeGameTargetName") is True
    assert target_probe.target_process_running("ProbeGameTargetName", "OtherDir/Game.app/Contents/MacOS/ProbeGameTargetName") is False

with patch.object(
    target_probe,
    "bounded_run",
    side_effect=_mock_ps("ProbeGameTarget\n", "   4322 ProbeGameTarget\n"),
), patch.object(
    target_probe,
    "process_executable_path",
    return_value="/tmp/GameDir/Game.app/Contents/MacOS/ProbeGameTargetExtended",
):
    assert target_probe.target_process_running("ProbeGameTargetExtended", "GameDir/Game.app/Contents/MacOS/ProbeGameTargetExtended") is True

print("core_save_target_probe_macos_ok")
