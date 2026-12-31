"""Mount either verified current Pack producers or pinned released Packs.

The producer runs each selected owner's current-source journey and applicable
released-data upgrade. The separate compatibility consumer mounts exactly
the old signed releases with today's Core, using only the shared isolation
journey and the layout checks declared by the pins. It never compiles a
game Worker or its owner test code.
"""
from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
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
from swift_build import ROOT
from swift_build import build_probe

from module_inventory import discover_module_manifests
from released_core_compatibility import publish_admission_receipt, stage_released_core, verify_candidate_admission
from released_pack_compatibility import (
    coinstall_cohorts, download_releases, selected_releases, verify_released_signatures,
)


def owner_inputs(root: Path = ROOT) -> dict[str, tuple[Path, Path]]:
    """The production manifest inventory owns the actual mounted checks."""
    manifests = discover_module_manifests(root)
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
    return "@MainActor enum MountedPackParityRegistry {\n    static let cases: [MountedPackParityCase] = [\n" + ",\n".join(rows) + "\n    ]\n}\n"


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


# Each owner supplies the historical release data and its expected behavior.
# A new module has no upgrade scope until its own first released fixture exists.
RELEASED_DATA_ROOT = Path("Library/Application Support/MacGamingTrainer")


def released_upgrade_inputs(games) -> dict[str, dict]:
    result = {}
    for game in games:
        capture = ROOT / "Modules" / game / "tests/pack_parity/released_v0.6.1.json"
        if capture.is_file():
            result[game] = json.loads(capture.read_bytes())
    return result


def prepare_released_upgrade(home: Path, captures: dict[str, dict]) -> dict[Path, bytes]:
    """Copy old Worker-produced settings, presets and checksummed backups as-is."""
    files = {}
    # The released frontends stored local shortcut overrides in UserDefaults.
    # A representative old plist domain, not the user's real preferences,
    # shows that Core neither applies nor changes them.
    chord = {"keyCode": 7, "modifiers": 256, "keyLabel": "X"}
    old_defaults = {"presentationLanguage": "zh-CN", "unrelated.fixture.key": "retained"}
    for game, capture in captures.items():
        for relative, encoded in capture["files"].items():
            path = Path(relative)
            assert path.is_relative_to(RELEASED_DATA_ROOT / game) and ".." not in path.parts, path
            data = base64.b64decode(encoded, validate=True)
            target = home / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            files[target] = data

        # A different isolated current save makes restore prove actual byte replacement.
        # The old backup itself is not rebuilt or normalized by the current Worker.
        save = home / capture["savePath"]
        assert save.is_relative_to(home) and ".." not in save.parts, save
        save.parent.mkdir(parents=True, exist_ok=True)
        save.write_bytes(b"current synthetic save before upgrade restore")
        old_defaults[f"{game}.shortcut.layoutVersion"] = capture["shortcutLayoutVersion"]
        old_defaults[f"{game}.shortcut.{capture['shortcutSuffix']}"] = chord

    domain = home / "Library/Preferences/com.gao.macgamingtrainer.plist"
    domain.parent.mkdir(parents=True, exist_ok=True)
    files[domain] = plistlib.dumps(old_defaults)
    domain.write_bytes(files[domain])
    (home / "released-upgrade-expectations.json").write_text(json.dumps({
        game: capture["expected"] for game, capture in captures.items()
    }))
    return files


def verify_released_upgrade(home: Path, captures: dict[str, dict], originals: dict[Path, bytes]) -> None:
    for game, capture in captures.items():
        root = home / RELEASED_DATA_ROOT / game
        manifests = [path for path in originals if path.is_relative_to(root / "saves/snapshots") and path.name == "manifest.json"]
        assert len(manifests) == 1, game
        manifest = json.loads(originals[manifests[0]])
        assert len(manifest["files"]) == 1, game
        member = manifest["files"][0]
        backed_up = manifests[0].parent / "files" / member["rootId"] / member["relativePath"]
        expected = originals[backed_up]
        assert hashlib.sha256(expected).hexdigest() == member["sha256"] and len(expected) == member["size"], game
        assert (home / capture["savePath"]).read_bytes() == expected, game
        checkpoints = [
            path for path in (root / "saves/snapshots").glob("*/manifest.json")
            if json.loads(path.read_bytes())["origin"] == "preRestore"
        ]
        assert len(checkpoints) == 1, game
        retained = checkpoints[0].parent / "files" / member["rootId"] / member["relativePath"]
        assert retained.read_bytes() == b"current synthetic save before upgrade restore", game
    for path, data in originals.items():
        # The deliberate load may replace settings. The old preset and backup
        # must remain byte-identical, including the original manifest. So
        # must the old preferences.
        if {"profiles", "snapshots", "Preferences"} & set(path.parts):
            assert path.read_bytes() == data, path


def stage_verified_packs(base: Path, candidates: dict[str, tuple[Path, str]], verifier: Path, *,
                         released_ids: dict[str, str] | None = None) -> tuple[Path, dict[str, str], dict[str, str]]:
    artifacts = base / "verified-packs"
    artifacts.mkdir()
    build_env = {**os.environ, "MGT_BUILD_ROOT": str(ROOT)}
    fingerprints = {}
    # Only inspect and extract accepted bytes. The release consumer must
    # never substitute the current source module for the old sealed Pack.
    for key, (archive, version) in candidates.items():
        game = released_ids[key] if released_ids is not None else key
        extracted = base / (key + "-extracted")
        extracted.mkdir()
        subprocess.run(["ditto", "-x", "-k", str(archive), str(extracted)], check=True)
        pack = extracted / f"{game}.pack"
        if list(extracted.iterdir()) != [pack]:
            raise AssertionError(f"{game}: candidate did not extract one expected pack root")
        receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
        if receipt["id"] != game or receipt["packVersion"] != version:
            raise AssertionError(f"{game}: extracted pack identity differs from its candidate")
        if released_ids is not None:
            verify_released_signatures(pack)
        fingerprints[key] = hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest()
        pack.rename(artifacts / (key + ".pack"))

    return artifacts, fingerprints, build_env


def compile_mounted_harness(base: Path, inputs: dict[str, tuple[Path, Path]]) -> Path:
    fixtures = ROOT / "tests/fixtures/swift"
    executable = base / "MountedPackParity"
    registry = base / "MountedPackParityRegistry.swift"
    registry.write_text(registry_source(inputs))
    # Only producer owner fixtures need the test-only peer constructor.
    # Compatibility mounts production Workers through the untouched Core.
    build_probe(
        "stage5_mounted_pack_parity" if inputs else "stage5_released_pack_compatibility",
        fixture_session=bool(inputs),
        core=True,
        harness_sources=[fixtures / "pack_parity/MountedPackParity.swift", fixtures / "pack_parity/ReleasedDataUpgrade.swift",
                         registry, fixtures / "NativeAccessibility.swift",
                         fixtures / "InMemoryDefaults.swift",
                         *(path for _, source in inputs.values() for path in sorted(source.parent.glob("*.swift")))],
        output=executable, swiftc=shutil.which("swiftc"), cwd=ROOT,
    )
    # The executable has no App bundle. It reads Core's own texts beside itself.
    for language in ("en", "zh-CN"):
        shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", base / f"{language}.lproj")
    return executable


def isolated_install(scenario: Path) -> tuple[Path, Path, dict[str, str]]:
    home = scenario / "home"
    home.mkdir(parents=True, mode=0o700)
    installed = home / "Library/Application Support/MacGamingTrainer/Modules"
    installed.mkdir(parents=True)
    env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scenario)}
    # A legacy source resource path must not repair an incomplete Pack.
    for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES",
                "GH_TOKEN", "GITHUB_TOKEN"):
        env.pop(key, None)
    return home, installed, env


def run_stage5_pack_parity(receipts: Path, candidate_dir: Path, selected: list[str], verifier: Path) -> None:
    if sys.platform != "darwin":
        raise RuntimeError("Stage 5 mounted pack parity requires macOS")
    all_inputs = owner_inputs()
    if not isinstance(selected, list) or not selected or len(selected) != len(set(selected)) or not set(selected) <= all_inputs.keys():
        raise AssertionError(f"Invalid selected production packs: {selected}")
    inputs = {game: source for game, source in all_inputs.items() if game in selected}
    revision = subprocess.check_output(["git", "rev-parse", "--short=8", "HEAD"], cwd=ROOT, text=True).strip()
    candidate_dir = candidate_dir.resolve(strict=True)
    (candidate_dir / "reverse-core-admission.json").unlink(missing_ok=True)
    candidates = verified_candidates(receipts, candidate_dir, inputs, revision)
    full_revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    digests = {game: hashlib.sha256(archive.read_bytes()).hexdigest() for game, (archive, _) in candidates.items()}
    verifier = verifier.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="mgt-stage5-pack-parity-") as temporary:
        base = Path(temporary)
        artifacts, fingerprints, build_env = stage_verified_packs(base, candidates, verifier)
        scopes = (*inputs, "all") if len(inputs) > 1 else tuple(inputs)
        released_captures = released_upgrade_inputs(inputs)
        released_games = tuple(released_captures)
        if released_games:
            scopes = (*scopes, "upgrade")

        def verify_released_core():
            # A current-source Host alone cannot prove an independently shipped
            # Pack works with the Core already installed by users.
            released_core, core_profile = stage_released_core(base)
            reverse_outcomes = verify_candidate_admission(
                released_core, core_profile, base / "released-core-admission",
                {game: artifacts / (game + ".pack") for game in inputs}, fingerprints,
            )
            return core_profile, reverse_outcomes

        def prepare_scope(scope: str) -> tuple[tuple[str, ...], Path, Path, dict[str, str], dict[Path, bytes]]:
            upgrade = scope == "upgrade"
            coinstalled = scope == "all"
            games = released_games if upgrade else tuple(inputs) if coinstalled else (scope,)
            scenario = base / scope
            home, installed, env = isolated_install(scenario)
            originals = prepare_released_upgrade(home, released_captures) if upgrade else {}
            for game in games:
                module, source = inputs[game]
                pack = installed / f"{game}.pack"
                shutil.copytree(artifacts / pack.name, pack)
                preparation = source.parent / "prepare.py"
                if not upgrade and not coinstalled and preparation.is_file():
                    # An owner prepares actual Save/catalog fixtures in private
                    # HOME and cannot mutate the original staged artifact.
                    owner_hook(preparation, "prepare", home=home, module=module, pack=pack, cwd=scenario, env=env)
                receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
                if receipt["id"] != game or hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
                    raise AssertionError(f"{scope}/{game}: fixture preparation changed actual pack identity")
            return games, scenario, home, env, originals

        # Released-Core admission, mounted harness compilation, and per-scope
        # fixture preparation read the verified packs and write disjoint trees.
        with ThreadPoolExecutor(max_workers=3) as pool:
            admission_future = pool.submit(verify_released_core)
            harness_future = pool.submit(compile_mounted_harness, base, inputs)
            prepared_futures = {scope: pool.submit(prepare_scope, scope) for scope in scopes}
            core_profile, reverse_outcomes = admission_future.result()
            executable = harness_future.result()
            prepared = {scope: future.result() for scope, future in prepared_futures.items()}

        def verify_scope(scope: str) -> None:
            upgrade = scope == "upgrade"
            coinstalled = scope == "all"
            games, scenario, home, env, originals = prepared[scope]
            installed = home / "Library/Application Support/MacGamingTrainer/Modules"
            # Each launch is separately observable under the existing
            # provisional watchdog; these are not separate CI entrypoints.
            # Combined isolation needs only pristine HOME and the signed
            # candidates; individual scopes own Save/live-peer byte oracles
            # and bilingual layouts. Upgrade retains its released-data HOME.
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
            marker = ("stage5_released_data_upgrade_ok " if upgrade else
                      "stage5_pack_coinstall_ok " if coinstalled else "stage5_pack_parity_ok ")
            actual = [line.removeprefix(marker) for line in lines if line.startswith(marker)]
            if actual != list(games):
                raise AssertionError(f"{scope}: expected mounted receipts {games}, got {actual}")
            if upgrade:
                verify_released_upgrade(home, released_captures, originals)
                return
            if coinstalled:
                return
            # Every owner's independent Save/data byte oracles run once.
            for game in games:
                module, source = inputs[game]
                preparation = source.parent / "prepare.py"
                if preparation.is_file():
                    owner_hook(preparation, "verify", home=home, module=module, pack=installed / f"{game}.pack",
                               cwd=scenario, env=env)

        # Each offscreen launch owns a separate process, application data,
        # temporary directory and watchdog. Keep foreground UI checks serial.
        # Consume every result before publishing any admission evidence.
        with ThreadPoolExecutor(max_workers=2) as pool:
            for _ in pool.map(verify_scope, scopes):
                pass
        publish_admission_receipt(candidate_dir, full_revision, core_profile, candidates, digests, reverse_outcomes)
        print("stage5_all_pack_parity_ok" if inputs.keys() == all_inputs.keys() else "stage5_selected_pack_parity_ok")


def run_released_pack_compatibility(mode: str, verifier: Path) -> None:
    if sys.platform != "darwin":
        raise RuntimeError("Released Pack compatibility requires macOS")
    pins = selected_releases(mode)
    cohorts = coinstall_cohorts(pins)
    verifier = verifier.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="mgt-released-pack-compatibility-") as temporary:
        base = Path(temporary)
        # No current Module owner assertions or game-specific preparation are
        # compiled. The actual old Worker/manifest drive the generic journey.
        with ThreadPoolExecutor(max_workers=2) as pool:
            harness_future = pool.submit(compile_mounted_harness, base, {})
            downloads = download_releases(pins, base)
            candidates = {pin.tag: (downloads[pin.tag], pin.version) for pin in pins}
            released_ids = {pin.tag: pin.id for pin in pins}
            for pin in pins:
                print(f"Verified published Pack {pin.id} {pin.version} {pin.revision} {pin.sha256}", flush=True)
            artifacts, fingerprints, build_env = stage_verified_packs(base, candidates, verifier, released_ids=released_ids)
            executable = harness_future.result()
        # Representative Core verification proves the shared contract.
        # Broad compatibility also checks the historical data upgrade on
        # published Workers, using the existing byte-exact captures, not
        # current game owner assertions or a newly compiled game Worker.
        released_captures = released_upgrade_inputs(dict.fromkeys(released_ids.values())) if mode == "all" else {}
        upgraded = set()
        # A peer can occur in multiple cohorts. Check each pinned layout
        # once, in the normal installation of that exact release.
        pending_layouts = {pin.tag: pin.fourColumnSectionEn760 for pin in pins if pin.fourColumnSectionEn760}
        plan = []
        for index, cohort in enumerate(cohorts):
            layouts = {pin.id: pending_layouts.pop(pin.tag) for pin in cohort if pin.tag in pending_layouts}
            plan.append((index, "compatibility", cohort, layouts))
            if released_captures:
                # Historical migration is a Core/data behavior. Exercise
                # each game's recorded historical capture once, not again
                # for every overlapping peer or supported release version.
                upgrade_pins = tuple(pin for pin in cohort if pin.id in released_captures and pin.id not in upgraded)
                if upgrade_pins:
                    upgraded.update(pin.id for pin in upgrade_pins)
                    plan.append((index, "compatibility-upgrade", upgrade_pins, {}))
        if pending_layouts:
            raise AssertionError(f"Unverified released layouts: {pending_layouts}")

        def verify_released_scope(item) -> None:
            index, scope, use_pins, layouts = item
            games = [pin.id for pin in use_pins]
            upgrade = scope == "compatibility-upgrade"
            scenario = base / f"{scope}-{index}"
            home, installed, env = isolated_install(scenario)
            captures = {game: released_captures[game] for game in games} if upgrade else {}
            originals = prepare_released_upgrade(home, captures) if upgrade else {}
            for pin in use_pins:
                game = pin.id
                pack = installed / f"{game}.pack"
                shutil.copytree(artifacts / (pin.tag + ".pack"), pack)
                receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
                if (receipt["id"] != game or receipt["packVersion"] != pin.version or
                        hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest() != fingerprints[pin.tag]):
                    raise AssertionError(f"{game}: copied compatibility Pack identity differs from release")
            phase = scenario / "phase"
            env["MGT_FIXTURE_PHASE_FILE"] = str(phase)
            completion = "stage5_released_pack_upgrade_scope_ok" if upgrade else "stage5_released_pack_compatibility_scope_ok"
            journey = "native.stage5_released_pack_upgrade" if upgrade else "native.stage5_released_pack_compatibility"
            options = [] if upgrade else [json.dumps(layouts)]
            run = launch_fixture([str(executable), str(home), scope, *options, *games],
                                 journey=journey, provisional=True, budgets={journey: 300.0},
                                 native_completion=completion, phase_file=phase, environ=env, cwd=scenario,
                                 env=env, text=True, capture_output=True)
            print(run.stdout, end="")
            lines = run.stdout.splitlines()
            if run.returncode or completion not in lines:
                raise RuntimeError(f"Released Pack {scope} failed for {games} ({run.returncode}):\n{run.stderr}")
            marker = "stage5_released_data_upgrade_ok " if upgrade else "stage5_released_pack_compatible "
            actual = [line.removeprefix(marker) for line in lines if line.startswith(marker)]
            if actual != games:
                raise AssertionError(f"Expected released Pack {scope} receipts {games}, got {actual}")
            if upgrade:
                verify_released_upgrade(home, captures, originals)
            else:
                marker = "stage5_released_four_columns_en_760 "
                checked = [line.removeprefix(marker) for line in lines if line.startswith(marker)]
                if checked != list(layouts):
                    raise AssertionError(f"Expected released layouts {layouts}, got {checked}")

        with ThreadPoolExecutor(max_workers=2) as pool:
            for _ in pool.map(verify_released_scope, plan):
                pass
        print("stage5_released_pack_compatibility_ok")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Pack parity requires Python assertions. Unset PYTHONOPTIMIZE and omit -O or -OO.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipts", type=Path)
    parser.add_argument("--candidate-dir", type=Path)
    parser.add_argument("--selected", type=json.loads)
    parser.add_argument("--compatibility", choices=("representative", "all"))
    parser.add_argument("--verifier", type=Path, required=True)
    args = parser.parse_args()
    if args.compatibility:
        if any(value is not None for value in (args.receipts, args.candidate_dir, args.selected)):
            parser.error("Released Pack compatibility does not consume current producer candidates")
        run_released_pack_compatibility(args.compatibility, args.verifier)
    else:
        if any(value is None for value in (args.receipts, args.candidate_dir, args.selected)):
            parser.error("Producer verification requires --receipts, --candidate-dir and --selected")
        run_stage5_pack_parity(args.receipts, args.candidate_dir, args.selected, args.verifier)
