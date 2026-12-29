"""A fresh candidate Pack must also be admitted by the shipped Core App."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import time

from released_pack_compatibility import ReleasePin, download_releases

PIN = Path(__file__).parent / "fixtures/core_compatibility/release.json"


def core_release_pin() -> ReleasePin:
    pin = ReleasePin(**json.loads(PIN.read_bytes()))
    pin.validate()
    if pin.id != "core":
        raise ValueError("Released consumer pin must identify Core")
    return pin


def stage_released_core(base: Path) -> Path:
    pin = core_release_pin()
    archive = download_releases((pin,), base)[pin.tag]
    extracted = base / "released-core"
    extracted.mkdir()
    subprocess.run(["ditto", "-x", "-k", str(archive), str(extracted)], check=True)
    apps = list(extracted.iterdir())
    if len(apps) != 1 or not apps[0].is_dir() or apps[0].suffix != ".app":
        raise AssertionError("Published Core ZIP must contain exactly one App")
    app = apps[0]
    subprocess.run(["codesign", "--verify", "--deep", "--strict", "--all-architectures", str(app)], check=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    expected_identity = {"moduleIDs": [], "origin": "ci", "productSelection": "core-only",
                         "sourceRevision": pin.revision, "sourceState": "clean"}
    if (info["CFBundleShortVersionString"] != pin.version or info["CFBundleVersion"] != pin.build
            or info["MGTBuildIdentity"] != expected_identity):
        raise AssertionError("Published Core App identity differs from the pinned source/build")
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    if not executable.is_file() or not os.access(executable, os.X_OK):
        raise AssertionError("Published Core App has no executable")
    print(f"Verified published Core {pin.version} b{pin.build} {pin.revision} {pin.sha256}", flush=True)
    return executable


def expected_refreshes(pack: Path, manifest: dict) -> set[str]:
    workbench = json.loads((pack / manifest["capabilities"]["workbench"]).read_bytes())
    session = workbench["session"]
    return {action.get("offline", {}).get("command", action["command"])
            for name in ("refresh", "passiveRefresh") if (action := session.get(name)) is not None}


def completed_refresh(game_data: Path, commands: set[str]) -> bool:
    # Release 0.7.0 records actual Host-admitted request outcomes. A fresh
    # fixture HOME means these cannot be retained from a previous invocation.
    for log in game_data.rglob("*.log"):
        for line in log.read_text(encoding="utf-8").splitlines(keepends=True):
            if " RequestOutcome " not in line or not line.endswith("\n"):
                continue
            receipt = json.loads(line.split(" RequestOutcome ", 1)[1])
            if receipt["command"] in commands and receipt["outcome"] == "success":
                return True
    return False


def is_worker_command(command: str, worker: Path) -> bool:
    # ps displays argv as text, so splitting at whitespace would lose the
    # legitimate "Application Support" path component. The known executable
    # suffix ends argv[0]. Resolve both spellings (/var and /private/var on
    # macOS) to the same actual fixture copy, not merely the Worker basename.
    suffix = "/" + worker.parent.name + "/" + worker.name
    prefix, found, remainder = command.partition(suffix)
    if not found or (remainder and not remainder.startswith(" ")):
        return False
    executable = Path(prefix + suffix)
    return executable.is_absolute() and executable.resolve() == worker.resolve()


def running_workers(paths: dict[str, Path], host_pid: int | None = None) -> dict[str, list[int]]:
    processes = subprocess.check_output(["ps", "-axww", "-o", "pid=", "-o", "ppid=", "-o", "command="], text=True)
    result: dict[str, list[int]] = {game: [] for game in paths}
    for row in processes.splitlines():
        fields = row.strip().split(maxsplit=2)
        if len(fields) != 3:
            continue
        pid, parent, command = fields
        if host_pid is not None and int(parent) != host_pid:
            continue
        for game, worker in paths.items():
            if is_worker_command(command, worker):
                result[game].append(int(pid))
    return result


def retire_released_core(process: subprocess.Popen, paths: dict[str, Path]) -> None:
    # Retire only this exact launched product and the workers whose executable
    # paths belong to the disposable fixture's immutable active-copy folders.
    # Never signal an existing App by bundle/name. Workers normally exit when
    # their own Host's pipes close, including after a failed admission.
    if process.poll() is None:
        process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if not any(running_workers(paths).values()):
            return
        time.sleep(0.1)
    for pids in running_workers(paths).values():
        for pid in pids:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass  # The exact fixture Worker retired after the process snapshot.
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        if not any(running_workers(paths).values()):
            return
        time.sleep(0.1)
    raise RuntimeError("Released Core fixture left a Worker running")


def verify_candidate_admission(executable: Path, scenario: Path, packs: dict[str, Path],
                               fingerprints: dict[str, str]) -> None:
    """Mount the exact current producers with the actual shipped Core binary."""
    scenario.mkdir()
    scenario = scenario.resolve()
    home = scenario / "home"
    home.mkdir(mode=0o700)
    data = home / "Library/Application Support/MacGamingTrainer"
    modules = data / "Modules"
    modules.mkdir(parents=True)
    records, copies, workers, refreshes = {}, {}, {}, {}
    for game, pack in packs.items():
        destination = modules / pack.name
        shutil.copytree(pack, destination)
        manifest = json.loads((destination / "pack.json").read_bytes())
        if hashlib.sha256((destination / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
            raise AssertionError(f"{game}: candidate changed before shipped Core admission")
        parent = modules / ".active" / game
        name = manifest["packVersion"] + "-" + fingerprints[game][:16]
        records[game] = parent / "active.json"
        copies[game] = parent / name
        workers[game] = copies[game] / manifest["worker"]["path"]
        refreshes[game] = expected_refreshes(destination, manifest)

    env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scenario)}
    for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES",
                "GH_TOKEN", "GITHUB_TOKEN"):
        env.pop(key, None)
    output = scenario / "released-core.log"
    with output.open("wb") as log:
        process = subprocess.Popen([str(executable.resolve())], cwd=scenario, env=env,
                                   stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 60
            while True:
                if process.poll() is not None:
                    raise RuntimeError(f"Released Core exited before candidate admission: {process.returncode}")
                admitted = set()
                live = running_workers(workers, process.pid)
                for game, path in records.items():
                    if not path.is_file():
                        continue
                    record = json.loads(path.read_bytes())
                    if record["version"] != copies[game].name or record["item"] != packs[game].name:
                        raise AssertionError(f"{game}: released Core selected the wrong candidate identity")
                    if record["onTrial"] is not False or len(live[game]) != 1:
                        continue
                    if hashlib.sha256((copies[game] / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
                        raise AssertionError(f"{game}: released Core activated different Pack bytes")
                    if completed_refresh(data / game, refreshes[game]):
                        admitted.add(game)
                if admitted == set(packs):
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Released Core failed candidate admission/refresh: {sorted(set(packs) - admitted)}")
                time.sleep(0.2)
            for game in packs:
                print(f"stage5_released_core_accepts_candidate {game}", flush=True)
        except Exception:
            log.flush()
            print(output.read_text(encoding="utf-8", errors="replace")[-4000:], flush=True)
            raise
        finally:
            retire_released_core(process, workers)
