"""Mount all four actual independently built production packs in one Core.

Not a discovered test yet. The existing pack journey will call this helper
once all four owner cases land; an early invocation fails, never skips.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from build_support_fixture import compile_build_tool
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


def run_stage5_pack_parity() -> None:
    if sys.platform != "darwin":
        raise RuntimeError("Stage 5 mounted pack parity requires macOS")
    inputs = owner_inputs()
    with tempfile.TemporaryDirectory(prefix="mgt-stage5-pack-parity-") as temporary:
        base = Path(temporary)
        artifacts = base / "verified-packs"
        artifacts.mkdir()
        verifier = compile_build_tool(base / "mgt-build-tool")
        build_env = {**os.environ, "MGT_BUILD_ROOT": str(ROOT)}
        fingerprints = {}
        # Build each actual independent Worker and native pack exactly once.
        # Every isolated installation below uses copies of these exact files.
        for game, (module, _) in inputs.items():
            pack = artifacts / f"{game}.pack"
            subprocess.run([str(verifier), "build-pack", "--module-dir", str(module), "--output", str(pack)],
                           cwd=ROOT, env=build_env, check=True)
            fingerprints[game] = hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest()

        fixtures = ROOT / "tests/fixtures/swift"
        executable = base / "MountedPackParity"
        registry = base / "MountedPackParityRegistry.swift"
        registry.write_text(registry_source(inputs))
        # One Core build, even for the four single-pack installations and the
        # combined installation. No legacy SwiftUI game module is compiled.
        build_offline_fixture(
            "stage5_four_pack_mounted_parity",
            modules=[SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)],
            support_flags=("-parse-as-library", "-swift-version", "5"),
            harness_sources=[fixtures / "pack_parity/MountedPackParity.swift", registry, fixtures / "NativeAccessibility.swift",
                             fixtures / "InMemoryDefaults.swift",
                             *(path for _, source in inputs.values() for path in sorted(source.parent.glob("*.swift")))],
            output=executable, swiftc=shutil.which("swiftc"), cwd=ROOT,
        )
        for scope in (*inputs, "all"):
            games = tuple(inputs) if scope == "all" else (scope,)
            scenario = base / scope
            home = scenario / "home"
            home.mkdir(parents=True, mode=0o700)
            installed = home / "Library/Application Support/MacGamingTrainer/Modules"
            installed.mkdir(parents=True)
            env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(scenario)}
            # A legacy source resource path must not repair an incomplete pack.
            for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES"):
                env.pop(key, None)
            for game in games:
                module, source = inputs[game]
                pack = installed / f"{game}.pack"
                shutil.copytree(artifacts / pack.name, pack)
                preparation = source.parent / "prepare.py"
                if preparation.is_file():
                    # An owner prepares actual Save/catalog fixtures in private
                    # HOME and cannot mutate the original staged artifact.
                    owner_hook(preparation, "prepare", home=home, module=module, pack=pack, cwd=scenario, env=env)
                receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
                if receipt["id"] != game or hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest() != fingerprints[game]:
                    raise AssertionError(f"{scope}/{game}: fixture preparation changed actual pack identity")
            # Each launch is separately observable under the existing
            # provisional watchdog; these are not separate CI entrypoints.
            run = launch_fixture([str(executable), str(home), scope], journey=f"native.stage5_pack_parity.{scope}",
                                 provisional=True, environ=env, cwd=scenario, env=env, text=True, capture_output=True)
            print(run.stdout, end="")
            lines = run.stdout.splitlines()
            if run.returncode or f"stage5_pack_parity_scope_ok {scope}" not in lines:
                raise RuntimeError(f"Mounted pack parity failed for {scope} ({run.returncode}):\n{run.stderr}")
            actual = [line.removeprefix("stage5_pack_parity_ok ") for line in lines if line.startswith("stage5_pack_parity_ok ")]
            if actual != list(games):
                raise AssertionError(f"{scope}: expected mounted owner receipts {games}, got {actual}")
            # Same independent Save/data byte oracles in both scenarios.
            for game in games:
                module, source = inputs[game]
                preparation = source.parent / "prepare.py"
                if preparation.is_file():
                    owner_hook(preparation, "verify", home=home, module=module, pack=installed / f"{game}.pack",
                               cwd=scenario, env=env)
        print("stage5_four_pack_parity_ok")


if __name__ == "__main__":
    run_stage5_pack_parity()
