"""Platform contracts for native target slices and diagnostic resource isolation."""

import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))


def test_time_warp_target_slices():
    import build_module_native as native

    selection = {
        "frontend": {"architectures": ["arm64"]},
        "buildRequirements": {"processTimeWarp": True},
        "modules": [
            {
                "supportedBuild": {"architecture": "x86_64"},
                "buildRequirements": {"processTimeWarp": True},
            }
        ],
    }
    with tempfile.TemporaryDirectory(prefix="mgt-target-slices-") as temporary:
        with patch.object(native, "build_libraries") as build:
            assert native.build_process_time_warp(
                selection,
                Path(temporary),
                Path(temporary),
                output_dir=Path(temporary),
                clang="fixture-clang",
                sdk="fixture-sdk",
                minimum_macos="26.0",
            )
        assert build.call_args.kwargs["architectures"] == ["x86_64"]
    selection["modules"].append(
        {
            "supportedBuild": {"architecture": "arm64"},
            "buildRequirements": {"processTimeWarp": True},
        }
    )
    assert native.process_time_warp_architectures(selection) == ["x86_64", "arm64"]


def _seed_fixture_module(root: Path, game_id: str, swift_module: str, bundle_id: str, display_name: str) -> None:
    src = ROOT / "ContractFixtures/reference_module"
    dst = root / "Modules" / game_id
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    manifest = json.loads((dst / "module.json").read_text(encoding="utf-8"))
    manifest["id"] = game_id
    manifest["displayName"] = display_name
    manifest["backend"]["adapter"] = f"games.{game_id}.adapter:ReferenceFixtureAdapter"
    manifest.pop("commandContract", None)
    manifest["frontend"]["swiftModule"] = swift_module
    manifest["frontend"]["moduleType"] = f"{swift_module}GameModule"
    manifest["app"] = {
        "bundleIdentifier": bundle_id,
        "displayName": f"Mac Gaming Trainer - {display_name}",
    }
    manifest["targetApplication"]["bundleIdentifier"] = f"com.example.{game_id}"
    (dst / "evidence/1.0").mkdir(parents=True, exist_ok=True)
    manifest["supportedBuild"] = {
        "architecture": "x86_64",
        "buildVersion": "1.0-fixture",
        "uuid": "11111111-2222-3333-4444-555555555555" if game_id == "alpha" else "22222222-2222-3333-4444-555555555555",
        "originalExecutableSHA256": "a" * 64,
        "referenceDirectory": "evidence/1.0",
    }
    for resource in manifest["appResources"]:
        resource["destination"] = resource["destination"].replace("reference_fixture.", f"{game_id}.", 1)
    (dst / "module.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")


def test_diagnostic_resource_isolation():
    assert "stage-runtime" in (ROOT / "build.sh").read_text(encoding="utf-8")

    import module_support
    import package_app
    import product_support
    from startup_bytecode import compile_startup
    import verify_module_build

    with tempfile.TemporaryDirectory(prefix="mgt-module-resource-pkg-") as temporary:
        project = Path(temporary)
        for rel in ("Backend", "Sources", "Resources", "Tools"):
            shutil.copytree(ROOT / rel, project / rel, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        shutil.copy2(ROOT / "Info.plist", project / "Info.plist")
        _seed_fixture_module(project, "alpha", "Alpha", "com.example.mgt.alpha", "Alpha")
        _seed_fixture_module(project, "beta", "Beta", "com.example.mgt.beta", "Beta")
        (project / "app.json").write_text(
            json.dumps({**json.loads((ROOT / "app.json").read_text()), "modules": ["alpha", "beta"]}),
            encoding="utf-8",
        )

        orig_roots = (module_support.ROOT, product_support.ROOT, verify_module_build.ROOT)
        original_artifact_verifiers = (
            verify_module_build._verify_shipped_runtime,
            verify_module_build._verify_native_library_architectures,
        )
        verify_module_build._verify_shipped_runtime = lambda _module, _games: None
        verify_module_build._verify_native_library_architectures = lambda _path, _arches: None
        try:
            module_support.ROOT = project
            product_support.ROOT = project
            verify_module_build.ROOT = project
            alpha_selection = product_support.load_selection("alpha")
            alpha_mod = alpha_selection.modules[0]
            dist = project / "dist"
            app_path = dist / f"{alpha_mod.app.display_name}.app"
            res_dir = app_path / "Contents/Resources"
            package_app.stage_runtime(alpha_selection.normalized(), project, res_dir)
            assert (res_dir / "Modules/alpha/commands.json").read_bytes() == (project / "Modules/alpha/commands.json").read_bytes()
            assert not (res_dir / "Modules/beta/commands.json").exists()
            (res_dir / "ACTIVE_GAME_ID").write_text("alpha\n", encoding="utf-8")
            norm_manifest = project / "alpha.normalized.json"
            norm_manifest.write_text(json.dumps(alpha_selection.normalized()), encoding="utf-8")
            exe = app_path / "Contents/MacOS" / alpha_mod.app.executable
            exe.parent.mkdir(parents=True)
            exe.write_bytes(b"stub")
            (app_path / "Contents/Info.plist").write_bytes(
                plistlib.dumps(
                    {
                        "CFBundleIdentifier": alpha_mod.app.bundle_identifier,
                        "CFBundleName": alpha_mod.app.display_name,
                        "CFBundleDisplayName": alpha_mod.app.display_name,
                        "CFBundleExecutable": alpha_mod.app.executable,
                    }
                )
            )
            runtime_src = json.loads((project / "Tools/python_runtime.json").read_text(encoding="utf-8"))
            py_root = res_dir / "Python"
            py_root.mkdir(parents=True)
            arches = list(alpha_selection.architectures)
            (py_root / "runtime.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": runtime_src["schemaVersion"],
                        "provider": runtime_src["provider"],
                        "release": runtime_src["release"],
                        "version": runtime_src["version"],
                        "architectures": arches,
                        "distributions": {a: runtime_src["distributions"][a] for a in arches},
                    }
                ),
                encoding="utf-8",
            )
            for a in arches:
                p = py_root / a / "bin/python3"
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                p.chmod(0o755)

            contract = Path(package_app.MANIFEST_CONTRACT_RUNTIME)
            compile_startup(res_dir, [Path("Modules/alpha/backend/adapter.py"), contract])
            assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()

            original_contract = (res_dir / contract).read_bytes()
            (res_dir / contract).write_bytes(original_contract + b"\n# different declaration")
            try:
                verify_module_build.verify_module_build("alpha", dist)
            except ValueError as error:
                assert "Packaged manifest contract is missing or differs from source" in str(error), error
            else:
                raise AssertionError("modified packaged manifest contract was accepted")
            (res_dir / contract).write_bytes(original_contract)

            stale = res_dir / "Backend/games/obsolete"
            stale.mkdir()
            (stale / "__init__.py").write_text("# legacy package")
            try:
                verify_module_build.verify_module_build("alpha", dist)
            except ValueError as error:
                assert "Backend/games" in str(error), error
            else:
                raise AssertionError("legacy packaged backend was accepted")
            shutil.rmtree(stale)

            foreign = project / "Modules/beta/module.json"
            original = foreign.read_bytes()
            foreign.write_text("{malformed JSON")
            try:
                assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()
            finally:
                foreign.write_bytes(original)

            unrelated_native = res_dir / "Backend/core/native/other-capability.dat"
            unrelated_native.parent.mkdir(parents=True)
            unrelated_native.write_bytes(b"unrelated shared native resource")
            assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()
            unwanted_helper = unrelated_native.parent / "libMGTTimeWarp.dylib"
            unwanted_helper.write_bytes(b"fixture helper")
            try:
                verify_module_build.verify_module_build("alpha", dist)
            except ValueError as error:
                assert "Unrequested Process Time Warp" in str(error)
            else:
                raise AssertionError("opted-out Time Warp artifacts were accepted")
            unwanted_helper.unlink()

            selected_manifest = project / "Modules/alpha/module.json"
            selected_original = selected_manifest.read_text()
            selected = json.loads(selected_original)
            selected["buildRequirements"]["processTimeWarp"] = True
            selected_manifest.write_text(json.dumps(selected))
            packaged_manifest = res_dir / "Modules/alpha/module.json"
            shutil.copy2(selected_manifest, packaged_manifest)
            license_relative = Path("Native/ProcessTimeWarp/vendor/fishhook/LICENSE")
            (project / license_relative).parent.mkdir(parents=True)
            shutil.copy2(ROOT / license_relative, project / license_relative)
            license_path = unrelated_native.parent / "LICENSE.fishhook"
            shutil.copy2(project / license_relative, license_path)

            for parser in ("cctools", "llvm"):
                observed_arches = []

                def lipo(command, **_options):
                    args = command[2:]
                    option = args.index("-verify_arch")
                    requested = args[option + 1 :] if parser == "cctools" else args[option + 1 : option + 2]
                    inputs = args[:option] + ([] if parser == "cctools" else args[option + 2 :])
                    if len(inputs) != 1 or any(arch not in ("arm64", "x86_64") for arch in requested):
                        raise subprocess.CalledProcessError(1, command, stderr="fixture lipo: invalid input/architecture arguments")
                    available = json.loads(Path(inputs[0]).read_text())
                    observed_arches.extend(requested)
                    if not set(requested).issubset(available):
                        raise subprocess.CalledProcessError(1, command, stderr="fixture lipo: missing target slice")
                    return subprocess.CompletedProcess(command, 0, "", "")

                with patch.object(verify_module_build, "process_time_warp_architectures", return_value=["x86_64", "arm64"]), patch.object(
                    verify_module_build.subprocess, "run", side_effect=lipo
                ):
                    unwanted_helper.write_text(json.dumps(["x86_64", "arm64"]))
                    assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()
                    assert observed_arches == ["x86_64", "arm64"]
                    unwanted_helper.write_text(json.dumps(["x86_64"]))
                    try:
                        verify_module_build.verify_module_build("alpha", dist)
                    except ValueError as error:
                        assert "missing target slice" in str(error)
                    else:
                        raise AssertionError("helper missing a required target slice was accepted")

            selected_manifest.write_text(selected_original)
            shutil.copy2(selected_manifest, packaged_manifest)
            unwanted_helper.unlink()
            license_path.unlink()

            foreign_manifest = project / "Modules/beta/module.json"
            foreign_original = foreign_manifest.read_text()
            foreign = json.loads(foreign_original)
            foreign["appResources"].append({**foreign["appResources"][0], "destination": "ACTIVE_GAME_ID"})
            foreign_manifest.write_text(json.dumps(foreign))
            assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()
            foreign_manifest.write_text(foreign_original)

            selected_manifest = project / "Modules/alpha/module.json"
            selected = json.loads(selected_manifest.read_text())
            selected["appResources"].append({**selected["appResources"][0], "destination": "ACTIVE_GAME_ID"})
            selected_manifest.write_text(json.dumps(selected))
            shutil.copy2(selected_manifest, res_dir / "Modules/alpha/module.json")
            norm_manifest.write_text(json.dumps(product_support.load_selection("alpha").normalized()))
            package_app.package_app_resources(norm_manifest, project, res_dir)
            assert verify_module_build.verify_module_build("alpha", dist) == app_path.resolve()

            leaked = res_dir / "Modules/beta/beta.en.json"
            leaked.parent.mkdir(parents=True, exist_ok=True)
            leaked.write_text("{}", encoding="utf-8")
            try:
                verify_module_build.verify_module_build("alpha", dist)
            except ValueError as err:
                assert "beta" in str(err) or "selection" in str(err), err
            else:
                raise AssertionError("isolated build allowed foreign beta resource directory")
            shutil.rmtree(leaked.parent)

            flat_leak = res_dir / "beta.en.json"
            flat_leak.write_text("{}", encoding="utf-8")
            try:
                verify_module_build.verify_module_build("alpha", dist)
            except ValueError as err:
                assert "beta" in str(err), err
            else:
                raise AssertionError("isolated build allowed legacy flat foreign resource")
        finally:
            module_support.ROOT, product_support.ROOT, verify_module_build.ROOT = orig_roots
            (
                verify_module_build._verify_shipped_runtime,
                verify_module_build._verify_native_library_architectures,
            ) = original_artifact_verifiers


test_time_warp_target_slices()
test_diagnostic_resource_isolation()

print("module_resource_packaging_ok")
