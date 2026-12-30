"""Prove each fresh candidate's actual admission or capability refusal by the shipped Core App."""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import time
import tempfile

from released_pack_compatibility import ReleasePin, download_releases

PIN = Path(__file__).parent / "fixtures/core_compatibility/release.json"


@dataclass(frozen=True)
class ReleasedCore:
    pin: ReleasePin
    capabilities: frozenset[str]


def core_release_profile() -> ReleasedCore:
    raw = json.loads(PIN.read_bytes())
    # The exact defaultCoreCapabilities from the pinned published source,
    # not the candidate Core which may implement additional contracts.
    capabilities = raw.pop("defaultCoreCapabilities")
    pin = ReleasePin(**raw)
    pin.validate()
    if (pin.id != "core" or not isinstance(capabilities, list) or not capabilities
            or not all(isinstance(capability, str) and capability for capability in capabilities)
            or len(set(capabilities)) != len(capabilities)):
        raise ValueError("Released Core pin requires its exact source capability vocabulary")
    return ReleasedCore(pin, frozenset(capabilities))


def stage_released_core(base: Path) -> tuple[Path, ReleasedCore]:
    profile = core_release_profile()
    pin = profile.pin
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
    return executable, profile


def expected_refreshes(pack: Path, manifest: dict) -> set[str]:
    workbench = json.loads((pack / manifest["capabilities"]["workbench"]).read_bytes())
    session = workbench["session"]
    return {action.get("offline", {}).get("command", action["command"])
            for name in ("refresh", "passiveRefresh") if (action := session.get(name)) is not None}


def completed_refresh(game_data: Path, commands: set[str]) -> bool:
    # Release 0.7.0 records actual Host-admitted request outcomes. A fresh
    # fixture HOME means these cannot be retained from a previous invocation.
    # An empty fixture HOME has no installed game, so a Worker whose refresh
    # command intentionally reports `not_installed` alongside detached state
    # (for example Hades II `scan`) still proves live Host/Worker admission
    # unless Core rejected its workbench state.
    settled = False
    for log in game_data.rglob("*.log"):
        for line in log.read_text(encoding="utf-8").splitlines(keepends=True):
            if not line.endswith("\n"):
                continue
            if " HOST Unreadable workbench state: " in line or (
                " HOST Workbench command " in line and line.endswith(" returned no state.\n")
            ):
                raise AssertionError(
                    f"{game_data.name}: released Core rejected candidate workbench state: {line.strip()}"
                )
            if " RequestOutcome " not in line:
                continue
            receipt = json.loads(line.split(" RequestOutcome ", 1)[1])
            if receipt["command"] not in commands:
                continue
            if receipt["outcome"] == "success" or (
                receipt["outcome"] == "error"
                and receipt.get("code") == "not_installed"
                and not receipt.get("earlier_action")
            ):
                settled = True
    return settled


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


@dataclass(frozen=True)
class CandidateAdmission:
    missing_capabilities: tuple[str, ...]

    @property
    def outcome(self) -> str:
        return "requires-new-core" if self.missing_capabilities else "admitted"


def missing_required_capabilities(manifest: dict, core: ReleasedCore) -> tuple[str, ...]:
    # In the actual released validator the first undeclared capability in
    # manifest order determines the exact observable refusal. Retain the
    # entire required-but-missing list for publication decisions.
    return tuple(capability for capability in manifest["requiredCoreCapabilities"]
                 if capability not in core.capabilities)


def classify_candidate_admission(item: str, missing: tuple[str, ...], log: str, *,
                                 has_active_record: bool, live_worker_count: int,
                                 admitted_and_refreshed: bool) -> CandidateAdmission | None:
    marker = f"Game pack {item} refused: "
    refusals = {line.split(marker, 1)[1].strip() for line in log.splitlines(keepends=True)
                if marker in line and line.endswith("\n")}
    expected = f"Core does not support required pack capability: {missing[0]}" if missing else None
    # An unexpected malformed archive/protocol/schema/etc. rejection is not a
    # declared newer-Core requirement, even if that candidate also needs a
    # newer capability. Only the precise known refusal can settle the trial.
    unexpected = refusals - ({expected} if expected else set())
    if unexpected:
        raise AssertionError(f"{item}: unexpected released Core refusal: {sorted(unexpected)}")
    if missing:
        if has_active_record or live_worker_count or admitted_and_refreshed:
            raise AssertionError(f"{item}: released Core unexpectedly activated a missing-capability candidate")
        return CandidateAdmission(missing) if expected in refusals else None
    return CandidateAdmission(()) if admitted_and_refreshed else None


def publish_admission_receipt(candidate_dir: Path, revision: str, core: ReleasedCore,
                              candidates: dict[str, tuple[Path, str]], digests: dict[str, str],
                              outcomes: dict[str, CandidateAdmission]) -> None:
    if set(outcomes) != set(candidates) or set(digests) != set(candidates):
        raise AssertionError("Reverse Core receipt missing a selected candidate outcome")
    if len(revision) != 40 or any(c not in "0123456789abcdef" for c in revision):
        raise AssertionError("Reverse Core receipt requires the exact full source revision")
    rows = {}
    for game, (archive, _) in candidates.items():
        sha = hashlib.sha256(archive.read_bytes()).hexdigest()
        sidecar = archive.with_name(archive.name + ".sha256")
        if sha != digests[game] or sidecar.read_text() != f"{sha}  {archive.name}\n":
            raise AssertionError(f"{game}: candidate bytes/checksum changed during reverse and owner verification")
        result = outcomes[game]
        rows[game] = {"archive": archive.name, "sha256": sha, "outcome": result.outcome,
                      "missingCapabilities": list(result.missing_capabilities)}
    record = {"schemaVersion": 1, "sourceRevision": revision,
              "core": {"tag": core.pin.tag, "revision": core.pin.revision, "sha256": core.pin.sha256},
              "candidates": rows}
    # Publish only after every current-owner journey. A partial/failed run
    # cannot produce a reusable verdict for a release archive.
    with tempfile.NamedTemporaryFile(mode="w", prefix=".reverse-core-admission-", dir=candidate_dir,
                                     delete=False, encoding="utf-8") as temporary:
        staging = Path(temporary.name)
        json.dump(record, temporary, indent=2, sort_keys=True)
        temporary.write("\n")
    try:
        os.replace(staging, candidate_dir / "reverse-core-admission.json")
    finally:
        staging.unlink(missing_ok=True)


def verify_candidate_admission(executable: Path, core: ReleasedCore, scenario: Path, packs: dict[str, Path],
                               fingerprints: dict[str, str]) -> dict[str, CandidateAdmission]:
    """Exercise actual shipped Core admission and exact declared capability refusal."""
    scenario.mkdir()
    scenario = scenario.resolve()
    home = scenario / "home"
    home.mkdir(mode=0o700)
    data = home / "Library/Application Support/MacGamingTrainer"
    modules = data / "Modules"
    modules.mkdir(parents=True)
    records, copies, workers, refreshes, missing = {}, {}, {}, {}, {}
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
        missing[game] = missing_required_capabilities(manifest, core)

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
                outcomes = {}
                activity = output.read_text(encoding="utf-8", errors="replace")
                live = running_workers(workers, process.pid)
                for game, path in records.items():
                    has_record = path.is_file()
                    accepted = False
                    if has_record and not missing[game]:
                        record = json.loads(path.read_bytes())
                        if record["version"] != copies[game].name or record["item"] != packs[game].name:
                            raise AssertionError(f"{game}: released Core selected the wrong candidate identity")
                        if record["onTrial"] is False and len(live[game]) == 1:
                            if hashlib.sha256((copies[game] / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
                                raise AssertionError(f"{game}: released Core activated different Pack bytes")
                            accepted = completed_refresh(data / game, refreshes[game])
                    result = classify_candidate_admission(packs[game].name, missing[game], activity,
                                                         has_active_record=has_record,
                                                         live_worker_count=len(live[game]),
                                                         admitted_and_refreshed=accepted)
                    if result is not None:
                        outcomes[game] = result
                if set(outcomes) == set(packs):
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Released Core failed candidate admission/refusal: {sorted(set(packs) - set(outcomes))}")
                time.sleep(0.2)
            for game, result in outcomes.items():
                if result.outcome == "admitted":
                    print(f"stage5_released_core_accepts_candidate {game}", flush=True)
                else:
                    print(f"stage5_released_core_requires_new_core {game} {','.join(result.missing_capabilities)}", flush=True)
            return outcomes
        except Exception:
            log.flush()
            print(output.read_text(encoding="utf-8", errors="replace")[-4000:], flush=True)
            raise
        finally:
            retire_released_core(process, workers)
