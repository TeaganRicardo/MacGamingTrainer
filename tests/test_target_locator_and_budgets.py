"""Verify Core locate_target identity rules and bounded_run timeout enforcement."""

import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.target_probe import (  # noqa: E402
    AmbiguousTargetError,
    BoundedCommandTimeoutError,
    LocatedTarget,
    bounded_run,
    locate_target,
)

# 1. bounded_run enforces positive budget and maps TimeoutExpired to BoundedCommandTimeoutError.
for bad_budget in (0, -1, False, True, float("nan"), float("inf"), float("-inf")):
    try:
        bounded_run([sys.executable, "-c", "pass"], bad_budget)
    except ValueError:
        pass
    else:
        raise AssertionError(f"bounded_run accepted invalid budget {bad_budget!r}")

try:
    bounded_run([sys.executable, "-c", "import time; time.sleep(10)"], 0.05)
except BoundedCommandTimeoutError as error:
    assert error.budget == 0.05 and "超时" in str(error)
else:
    raise AssertionError("bounded_run allowed child to exceed budget")


# 2. locate_target follows Host identity rules (bundle ID or executable suffix) + proc_pidpath.
SAMPLE_MANIFEST = SimpleNamespace(
    process_name="Sample Game",
    bundle_identifier="com.example.macos.samplegame",
    executable_path_suffix="",
)

with tempfile.TemporaryDirectory(prefix="mgt-core-locate-") as tmp:
    root = Path(tmp)
    good_bundle = root / "External/Sample Game.app"
    good_exe = good_bundle / "Contents/MacOS/Sample Game"
    good_exe.parent.mkdir(parents=True)
    good_exe.write_bytes(b"real")
    (good_bundle / "Contents/Info.plist").write_text(
        "<plist><dict>"
        "<key>CFBundleIdentifier</key><string>com.example.macos.samplegame</string>"
        "<key>CFBundleExecutable</key><string>Sample Game</string>"
        "</dict></plist>",
        encoding="utf-8",
    )
    bad_bundle = root / "Imposter/Sample Game.app"
    bad_exe = bad_bundle / "Contents/MacOS/Sample Game"
    bad_exe.parent.mkdir(parents=True)
    bad_exe.write_bytes(b"imposter")
    (bad_bundle / "Contents/Info.plist").write_text(
        "<plist><dict><key>CFBundleIdentifier</key><string>com.example.imposter</string></dict></plist>",
        encoding="utf-8",
    )
    bare_exe = root / "Bare/Sample Game"
    bare_exe.parent.mkdir(parents=True)
    bare_exe.write_bytes(b"bare")

    probes = {101: str(bare_exe), 102: str(bad_exe), 103: str(good_exe)}
    ps_table = "101 Sample Game\n102 Sample Game\n103 Sample Game\n"
    with patch("core.target_probe.subprocess.run", return_value=SimpleNamespace(returncode=0, stdout=ps_table, stderr="")):
        found = locate_target(SAMPLE_MANIFEST, executable_probe=probes.get)
    assert found == LocatedTarget(103, good_exe.resolve(), good_bundle.resolve()), found
    pid, exe_path, bundle_path = found
    assert (pid, exe_path, bundle_path) == (103, good_exe.resolve(), good_bundle.resolve())

    long_manifest = SimpleNamespace(
        process_name="VeryLongGameBinaryName",
        bundle_identifier="",
        executable_path_suffix="VeryLong/VeryLongGameBinaryName",
    )
    long_exe = root / "Library/VeryLong/VeryLongGameBinaryName"
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="201 VeryLongGameBin\n", stderr=""),
    ):
        long_found = locate_target(long_manifest, executable_probe=lambda pid: str(long_exe) if pid == 201 else None)
    assert long_found == LocatedTarget(201, long_exe.resolve(), None), long_found

    absolute_manifest = SimpleNamespace(
        process_name="Sample Game",
        bundle_identifier="com.example.macos.samplegame",
        executable_path_suffix=good_exe.relative_to(root).as_posix(),
    )
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout=f"202 {good_exe}\n", stderr=""),
    ):
        absolute_found = locate_target(absolute_manifest, executable_probe=lambda _pid: None)
    assert absolute_found == LocatedTarget(202, good_exe.resolve(), good_bundle.resolve()), absolute_found

    relative_manifest = SimpleNamespace(
        process_name="Sample Game",
        bundle_identifier="",
        executable_path_suffix="RelativeGame.app/Contents/MacOS/Sample Game",
    )
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(
            returncode=0, stdout="./RelativeGame.app/Contents/MacOS/Sample Game\n", stderr=""
        ),
    ):
        assert locate_target(relative_manifest, executable_probe=lambda _pid: None) is None

    both_manifest = SimpleNamespace(
        process_name="Sample Game",
        bundle_identifier="com.example.macos.samplegame",
        executable_path_suffix="Imposter/Sample Game.app/Contents/MacOS/Sample Game",
    )
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="102 Sample Game\n", stderr=""),
    ):
        assert locate_target(both_manifest, executable_probe=lambda pid: str(bad_exe) if pid == 102 else None) is None

    malformed_bundle = root / "Malformed/Sample Game.app"
    malformed_exe = malformed_bundle / "Contents/MacOS/Sample Game"
    malformed_exe.parent.mkdir(parents=True)
    malformed_exe.write_bytes(b"malformed")
    (malformed_bundle / "Contents/Info.plist").write_text("<plist><dict>", encoding="utf-8")
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="105 Sample Game\n", stderr=""),
    ):
        assert locate_target(SAMPLE_MANIFEST, executable_probe=lambda _pid: str(malformed_exe)) is None
    (malformed_bundle / "Contents/Info.plist").write_text(
        "<plist><dict><key>CFBundleIdentifier</key><date>bad</date></dict></plist>", encoding="utf-8"
    )
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="105 Sample Game\n", stderr=""),
    ):
        assert locate_target(SAMPLE_MANIFEST, executable_probe=lambda _pid: str(malformed_exe)) is None

    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="103 Sample Game\n104 Sample Game\n", stderr=""),
    ):
        try:
            locate_target(SAMPLE_MANIFEST, executable_probe=lambda _pid: str(good_exe))
        except AmbiguousTargetError:
            pass
        else:
            raise AssertionError("multiple identical matches did not raise AmbiguousTargetError")

print("target_locator_and_budgets_ok")
