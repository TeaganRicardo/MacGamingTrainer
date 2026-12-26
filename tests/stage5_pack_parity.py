"""Mount all four actual independently built production packs in one Core.

Not a discovered test yet. The existing pack journey will call this helper
once all four owner cases land; an early invocation fails, never skips.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from build_support_fixture import compile_build_tool
from macos_fixture_policy import launch_fixture
from swift_fixture_layout import ROOT, SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture

OWNERS = {
    "hades": "HadesPackParity.swift",
    "hades2": "Hades2PackParity.swift",
    "deadcells": "DeadCellsPackParity.swift",
    "dave_the_diver": "DavePackParity.swift",
}


def owner_inputs(root: Path = ROOT) -> dict[str, tuple[Path, Path]]:
    """Explicit acceptance set; no missing owner can be omitted from success."""
    inputs = {}
    for game, name in OWNERS.items():
        module = root / "Modules" / game
        manifest = json.loads((module / "module.json").read_bytes())
        if manifest["id"] != game or not manifest.get("hostCapabilities", {}).get("workbench"):
            raise RuntimeError(f"{game} has no independently declared workbench")
        fixture = module / "tests" / "pack_parity" / name
        if not fixture.is_file():
            raise RuntimeError(f"{game} has no mounted parity owner: {fixture}")
        inputs[game] = (module, fixture)
    return inputs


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
        home = base / "home"
        home.mkdir(mode=0o700)
        installed = home / "Library/Application Support/MacGamingTrainer/Modules"
        installed.mkdir(parents=True)
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(base)}
        # A legacy source resource path must not repair an incomplete pack.
        for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES"):
            env.pop(key, None)
        verifier = compile_build_tool(base / "mgt-build-tool")
        build_env = {**os.environ, "MGT_BUILD_ROOT": str(ROOT)}
        # One real native Worker build per independent pack, not a bundled
        # helper extracted from a unified App; no parallel compiler oversubscription.
        for game, (module, source) in inputs.items():
            pack = installed / f"{game}.pack"
            subprocess.run([str(verifier), "build-pack", "--module-dir", str(module), "--output", str(pack)],
                           cwd=ROOT, env=build_env, check=True)
            fingerprint = hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest()
            preparation = source.parent / "prepare.py"
            if preparation.is_file():
                # An owner prepares actual Save/catalog fixtures in private HOME.
                owner_hook(preparation, "prepare", home=home, module=module, pack=pack, cwd=base, env=env)
            receipt = json.loads(subprocess.check_output([str(verifier), "verify-pack", str(pack)], cwd=ROOT, env=build_env))
            if receipt["id"] != game or hashlib.sha256((pack / "pack.json").read_bytes()).hexdigest() != fingerprint:
                raise AssertionError(f"{game}: fixture preparation changed actual pack identity")

        fixtures = ROOT / "tests/fixtures/swift"
        executable = base / "MountedPackParity"
        # Compile Core only once; no game frontend code is present in this target.
        build_offline_fixture(
            "stage5_four_pack_mounted_parity",
            modules=[SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)],
            support_flags=("-parse-as-library", "-swift-version", "5"),
            harness_sources=[fixtures / "pack_parity/MountedPackParity.swift", fixtures / "NativeAccessibility.swift",
                             fixtures / "InMemoryDefaults.swift",
                             *(path for _, source in inputs.values() for path in sorted(source.parent.glob("*.swift")))],
            output=executable, swiftc=shutil.which("swiftc"), cwd=ROOT,
        )
        # One native process keeps every visited page mounted. Use the existing
        # provisional watchdog; establish the actual hosted budget at activation.
        run = launch_fixture([str(executable), str(home)], journey="native.stage5_four_pack_parity",
                             provisional=True, environ=env, cwd=base, env=env, text=True, capture_output=True)
        print(run.stdout, end="")
        if run.returncode or "stage5_four_pack_parity_ok" not in run.stdout.splitlines():
            raise RuntimeError(f"Mounted four-pack parity failed ({run.returncode}):\n{run.stderr}")
        for game in OWNERS:
            if f"stage5_pack_parity_ok {game}" not in run.stdout.splitlines():
                raise AssertionError(f"Missing actual mounted parity receipt: {game}")
        # Keep independent Save/data byte oracles after the actual native
        # receipt and quit; an owner rejection fails this same CI entry.
        for game, (module, source) in inputs.items():
            preparation = source.parent / "prepare.py"
            if preparation.is_file():
                owner_hook(preparation, "verify", home=home, module=module, pack=installed / f"{game}.pack", cwd=base, env=env)


if __name__ == "__main__":
    run_stage5_pack_parity()
