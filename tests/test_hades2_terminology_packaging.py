import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))

from games.hades2.terminology import TerminologyRegistry, _reference_path
from supported_build import resolved_resource_source

MANIFEST = json.loads((ROOT / "Backend/games/hades2/module.json").read_text(encoding="utf-8"))
SUPPORTED_BUILD = MANIFEST["supportedBuild"]
SOURCE_REFERENCE = ROOT / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"


def test_time_warp_target_slices():
    import build_module_native as native
    selection = {
        'frontend': {'architectures': ['arm64']},
        'buildRequirements': {'processTimeWarp': True},
        'modules': [{
            'supportedBuild': {'architecture': 'x86_64'},
            'buildRequirements': {'processTimeWarp': True},
        }],
    }
    with tempfile.TemporaryDirectory(prefix='mgt-target-slices-') as temporary:
        with patch.object(native, 'build_libraries') as build:
            assert native.build_process_time_warp(
                selection, Path(temporary), Path(temporary), output_dir=Path(temporary),
                clang='fixture-clang', sdk='fixture-sdk', minimum_macos='26.0',
            )
        assert build.call_args.kwargs['architectures'] == ['x86_64']
    selection['modules'].append({
        'supportedBuild': {'architecture': 'arm64'},
        'buildRequirements': {'processTimeWarp': True},
    })
    assert native.process_time_warp_architectures(selection) == ['x86_64', 'arm64']


def test_bundled_resource_wins_over_source_tree_fallback():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-bundle-") as temporary:
        resources = Path(temporary) / "Mac Gaming Trainer.app/Contents/Resources"
        module_file = resources / "Backend/games/hades2/terminology.py"
        source_reference = resources / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"
        bundled_reference = resources / "Modules/hades2/ui_terminology.json"
        module_file.parent.mkdir(parents=True)
        source_reference.parent.mkdir(parents=True)
        bundled_reference.parent.mkdir(parents=True)
        shutil.copyfile(SOURCE_REFERENCE, source_reference)
        bundled_data = json.loads(SOURCE_REFERENCE.read_text(encoding="utf-8"))
        bundled_data["target"]["steamBuild"] = "bundled-resource"
        bundled_reference.write_text(json.dumps(bundled_data), encoding="utf-8")

        selected = _reference_path(module_file)
        assert selected == bundled_reference.resolve()
        assert TerminologyRegistry.load(selected).target["steamBuild"] == "bundled-resource"


def test_development_execution_falls_back_to_source_reference():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-source-") as temporary:
        repository = Path(temporary)
        module_file = repository / "Backend/games/hades2/terminology.py"
        source_reference = repository / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"
        module_file.parent.mkdir(parents=True)
        source_reference.parent.mkdir(parents=True)
        shutil.copyfile(SOURCE_REFERENCE, source_reference)

        selected = _reference_path(module_file)
        assert selected == source_reference.resolve()
        assert TerminologyRegistry.load(selected).target["steamBuild"] == SUPPORTED_BUILD["steamBuildID"]


def test_present_but_invalid_bundle_is_not_hidden_by_source_fallback():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-invalid-bundle-") as temporary:
        resources = Path(temporary) / "Mac Gaming Trainer.app/Contents/Resources"
        module_file = resources / "Backend/games/hades2/terminology.py"
        bundled_reference = resources / "Modules/hades2/ui_terminology.json"
        source_reference = resources / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"
        module_file.parent.mkdir(parents=True)
        source_reference.parent.mkdir(parents=True)
        bundled_reference.parent.mkdir(parents=True)
        shutil.copyfile(SOURCE_REFERENCE, source_reference)
        bundled_reference.write_text("{invalid", encoding="utf-8")

        assert _reference_path(module_file) == bundled_reference.resolve()
        try:
            TerminologyRegistry.load(_reference_path(module_file))
        except json.JSONDecodeError:
            pass
        else:
            raise AssertionError("invalid bundled terminology was silently replaced by source data")


def test_product_contains_hades_resources_and_isolated_modules_exclude_them():
    build = (ROOT / "build.sh").read_text(encoding="utf-8")
    manifest = MANIFEST

    assert manifest["appResources"] == [
        {
            "source": "@supportedBuild/ui_terminology.json",
            "destination": "ui_terminology.json",
        },
        {
            "source": "@supportedBuild/installed_source_hashes.json",
            "destination": "hades2.installed_source_hashes.json",
        },
        {
            "source": "Sources/Hades2/Presentation/Localization/hades2.zh-CN.json",
            "destination": "hades2.zh-CN.json",
        },
        {
            "source": "Sources/Hades2/Presentation/Localization/hades2.en.json",
            "destination": "hades2.en.json",
        },
        {
            "source": "Sources/Hades2/Presentation/SidebarIcon.icns",
            "destination": "SidebarIcon.icns",
        },
    ]
    assert resolved_resource_source(
        manifest["appResources"][0]["source"], SUPPORTED_BUILD
    ) == SOURCE_REFERENCE.relative_to(ROOT).as_posix()
    assert "package-app-resources" in build

    # Both shipped languages must exist in the source tree: a missing table
    # would silently drop one language back to raw keys at runtime.
    for language in ("zh-CN", "en"):
        table = ROOT / f"Sources/Hades2/Presentation/Localization/hades2.{language}.json"
        assert table.is_file(), f"missing packaged Hades presentation table: {table}"

    # Verify Tools/package_app.py and Tools/verify_module_build.py own declared
    # resource packaging, presence and non-selected exclusion generically.
    import module_support
    import package_app
    import plistlib
    import product_support
    import verify_module_build

    with tempfile.TemporaryDirectory(prefix="mgt-hades2-pkg-") as temporary:
        project = Path(temporary)
        for rel in ("Backend", "Sources", "Resources", "Tools", "docs/reference/hades", SUPPORTED_BUILD["referenceDirectory"]):
            shutil.copytree(ROOT / rel, project / rel, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        for rel in ("Info.plist", "app.json"):
            shutil.copy2(ROOT / rel, project / rel)

        orig_roots = (module_support.ROOT, product_support.ROOT, verify_module_build.ROOT)
        original_artifact_verifiers = (
            verify_module_build._verify_shipped_runtime,
            verify_module_build._verify_native_library_architectures,
        )
        # Focused artifact tests own Lua/lipo behavior; this fixture exercises
        # the independent module-resource packaging rules.
        verify_module_build._verify_shipped_runtime = lambda _module, _games: None
        verify_module_build._verify_native_library_architectures = lambda _path, _arches: None
        try:
            module_support.ROOT = project
            product_support.ROOT = project
            verify_module_build.ROOT = project
            hades_selection = product_support.load_selection("hades")
            hades_mod = hades_selection.modules[0]
            dist = project / "dist"
            app_path = dist / f"{hades_mod.app.display_name}.app"
            res_dir = app_path / "Contents/Resources"
            (res_dir / "Backend/games/hades").mkdir(parents=True)
            shutil.copy2(project / "Backend/games/hades/module.json", res_dir / "Backend/games/hades/module.json")
            (res_dir / "ACTIVE_GAME_ID").write_text("hades\n", encoding="utf-8")
            norm_manifest = project / "hades.normalized.json"
            norm_manifest.write_text(json.dumps(hades_selection.normalized()), encoding="utf-8")
            package_app.package_app_resources(norm_manifest, project, res_dir)
            if hades_mod.requirements.lldb_python:
                shutil.copytree(project / "Backend/debugger", res_dir / "Backend/debugger")
            for lib in hades_mod.native_libraries:
                native = res_dir / "Backend/games/hades/native" / lib.filename
                native.parent.mkdir(parents=True, exist_ok=True)
                native.write_bytes(b"stub")
            exe = app_path / "Contents/MacOS" / hades_mod.app.executable
            exe.parent.mkdir(parents=True)
            exe.write_bytes(b"stub")
            (app_path / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": hades_mod.app.bundle_identifier,
                "CFBundleName": hades_mod.app.display_name,
                "CFBundleDisplayName": hades_mod.app.display_name,
                "CFBundleExecutable": hades_mod.app.executable,
            }))
            runtime_src = json.loads((project / "Tools/python_runtime.json").read_text(encoding="utf-8"))
            py_root = res_dir / "Python"
            py_root.mkdir(parents=True)
            arches = list(hades_selection.architectures)
            (py_root / "runtime.json").write_text(json.dumps({
                "schemaVersion": runtime_src["schemaVersion"],
                "provider": runtime_src["provider"],
                "release": runtime_src["release"],
                "version": runtime_src["version"],
                "architectures": arches,
                "distributions": {a: runtime_src["distributions"][a] for a in arches},
            }), encoding="utf-8")
            for a in arches:
                p = py_root / a / "bin/python3"
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                p.chmod(0o755)

            assert verify_module_build.verify_module_build("hades", dist) == app_path.resolve()

            unrelated_native = res_dir / 'Backend/core/native/other-capability.dat'
            unrelated_native.parent.mkdir(parents=True)
            unrelated_native.write_bytes(b'unrelated shared native resource')
            assert verify_module_build.verify_module_build('hades', dist) == app_path.resolve()
            unwanted_helper = unrelated_native.parent / 'libMGTTimeWarp.dylib'
            unwanted_helper.write_bytes(b'fixture helper')
            try:
                verify_module_build.verify_module_build('hades', dist)
            except ValueError as error:
                assert 'Unrequested Process Time Warp' in str(error)
            else:
                raise AssertionError('opted-out Time Warp artifacts were accepted')
            unwanted_helper.unlink()

            # cctools consumes every argument after -verify_arch as an arch;
            # LLVM's parser consumes one arch and treats the rest as inputs.
            # Exercise both contracts, including a missing slice.
            selected_manifest = project / 'Backend/games/hades/module.json'
            selected_original = selected_manifest.read_text()
            selected = json.loads(selected_original)
            selected['buildRequirements']['processTimeWarp'] = True
            selected_manifest.write_text(json.dumps(selected))
            packaged_manifest = res_dir / 'Backend/games/hades/module.json'
            shutil.copy2(selected_manifest, packaged_manifest)
            license_relative = Path('Native/ProcessTimeWarp/vendor/fishhook/LICENSE')
            (project / license_relative).parent.mkdir(parents=True)
            shutil.copy2(ROOT / license_relative, project / license_relative)
            license_path = unrelated_native.parent / 'LICENSE.fishhook'
            shutil.copy2(project / license_relative, license_path)

            for parser in ('cctools', 'llvm'):
                observed_arches = []

                def lipo(command, **_options):
                    args = command[2:]
                    option = args.index('-verify_arch')
                    requested = args[option + 1:] if parser == 'cctools' else args[option + 1:option + 2]
                    inputs = args[:option] + ([] if parser == 'cctools' else args[option + 2:])
                    if len(inputs) != 1 or any(arch not in ('arm64', 'x86_64') for arch in requested):
                        raise subprocess.CalledProcessError(1, command, stderr='fixture lipo: invalid input/architecture arguments')
                    available = json.loads(Path(inputs[0]).read_text())
                    observed_arches.extend(requested)
                    if not set(requested).issubset(available):
                        raise subprocess.CalledProcessError(1, command, stderr='fixture lipo: missing target slice')
                    return subprocess.CompletedProcess(command, 0, '', '')

                with patch.object(verify_module_build, 'process_time_warp_architectures', return_value=['x86_64', 'arm64']), \
                     patch.object(verify_module_build.subprocess, 'run', side_effect=lipo):
                    unwanted_helper.write_text(json.dumps(['x86_64', 'arm64']))
                    assert verify_module_build.verify_module_build('hades', dist) == app_path.resolve()
                    assert observed_arches == ['x86_64', 'arm64']
                    unwanted_helper.write_text(json.dumps(['x86_64']))
                    try:
                        verify_module_build.verify_module_build('hades', dist)
                    except ValueError as error:
                        assert 'missing target slice' in str(error)
                    else:
                        raise AssertionError('helper missing a required target slice was accepted')

            selected_manifest.write_text(selected_original)
            shutil.copy2(selected_manifest, packaged_manifest)
            unwanted_helper.unlink()
            license_path.unlink()

            # A module-relative name may equal a real Host-owned root file.
            # Test both non-selected and selected module declarations.
            foreign_manifest = project / 'Backend/games/hades2/module.json'
            foreign_original = foreign_manifest.read_text()
            foreign = json.loads(foreign_original)
            foreign['appResources'].append({**foreign['appResources'][0], 'destination': 'ACTIVE_GAME_ID'})
            foreign_manifest.write_text(json.dumps(foreign))
            assert verify_module_build.verify_module_build('hades', dist) == app_path.resolve()
            foreign_manifest.write_text(foreign_original)
            selected_manifest = project / 'Backend/games/hades/module.json'
            selected = json.loads(selected_manifest.read_text())
            selected['appResources'].append({**selected['appResources'][0], 'destination': 'ACTIVE_GAME_ID'})
            selected_manifest.write_text(json.dumps(selected))
            shutil.copy2(selected_manifest, res_dir / 'Backend/games/hades/module.json')
            norm_manifest.write_text(json.dumps(product_support.load_selection('hades').normalized()))
            package_app.package_app_resources(norm_manifest, project, res_dir)
            assert verify_module_build.verify_module_build('hades', dist) == app_path.resolve()

            leaked = res_dir / "Modules/hades2/ui_terminology.json"
            leaked.parent.mkdir(parents=True, exist_ok=True)
            leaked.write_text("{}", encoding="utf-8")
            try:
                verify_module_build.verify_module_build("hades", dist)
            except ValueError as err:
                assert "hades2" in str(err) or "selection" in str(err), err
            else:
                raise AssertionError("isolated build allowed foreign hades2 resource directory")
            shutil.rmtree(leaked.parent)

            flat_leak = res_dir / "ui_terminology.json"
            flat_leak.write_text("{}", encoding="utf-8")
            try:
                verify_module_build.verify_module_build("hades", dist)
            except ValueError as err:
                assert "hades2" in str(err) or "ui_terminology.json" in str(err), err
            else:
                raise AssertionError("isolated build allowed legacy flat ui_terminology.json")
        finally:
            module_support.ROOT, product_support.ROOT, verify_module_build.ROOT = orig_roots
            (verify_module_build._verify_shipped_runtime,
             verify_module_build._verify_native_library_architectures) = original_artifact_verifiers


for _test in (
    test_time_warp_target_slices,
    test_bundled_resource_wins_over_source_tree_fallback,
    test_development_execution_falls_back_to_source_reference,
    test_present_but_invalid_bundle_is_not_hidden_by_source_fallback,
    test_product_contains_hades_resources_and_isolated_modules_exclude_them,
):
    _test()

print("hades2_terminology_packaging_ok")
