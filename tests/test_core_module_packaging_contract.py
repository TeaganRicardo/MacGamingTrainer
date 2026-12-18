"""Module manifest contract validation, Swift/Python isolation, and packaged runtime staging."""

from __future__ import annotations

from copy import deepcopy
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from package_app import build_python_runtime_metadata, smoke_packaged_adapters, verify_python_runtime_metadata  # noqa: E402
from reference_module_project import MODULE_ID, PYTHON_PEER, create_project, legacy_manifest, stage_project, tool  # noqa: E402


def test_reference_module_manifest_bindings_and_purity() -> None:
    fixture = ROOT / "ContractFixtures/reference_module"
    checkout_backend_module = ROOT / "Backend/games" / MODULE_ID
    checkout_module = ROOT / "Modules" / MODULE_ID
    assert fixture.is_dir()
    assert not checkout_backend_module.exists() and not checkout_module.exists()

    with tempfile.TemporaryDirectory(prefix="mgt-module-contract-") as td:
        project = Path(td) / "project"
        module = create_project(project)
        frontend = module / "frontend"
        tools = project / "Tools"

        env = os.environ.copy()
        env["PYTHONDONTWRITEBYTECODE"] = "1"

        all_output = subprocess.check_output(
            [sys.executable, str(tools / "validate_game_module.py"), "--all"],
            text=True,
            cwd=project,
            env=env,
        )
        assert all_output.strip() == f"{MODULE_ID}: ok", all_output

        normalized = json.loads(
            subprocess.check_output(
                [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID, "--json"],
                text=True,
                cwd=project,
                env=env,
            )
        )
        assert normalized["id"] == MODULE_ID
        assert normalized["frontend"]["moduleType"] == "ReferenceFixtureGameModule"
        assert normalized["appResources"] == [
            {
                "source": "Modules/reference_fixture/frontend/Presentation/Localization/reference_fixture.zh-CN.json",
                "destination": "reference_fixture.zh-CN.json",
            },
            {
                "source": "Modules/reference_fixture/frontend/Presentation/Localization/reference_fixture.en.json",
                "destination": "reference_fixture.en.json",
            },
            {
                "source": "Modules/reference_fixture/commands.json",
                "destination": "commands.json",
            },
        ]
        assert normalized["commandContract"] == {
            "metadata": "commands.json",
            "enumName": "ReferenceFixtureCommand",
            "defaultTimeoutSeconds": 6.0,
        }
        assert normalized["nativeLibraries"] == []
        assert normalized["buildRequirements"] == {
            "swiftWorker": False,
            "lldbPython": False,
            "processTimeWarp": False,
            "debuggerEntitlement": False,
            "entitlements": "",
        }
        assert normalized["saveManagement"] == {
            "supported": True,
            "hotBackup": True,
            "restorePolicy": "hotPreferred",
            "stagedRestore": True,
        }

        manifest_path = module / "module.json"
        base_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        minimal = dict(base_manifest)
        minimal.pop("appResources", None)
        minimal.pop("commandContract", None)
        minimal.pop("saveManagement", None)
        manifest_path.write_text(json.dumps(minimal), encoding="utf-8")
        minimal_normalized = json.loads(
            subprocess.check_output(
                [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID, "--json"],
                text=True,
                cwd=project,
                env=env,
            )
        )
        assert minimal_normalized["appResources"] == []
        assert "commandContract" not in minimal_normalized
        assert "saveManagement" not in minimal_normalized
        manifest_path.write_text(json.dumps(base_manifest), encoding="utf-8")

        from reference_command_metadata_checks import check_reference_editor_budgets

        check_reference_editor_budgets(project)

        resources = Path(td) / "Reference.app/Contents/Resources"
        runtime = stage_project(project, resources)
        assert (resources / "Modules" / MODULE_ID / "commands.json").read_bytes() == (module / "commands.json").read_bytes()
        assert not (resources / "Modules" / MODULE_ID / "backend/command_contract.py").exists()
        subprocess.run(
            [
                sys.executable,
                "-c",
                """
import sys
sys.path.insert(0, sys.argv[1])
from core.registry import create_adapter
from core.protocol import JsonlRequestRouter
adapter = create_adapter('reference_fixture')
router = JsonlRequestRouter(adapter)
request = {'id': 'enable', 'command': 'set_enabled', 'params': {'value': True}}
first = router.handle_encoded(request)
router.handle({'id': 'disable', 'command': 'set_enabled', 'params': {'value': False}})
assert router.handle_encoded(request) == first
assert adapter.enabled is False
assert router.handle({'id': 'observe', 'command': 'status', 'params': {}})['result']['enabled'] is False
router.close()
""",
                str(runtime),
            ],
            check=True,
            cwd=project,
            env=env,
        )

        original_manifest = manifest_path.read_text()
        manifest_path.write_text(json.dumps({**json.loads(original_manifest), "steamAppId": "42/invalid"}))
        refused = subprocess.run(
            [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID],
            text=True,
            capture_output=True,
            cwd=project,
            env=env,
        )
        assert refused.returncode == 2 and "steamAppId" in refused.stderr, refused

        native_source = module / "native/Query.c"
        native_source.parent.mkdir(exist_ok=True)
        native_source.write_text("int fixture_query(void) { return 1; }\n")
        declaration = {"source": "native/Query.c", "filename": "libFixtureQuery.dylib"}
        declared = json.loads(original_manifest)
        declared["nativeLibraries"] = [declaration]
        manifest_path.write_text(json.dumps(declared))
        built = json.loads(
            subprocess.check_output(
                [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID, "--json"],
                text=True,
                cwd=project,
                env=env,
            )
        )
        assert built["nativeLibraries"] == [declaration]
        for invalid in (
            [{"source": "../outside.c", "filename": "libFixtureQuery.dylib"}],
            [{"source": "native/missing.c", "filename": "libFixtureQuery.dylib"}],
            [{"source": "native/Query.c", "filename": "../outside.dylib"}],
            [declaration, declaration],
        ):
            declared["nativeLibraries"] = invalid
            manifest_path.write_text(json.dumps(declared))
            refused = subprocess.run(
                [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID],
                text=True,
                capture_output=True,
                cwd=project,
                env=env,
            )
            assert refused.returncode != 0 and "nativeLibraries" in refused.stderr, refused
        manifest_path.write_text(original_manifest)

        for destinations in (("assets", "assets/entry.json"), ("assets/entry.json", "assets")):
            declared = json.loads(original_manifest)
            for resource, destination in zip(declared["appResources"], destinations):
                resource["destination"] = destination
            manifest_path.write_text(json.dumps(declared))
            refused = subprocess.run(
                [sys.executable, str(tools / "validate_game_module.py"), MODULE_ID],
                text=True,
                capture_output=True,
                cwd=project,
                env=env,
            )
            assert refused.returncode == 2 and "overlapping" in refused.stderr, refused
        manifest_path.write_text(original_manifest)

        subprocess.run(
            [
                sys.executable,
                "-c",
                """
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
sys.path.insert(0, 'Tools')
import product_support as product
from module_support import ManifestError

def rejected(callback):
    try:
        callback()
    except ManifestError:
        return
    raise AssertionError('ambiguous Swift module ownership was accepted')

def module(name, source):
    return {'name': name, 'role': 'game', 'sources': [source], 'dependencies': []}

for pair in (
    [module('First', 'Sources/Core'), module('Second', 'Sources/Core/Nested')],
    [module('First', 'Sources/Core/Nested'), module('Second', 'Sources/Core')],
    [module('Duplicate', 'Sources/Core'), module('Duplicate', 'Modules/reference_fixture/frontend')],
    [module('Duplicate', 'Sources/Core'), module('duplicate', 'Modules/reference_fixture/frontend')],
):
    rejected(lambda: product.swift_module_sources(pair, Path.cwd(), Path('Generated')))

frontends = [SimpleNamespace(id=str(i), frontend=SimpleNamespace(
    swift_module='Duplicate', source_directory=source,
)) for i, source in enumerate(('Modules/reference_fixture/frontend', 'Sources/Other'))]
with patch.object(product, 'load_manifest', side_effect=frontends), patch.object(product, 'generate_module_sources') as generate:
    rejected(lambda: product.swift_library_modules(('first', 'second'), Path('Generated')))
    generate.assert_not_called()
""",
            ],
            check=True,
            cwd=project,
            env=env,
        )

        generated = project / "Generated"
        subprocess.run(
            [sys.executable, str(tools / "generate_game_binding.py"), MODULE_ID, "--module-sources", str(generated)],
            check=True,
            cwd=project,
            env=env,
        )
        binding = generated / "ReferenceFixture/GameBinding.generated.swift"
        catalog = generated / "TrainerApp/TrainerGameCatalog.generated.swift"
        text = binding.read_text()
        assert "import TrainerCore\n" in text
        assert "package enum ReferenceFixtureGameModuleBinding" in text
        assert "expectedHostProtocolVersion: 6" in text
        assert "expectedModuleProtocolVersion: 1" in text
        assert "supportsSaveManagement: true" in text
        assert "import ReferenceFixture\n" in catalog.read_text()
        assert "swiftWorker: false" in text
        tool(project, "generate_game_binding.py", MODULE_ID, "--module-sources", generated,
             "--swift-worker", MODULE_ID)
        assert binding.read_text() == text.replace("swiftWorker: false", "swiftWorker: true")
        invalid = tool(project, "generate_game_binding.py", MODULE_ID, "--module-sources", generated,
                       "--swift-worker", "absent", check=False)
        assert invalid.returncode == 2 and "absent" in invalid.stderr

        core = sorted((project / "Sources/Core").rglob("*.swift"))
        frontend_sources = sorted(frontend.rglob("*.swift"))
        sources = [project / "Sources/App.swift"] + core + frontend_sources + [binding, catalog]
        swiftc = shutil.which("swiftc")
        if not swiftc:
            raise SystemExit("swiftc required for module contract test")
        subprocess.run([swiftc, "-frontend", "-parse", *map(str, sources)], check=True, cwd=project)

        generic = (
            (project / "Sources/App.swift").read_text()
            + "\n"
            + "\n".join(path.read_text() for path in (project / "Sources/Core").rglob("*.swift"))
            + "\n"
            + "\n".join(path.read_text() for path in (project / "Backend/core").rglob("*.py"))
            + "\n"
            + (ROOT / "build.sh").read_text()
            + "\n"
            + (ROOT / "Tools/module_support.py").read_text()
            + "\n"
            + (ROOT / "Tools/module_inventory.py").read_text()
        )
        assert "ReferenceFixture" not in generic
        assert "reference_fixture" not in generic
        assert "ui_terminology.json" not in generic
        for shipped_manifest in (ROOT / "Modules").glob("*/module.json"):
            game = json.loads(shipped_manifest.read_text(encoding="utf-8"))["id"]
            assert game not in generic, game

    assert not checkout_backend_module.exists()
    assert not checkout_module.exists()


def test_host_copy_uses_the_explicit_runtime_layout() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-host-copy-") as temporary:
        base = Path(temporary)
        project = base / "project"
        create_project(project)
        # Both shapes can physically exist; use the active layout rather than trying paths by presence.
        for language in ("en", "zh-CN"):
            relative = Path(f"{language}.lproj/Host.strings")
            (project / "Resources/Localization" / relative).write_text(
                f'"host.fixture.label" = "{language} source";\n', encoding="utf-8"
            )
        resources = base / "Reference.app/Contents/Resources"
        staged_backend = stage_project(project, resources)
        for language in ("en", "zh-CN"):
            relative = Path(f"{language}.lproj/Host.strings")
            assert (resources / relative).read_text(encoding="utf-8") == f'"host.fixture.label" = "{language} source";\n'
            (resources / relative).write_text(
                f'"host.fixture.label" = "{language} packaged";\n', encoding="utf-8"
            )
            for shadow in (project / relative, resources / "Resources/Localization" / relative):
                shadow.parent.mkdir(parents=True)
                shadow.write_text('"host.fixture.label" = "wrong layout";\n', encoding="utf-8")
        for backend, layout in ((project / "Backend", "source"), (staged_backend, "packaged")):
            subprocess.run(
                [sys.executable, "-I", "-B", "-c", """
import sys
sys.path.insert(0, sys.argv[1])
from core.cheats import CheatLabel
layout = sys.argv[2]
assert CheatLabel.from_host('host.fixture.label') == CheatLabel(zh_cn=f'zh-CN {layout}', en=f'en {layout}')
""", str(backend), layout],
                check=True,
            )


def test_packaged_module_runtime_staging_and_debugger_imports() -> None:
    fixture = ROOT / "ContractFixtures/reference_module"
    runtime_source = json.loads((ROOT / "Tools/python_runtime.json").read_text())
    architecture = next(iter(runtime_source["distributions"]))
    runtime_metadata = build_python_runtime_metadata(runtime_source, [architecture])
    assert verify_python_runtime_metadata(runtime_source, runtime_metadata) == runtime_metadata
    for field in ("schemaVersion", "provider", "release", "version"):
        invalid = deepcopy(runtime_source)
        del invalid[field]
        try:
            build_python_runtime_metadata(invalid, [architecture])
        except ValueError:
            pass
        else:
            raise AssertionError(f"missing runtime {field} was accepted")
    for field, value in (("target", ""), ("url", ""), ("sha256", "invalid")):
        invalid = deepcopy(runtime_source)
        invalid["distributions"][architecture][field] = value
        copied_invalid = {**runtime_metadata, "distributions": {architecture: invalid["distributions"][architecture]}}
        try:
            verify_python_runtime_metadata(invalid, copied_invalid)
        except ValueError:
            pass
        else:
            raise AssertionError(f"invalid matching runtime {field} was accepted")

    with tempfile.TemporaryDirectory(prefix="mgt-packaged-module-") as temporary:
        package = Path(temporary) / "MacGamingTrainer.app/Contents/Resources"
        backend = package / "Backend"
        reference = package / "Modules/reference_fixture"

        (backend / "games").mkdir(parents=True)
        shutil.copytree(ROOT / "Backend/core", backend / "core")
        shutil.copy2(ROOT / "Tools/manifest_contract.py", backend / "manifest_contract.py")
        shutil.copy2(ROOT / "Backend/games/__init__.py", backend / "games/__init__.py")
        (backend / "MODULE_LAYOUT").write_bytes(b"packaged\n")
        shutil.copytree(PYTHON_PEER, reference / "backend")
        (reference / "module.json").write_text(json.dumps(legacy_manifest()), encoding="utf-8")
        for resource in json.loads((reference / "module.json").read_text())["appResources"]:
            shutil.copy2(fixture / resource["source"], reference / resource["destination"])

        empty_backend = Path(temporary) / "empty-backend"
        empty_backend.mkdir()
        with patch.dict(os.environ, {"HOME": str(Path(temporary) / "smoke-home")}):
            smoke_packaged_adapters(backend, False, ["reference_fixture"])
            try:
                smoke_packaged_adapters(empty_backend, False, ["reference_fixture"])
            except ValueError as error:
                assert "core" in str(error)
            else:
                raise AssertionError("empty staged backend reused the preceding adapter imports")

        shadow = Path(temporary) / "shadow/core"
        shadow.mkdir(parents=True)
        (shadow / "__init__.py").write_text('raise RuntimeError("unexpected shadow core")\n')
        proc = subprocess.Popen(
            [sys.executable, "-u", str(backend / "core/server.py"), "--game", "reference_fixture"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env={
                **os.environ,
                "HOME": str(package.parent.parent.parent / "home"),
                "PYTHONPATH": os.pathsep.join((str(shadow.parent), str(backend.resolve()))),
            },
        )
        try:
            assert proc.stdin and proc.stdout

            def request(request_id, command, params=None):
                proc.stdin.write(json.dumps({"id": request_id, "command": command, "params": params or {}}) + "\n")
                proc.stdin.flush()
                return json.loads(proc.stdout.readline())

            hello = request("hello", "hello")
            assert hello["ok"] is True
            assert hello["gameID"] == "reference_fixture"
            assert hello["moduleProtocolVersion"] == 1
            assert hello["result"]["game"]["displayName"] == "Reference Fixture"
            assert "saveManagement" in hello["result"]["game"]

            save_list = request("save-list", "core.save.list")
            assert save_list["ok"] is True, save_list
            assert save_list["result"]["snapshots"] == []

            assert request("offline-edit", "set_gold", {"value": 100})["ok"] is False
            connect = request("connect", "connect")
            assert connect["ok"] is True
            assert connect["result"] == {"connected": True, "enabled": False, "gold": 0}
            updated = request("edit", "set_gold", {"value": 100})
            assert updated["ok"] and updated["result"]["gold"] == 100
            for index, invalid in enumerate((True, -1, 10000, 1.5, "100")):
                assert request(f"invalid-{index}", "set_gold", {"value": invalid})["ok"] is False
            assert request("after-invalid", "status")["result"]["gold"] == 100

            enabled = request("enable", "set_enabled", {"value": True})
            assert enabled["ok"] is True
            assert enabled["result"] == {"connected": True, "enabled": True, "gold": 100}

            disabled = request("disable", "disable_all")
            assert disabled["ok"] is True
            assert disabled["result"] == {"connected": True, "enabled": False, "gold": 100}

            profiles = request("profiles-list", "list_profiles")
            assert profiles["ok"] is True
            assert profiles["result"] == {"profiles": []}

            saved = request(
                "profiles-save",
                "save_profile",
                {
                    "name": "default",
                    "shortcuts": {"_layoutVersion": 1, "toggleFeature": {"keyCode": 18, "modifiers": 2304, "keyLabel": "1"}},
                },
            )
            assert saved["ok"] is True
            assert [row["name"] for row in saved["result"]["profiles"]] == ["default"]

            assert request("enable-before-load", "set_enabled", {"value": True})["result"]["enabled"] is True
            loaded = request("profiles-load", "load_profile", {"name": "default"})
            assert loaded["ok"] is True
            assert loaded["result"]["enabled"] is False
            assert loaded["result"]["shortcuts"] == {
                "_layoutVersion": 1,
                "toggleFeature": {"keyCode": 18, "modifiers": 2304, "keyLabel": "1"},
            }

            diagnostics = request("diag", "diagnostics")
            assert diagnostics["ok"] is True
            assert [check["id"] for check in diagnostics["result"]["diagnostics"]["checks"]] == [
                "backend_session",
                "profile_store",
            ]
            assert diagnostics["result"]["diagnostics"]["checks"][1]["detailArguments"] == ["1"]

            deleted = request("profiles-delete", "delete_profile", {"name": "default"})
            assert deleted["ok"] is True
            assert deleted["result"] == {"profiles": []}

            status = request("status", "status")
            assert status["ok"] is True
            assert status["result"] == {"connected": True, "enabled": False, "gold": 100}
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)

    with tempfile.TemporaryDirectory(prefix="mgt-packaged-debugger-") as temporary:
        project = Path(temporary) / "project"
        create_project(project)
        shutil.copytree(
            ROOT / "Backend/debugger", project / "Backend/debugger", ignore=shutil.ignore_patterns("__pycache__")
        )
        app_data = json.loads((ROOT / "app.json").read_text(encoding="utf-8"))
        app_data["modules"] = [MODULE_ID]
        (project / "app.json").write_text(json.dumps(app_data), encoding="utf-8")
        manifest_path = project / "Modules" / MODULE_ID / "module.json"
        manifest_data = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest_data["buildRequirements"]["lldbPython"] = True
        manifest_data["buildRequirements"]["processTimeWarp"] = True
        manifest_path.write_text(json.dumps(manifest_data), encoding="utf-8")
        contents = Path(temporary) / "Contents"
        backend = contents / "Resources/Backend"
        source = (ROOT / "build.sh").read_text()
        stage_line = '"$PYTHON" "$PACKAGE_APP" stage-runtime "$NORMALIZED_MANIFEST" "$ROOT" "${CONTENTS}/Resources"'
        assert stage_line in source, "build.sh must stage backend through Tools/package_app.py stage-runtime"
        selection_manifest = Path(temporary) / "selection.json"
        selection_json = subprocess.check_output(
            [sys.executable, str(project / "Tools/product_support.py"), MODULE_ID],
            cwd=project,
            text=True,
        )
        selection_manifest.write_text(selection_json, encoding="utf-8")
        subprocess.run(
            ["bash", "-eu", "-c", stage_line],
            env={
                **os.environ,
                "PYTHON": sys.executable,
                "PACKAGE_APP": str(project / "Tools/package_app.py"),
                "NORMALIZED_MANIFEST": str(selection_manifest),
                "ROOT": str(project),
                "CONTENTS": str(contents),
            },
            check=True,
        )
        imported = subprocess.run(
            [
                sys.executable,
                "-I",
                "-c",
                """
import pathlib, sys
backend = pathlib.Path(sys.argv[1]).resolve()
sys.path.insert(0, str(backend))
import debugger.lldb_time_warp as driver
assert pathlib.Path(driver.__file__).resolve() == backend / 'debugger/lldb_time_warp.py'
assert 'lldb' not in sys.modules, 'Importing a packaged driver should not attach or load LLDB'
""",
                str(backend),
            ],
            cwd=temporary,
            text=True,
            capture_output=True,
        )
        assert imported.returncode == 0, imported.stdout + "\n" + imported.stderr


if __name__ == "__main__":
    test_reference_module_manifest_bindings_and_purity()
    test_packaged_module_runtime_staging_and_debugger_imports()
    test_host_copy_uses_the_explicit_runtime_layout()
    print("core_module_packaging_contract_ok")
