"""Mount the already-built signed pack candidates, compiling one test Core.

Not a discovered test: the existing pack-candidate job runs this only after
all production modules have migrated. Full scope exercises four separate
installations and then all together. A selected-pack run reuses that candidate.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from macos_fixture_policy import launch_fixture
from swift_fixture_layout import ROOT, SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture

from module_inventory import discover_module_manifests


def owner_inputs(root: Path = ROOT) -> dict[str, tuple[Path, Path]]:
    """The production manifest inventory owns the actual mounted checks."""
    manifests = discover_module_manifests(root)
    if len(manifests) < 4:
        raise RuntimeError(f"Stage 5 requires at least the four production packs, found {len(manifests)}")
    inputs = {}
    types = set()
    for game, declaration in manifests.items():
        module = declaration.parent
        manifest = json.loads(declaration.read_bytes())
        if not manifest.get("hostCapabilities", {}).get("workbench"):
            raise RuntimeError(f"{game} has no independently declared workbench")
        owners = list((module / "tests" / "pack_parity").glob("*PackParity.swift"))
        if len(owners) != 1 or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*PackParity", owners[0].stem):
            raise RuntimeError(f"{game} requires one mounted parity owner: {owners}")
        fixture = owners[0]
        if fixture.stem in types:
            raise RuntimeError(f"Multiple modules declared mounted fixture {fixture.stem}")
        types.add(fixture.stem)
        inputs[game] = (module, fixture)
    return inputs


def registry_source(inputs: dict[str, tuple[Path, Path]]) -> str:
    """Only the test executable links owner assertions; Core has no game names."""
    rows = [f"        MountedPackParityCase({json.dumps(game)}, owner: {fixture.stem}.self)"
            for game, (_, fixture) in inputs.items()]
    return "@MainActor enum MountedPackParityRegistry {\n    static let cases = [\n" + ",\n".join(rows) + "\n    ]\n}\n"


def owner_hook(script: Path, hook: str, *, home: Path, module: Path, pack: Path, cwd: Path, env: dict[str, str]) -> None:
    subprocess.run([sys.executable, "-c", """
from pathlib import Path
import runpy, sys
script, home, module, pack = map(Path, sys.argv[1:5])
hook = sys.argv[5]
sys.path.insert(0, str(script.parent))
sys.path.insert(0, str(module / 'tests'))
sys.path.insert(0, str(module.parents[1] / 'tests'))
sys.path.insert(0, str(module.parents[1]))
owner = runpy.run_path(str(script))
if hook == 'prepare' or hook in owner:
    owner[hook](home=home, module=module, pack=pack)
""", str(script), str(home), str(module), str(pack), hook], cwd=cwd, env=env, check=True)


def verified_candidates(receipts: Path, candidate_dir: Path, inputs: dict[str, tuple[Path, Path]],
                        revision: str) -> dict[str, tuple[Path, str]]:
    """Bind the planned selection to the exact ZIPs verified by the build step."""
    result = {}
    candidate_dir = candidate_dir.resolve(strict=True)
    for line in receipts.read_text().splitlines():
        prefix = "MGT_ARTIFACT_RESULT "
        if not line.startswith(prefix):
            raise AssertionError("Expected one build step receipt per planned pack")
        receipt = json.loads(line.removeprefix(prefix))
        game = receipt["id"]
        if game not in inputs or game in result:
            raise AssertionError(f"Unexpected or duplicate pack candidate: {game}")
        module, _ = inputs[game]
        version = json.loads((module / "module.json").read_bytes())["packVersion"]
        archive = Path(receipt["archive"])
        if (receipt["kind"], receipt["verification"], receipt["version"], receipt["revision"], receipt["build"]) != (
                "pack", "local-macos", version, revision, ""):
            raise AssertionError(f"{game}: release candidate receipt identity differs")
        if archive.resolve(strict=True).parent != candidate_dir or archive.is_symlink():
            raise AssertionError(f"{game}: candidate is outside the build output: {archive}")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        sidecar = archive.with_name(archive.name + ".sha256")
        if (digest != receipt["sha256"] or archive.stat().st_size != receipt["bytes"] or
                sidecar.read_text() != f"{digest}  {archive.name}\n"):
            raise AssertionError(f"{game}: candidate bytes/checksum changed after verification")
        result[game] = (archive, version)
    if result.keys() != inputs.keys():
        raise AssertionError(f"Missing planned pack candidates: {inputs.keys() - result.keys()}")
    return result


# These are the four games shipped together in the last built-in release.
# New packs are not required to understand data that never belonged to them.
RELEASED_DATA_ROOT = Path("Library/Application Support/MacGamingTrainer")
RELEASED_SAVE_PATHS = {
    "hades": "Library/Application Support/Supergiant Games/Hades/Profile1.sav",
    "hades2": "Library/Application Support/Supergiant Games/Hades II/Profile1.sav",
    "deadcells": "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat",
    "dave_the_diver": "Library/Application Support/com.nexon.dave/SteamSData/90001/GameSave_00_GD.sav",
}


def prepare_released_upgrade(home: Path, games: tuple[str, ...]) -> dict[Path, bytes]:
    """Copy old Worker-produced settings, presets and checksummed backups as-is."""
    capture = ROOT / "tests/fixtures/swift/pack_parity/released_v0.6.1.json"
    frozen = json.loads(capture.read_bytes())
    files = {}
    for relative, encoded in frozen["files"].items():
        path = Path(relative)
        if path.relative_to(RELEASED_DATA_ROOT).parts[0] not in games:
            continue
        data = base64.b64decode(encoded, validate=True)
        target = home / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        files[target] = data

    # A different isolated current save makes restore prove actual byte replacement.
    # The old backup itself is not rebuilt or normalized by the current Worker.
    for game in games:
        save = home / RELEASED_SAVE_PATHS[game]
        save.parent.mkdir(parents=True, exist_ok=True)
        save.write_bytes(b"current synthetic save before upgrade restore")

    # The released frontends stored local shortcut overrides in UserDefaults;
    # copy a representative old plist domain, not the user's real preferences.
    chord = {"keyCode": 7, "modifiers": 256, "keyLabel": "X"}
    old_defaults = {"presentationLanguage": "zh-CN", "unrelated.fixture.key": "retained"}
    for game, (version, suffix) in {
        "hades": (6, "infiniteHealth"),
        "hades2": (9, "action.invincibility"),
        "deadcells": (1, "infiniteHealth"),
        "dave_the_diver": (1, "oxygen"),
    }.items():
        if game in games:
            old_defaults[f"{game}.shortcut.layoutVersion"] = version
            old_defaults[f"{game}.shortcut.{suffix}"] = chord
    domain = home / "Library/Preferences/com.gao.macgamingtrainer.plist"
    domain.parent.mkdir(parents=True, exist_ok=True)
    domain.write_bytes(plistlib.dumps(old_defaults))
    return files


def verify_released_upgrade(home: Path, games: tuple[str, ...], originals: dict[Path, bytes]) -> None:
    for game in games:
        root = home / RELEASED_DATA_ROOT / game
        manifests = [path for path in originals if path.is_relative_to(root / "saves/snapshots") and path.name == "manifest.json"]
        assert len(manifests) == 1, game
        manifest = json.loads(originals[manifests[0]])
        assert len(manifest["files"]) == 1, game
        member = manifest["files"][0]
        backed_up = manifests[0].parent / "files" / member["rootId"] / member["relativePath"]
        expected = originals[backed_up]
        assert hashlib.sha256(expected).hexdigest() == member["sha256"] and len(expected) == member["size"], game
        assert (home / RELEASED_SAVE_PATHS[game]).read_bytes() == expected, game
        checkpoints = [
            path for path in (root / "saves/snapshots").glob("*/manifest.json")
            if json.loads(path.read_bytes())["origin"] == "preRestore"
        ]
        assert len(checkpoints) == 1, game
        retained = checkpoints[0].parent / "files" / member["rootId"] / member["relativePath"]
        assert retained.read_bytes() == b"current synthetic save before upgrade restore", game
    for path, data in originals.items():
        # The deliberate load may replace settings. The old preset and backup
        # must remain byte-identical, including the original manifest.
        if "profiles" in path.parts or "snapshots" in path.parts:
            assert path.read_bytes() == data, path


def run_stage5_pack_parity(receipts: Path, candidate_dir: Path, selected: list[str], verifier: Path) -> None:
    if sys.platform != "darwin":
        raise RuntimeError("Stage 5 mounted pack parity requires macOS")
    all_inputs = owner_inputs()
    if not isinstance(selected, list) or not selected or len(selected) != len(set(selected)) or not set(selected) <= all_inputs.keys():
        raise AssertionError(f"Invalid selected production packs: {selected}")
    inputs = {game: source for game, source in all_inputs.items() if game in selected}
    revision = subprocess.check_output(["git", "rev-parse", "--short=8", "HEAD"], cwd=ROOT, text=True).strip()
    candidates = verified_candidates(receipts, candidate_dir, inputs, revision)
    verifier = verifier.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="mgt-stage5-pack-parity-") as temporary:
        base = Path(temporary)
        artifacts = base / "verified-packs"
        artifacts.mkdir()
        build_env = {**os.environ, "MGT_BUILD_ROOT": str(ROOT)}
        fingerprints = {}
        # Never compile a Worker here. These are the exact signed candidate
        # archives whose build/probe/extraction already ran in this CI step.
        for game, (archive, version) in candidates.items():
            extracted = base / (game + "-extracted")
            extracted.mkdir()
            subprocess.run(["ditto", "-x", "-k", str(archive), str(extracted)], check=True)
            pack = extracted / f"{game}.pack"
            if list(extracted.iterdir()) != [pack]:
                raise AssertionError(f"{game}: candidate did not extract one expected pack root")
            receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
            if receipt["id"] != game or receipt["packVersion"] != version:
                raise AssertionError(f"{game}: extracted pack identity differs from its candidate")
            fingerprints[game] = hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest()
            pack.rename(artifacts / pack.name)

        fixtures = ROOT / "tests/fixtures/swift"
        executable = base / "MountedPackParity"
        registry = base / "MountedPackParityRegistry.swift"
        registry.write_text(registry_source(inputs))
        # One Core build, even for the four single-pack installations and the
        # combined installation. No legacy SwiftUI game module is compiled.
        # Append a test-only transport constructor in the same Swift file as
        # the private initializer. The real mounted sessions are unchanged.
        session_source = ROOT / "Sources/Core/Runtime/TrainerBackendSession.swift"
        session_fixture = base / session_source.name
        session_fixture.write_text(session_source.read_text() + "\n" +
                                   (fixtures / "pack_parity/FixturePackSession.swift").read_text())
        build_offline_fixture(
            "stage5_four_pack_mounted_parity", patched={session_source: session_fixture},
            modules=[SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)],
            support_flags=("-parse-as-library", "-swift-version", "5"),
            harness_sources=[fixtures / "pack_parity/MountedPackParity.swift", fixtures / "pack_parity/ReleasedDataUpgrade.swift",
                             registry, fixtures / "NativeAccessibility.swift",
                             fixtures / "InMemoryDefaults.swift", ROOT / "Sources/ProductMigrations.swift",
                             *(path for _, source in inputs.values() for path in sorted(source.parent.glob("*.swift")))],
            output=executable, swiftc=shutil.which("swiftc"), cwd=ROOT,
        )
        # The executable has no App bundle. It reads Core's own texts beside itself.
        for language in ("en", "zh-CN"):
            shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", base / f"{language}.lproj")
        scopes = (*inputs, "all") if inputs.keys() == all_inputs.keys() else tuple(inputs)
        released_games = tuple(game for game in inputs if game in RELEASED_SAVE_PATHS)
        if released_games:
            scopes = (*scopes, "upgrade")
        for scope in scopes:
            upgrade = scope == "upgrade"
            games = released_games if upgrade else tuple(inputs) if scope == "all" else (scope,)
            scenario = base / scope
            home = scenario / "home"
            home.mkdir(parents=True, mode=0o700)
            installed = home / "Library/Application Support/MacGamingTrainer/Modules"
            installed.mkdir(parents=True)
            env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scenario)}
            # A legacy source resource path must not repair an incomplete pack.
            for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES"):
                env.pop(key, None)
            originals = prepare_released_upgrade(home, games) if upgrade else {}
            for game in games:
                module, source = inputs[game]
                pack = installed / f"{game}.pack"
                shutil.copytree(artifacts / pack.name, pack)
                preparation = source.parent / "prepare.py"
                if not upgrade and preparation.is_file():
                    # An owner prepares actual Save/catalog fixtures in private
                    # HOME and cannot mutate the original staged artifact.
                    owner_hook(preparation, "prepare", home=home, module=module, pack=pack, cwd=scenario, env=env)
                receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
                if receipt["id"] != game or hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
                    raise AssertionError(f"{scope}/{game}: fixture preparation changed actual pack identity")
            # Each launch is separately observable under the existing
            # provisional watchdog; these are not separate CI entrypoints.
            # The combined scope repeats every owner's journey in one process.
            # Each open page slows the next: 141-163 s locally, where the hosted Mac
            # takes up to twice as long for one game alone. The release upgrade
            # phase uses a separate HOME but the very same Core executable,
            # so keep the same budget for all four mounted upgrade pages.
            completion = f"stage5_pack_parity_scope_ok_{scope}"
            phase = scenario / "phase"
            env["MGT_FIXTURE_PHASE_FILE"] = str(phase)
            run = launch_fixture([str(executable), str(home), scope], journey=f"native.stage5_pack_parity.{scope}",
                                 provisional=True, budgets={"native.stage5_pack_parity.all": 300.0,
                                                            "native.stage5_pack_parity.upgrade": 300.0},
                                 native_completion=completion, phase_file=phase, environ=env, cwd=scenario,
                                 env=env, text=True, capture_output=True)
            print(run.stdout, end="")
            lines = run.stdout.splitlines()
            if run.returncode or completion not in lines:
                raise RuntimeError(f"Mounted pack parity failed for {scope} ({run.returncode}):\n{run.stderr}")
            marker = "stage5_released_data_upgrade_ok " if upgrade else "stage5_pack_parity_ok "
            actual = [line.removeprefix(marker) for line in lines if line.startswith(marker)]
            if actual != list(games):
                raise AssertionError(f"{scope}: expected mounted owner receipts {games}, got {actual}")
            if upgrade:
                verify_released_upgrade(home, games, originals)
                continue
            # Same independent Save/data byte oracles in both scenarios.
            for game in games:
                module, source = inputs[game]
                preparation = source.parent / "prepare.py"
                if preparation.is_file():
                    owner_hook(preparation, "verify", home=home, module=module, pack=installed / f"{game}.pack",
                               cwd=scenario, env=env)
        print("stage5_four_pack_parity_ok" if inputs.keys() == all_inputs.keys() else "stage5_selected_pack_parity_ok")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipts", type=Path, required=True)
    parser.add_argument("--candidate-dir", type=Path, required=True)
    parser.add_argument("--selected", type=json.loads, required=True)
    parser.add_argument("--verifier", type=Path, required=True)
    args = parser.parse_args()
    run_stage5_pack_parity(args.receipts, args.candidate_dir, args.selected, args.verifier)
