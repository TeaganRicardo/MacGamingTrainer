"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
from pathlib import Path
import shutil
import sys
import subprocess
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_swift_project, stage_project, tool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from package_app import app_build_identity


def test_build_identity_checkout_states():
    selection = {"id": MODULE_ID, "moduleIDs": [MODULE_ID]}
    with TemporaryDirectory(prefix="mgt-build-identity-") as temporary:
        base = Path(temporary).resolve()
        unknown = app_build_identity(base, selection)
        assert unknown["sourceRevision"] == unknown["sourceState"] == unknown["origin"] == "unknown"
        source = base / "source"
        source.mkdir()
        index_project(source)
        nested = source / "not-the-checkout-root"
        nested.mkdir()
        assert app_build_identity(nested, selection)["sourceRevision"] == "unknown"
        tracked = source / "tracked"
        tracked.write_text("one")
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        subprocess.run(["git", "-C", str(source), "-c", "user.name=fixture",
                        "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "-qm", "fixture"], check=True)
        clean = app_build_identity(source, selection)
        assert clean["sourceState"] == "clean" and len(clean["sourceRevision"]) in [40, 64]
        assert app_build_identity(source, selection) == clean
        tracked.write_text("two")
        dirty = app_build_identity(source, selection)
        assert dirty["sourceState"] == "dirty" and dirty["sourceRevision"] == clean["sourceRevision"]
        assert set(dirty) == {"sourceRevision", "sourceState", "origin", "productSelection", "moduleIDs"}
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        assert app_build_identity(source, selection)["sourceState"] == "dirty"
        subprocess.run(["git", "-C", str(source), "restore", "--source=HEAD", "--staged", "--worktree", "tracked"],
                       check=True)
        (source / "new-source").write_text("untracked")
        assert app_build_identity(source, selection)["sourceState"] == "dirty"


def index_project(checkout):
    subprocess.run(["git", "init", "-q", str(checkout)], check=True)
    subprocess.run(["git", "-C", str(checkout), "add", "-A"], check=True)


def declare_data(module, *names):
    path = module / "module.json"
    raw = json.loads(path.read_bytes())
    raw["appResources"].extend({"source": name, "destination": name} for name in names)
    path.write_text(json.dumps(raw))
    return raw


def test_indexed_file_replaced_by_directory():
    with TemporaryDirectory(prefix="mgt-input-file-type-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        name = "data/nested/fixture.json"
        declare_data(module, name)
        paths = (module / name, checkout / "Resources/Extra/nested/fixture.json")
        for path in paths:
            path.parent.mkdir(parents=True)
            path.write_text('{"fixture": true}\n', encoding="utf-8")

        resources = base / "Export.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / name).is_file()
        assert not (resources / "Backend").exists()

        index_project(checkout)
        paths[0].unlink()
        paths[0].mkdir()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and name in invalid.stderr, invalid.stderr

        paths[0].rmdir()
        paths[0].write_text('{"fixture": true}\n', encoding="utf-8")
        paths[1].unlink()
        paths[1].mkdir()
        invalid = tool(checkout, "package_app.py", "stage-source-tree", checkout,
                       checkout / "Resources/Extra", base / "export", check=False)
        assert invalid.returncode == 1 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.json" in invalid.stderr, invalid.stderr


def test_declared_lua_is_in_packaging_inventory():
    with TemporaryDirectory(prefix="mgt-input-declared-lua-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        manifest = module / "module.json"
        script = module / "scripts/fixture.lua"
        raw = declare_data(module, "scripts/fixture.lua")
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        index_project(checkout)
        script.parent.mkdir()
        script.write_text("-- inert fixture\n", encoding="utf-8")
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr
        assert "scripts/fixture.lua" in invalid.stderr
        subprocess.run(["git", "-C", str(checkout), "add", str(script)], check=True)
        tool(checkout, "validate_game_module.py", MODULE_ID)
        resources = base / "Indexed.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "scripts/fixture.lua").read_bytes() == script.read_bytes()

        raw["buildRequirements"]["luaScripts"] = ["other.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "appResources destination" in invalid.stderr, invalid.stderr

        excluded = module / "__pycache__/fixture.lua"
        excluded.parent.mkdir()
        excluded.write_text("-- excluded fixture\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(checkout), "add", "-f", str(excluded)], check=True)
        raw["appResources"][-1]["source"] = "__pycache__/fixture.lua"
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr


def test_swift_build_data_does_not_require_a_python_package():
    with TemporaryDirectory(prefix="mgt-input-swift-data-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        payload = module / "data/fixture.json"
        payload.parent.mkdir()
        payload.write_bytes(b'{"fixture": true}\n')
        lua = module / "runtime/resident.lua"
        lua.parent.mkdir()
        lua.write_bytes(b"-- inert fixture\n")
        raw = declare_data(module, "data/fixture.json", "runtime/resident.lua")
        raw["buildRequirements"]["luaScripts"] = ["runtime/resident.lua"]
        manifest = module / "module.json"
        manifest.write_text(json.dumps(raw))
        index_project(checkout)

        for key, value, reason in (("lldbPython", True, "lldbPython is no longer supported"),
                                   ("swiftWorker", False, "swiftWorker must be true")):
            changed = {**raw, "buildRequirements": {**raw["buildRequirements"], key: value}}
            manifest.write_text(json.dumps(changed))
            rejected = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr
        for change, reason in (({"backend": {"sourceDirectory": "backend", "adapter": "games.fake:Adapter"}}, "backend is retired"),
                               ({"saveManagement": {**raw["saveManagement"], "provider": None}}, "saveManagement.provider")):
            manifest.write_text(json.dumps({**raw, **change}))
            rejected = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr

        manifest.write_text(json.dumps(raw))
        plan = json.loads(tool(checkout, "product_support.py", MODULE_ID).stdout)
        assert plan["pythonModuleIDs"] == [] and plan["swiftWorkerIDs"] == [MODULE_ID]
        assert "backend" not in plan["modules"][0]
        resources = base / "Swift.app/Contents/Resources"
        assert not stage_project(checkout, resources).exists()
        shipped = resources / "Modules" / MODULE_ID
        for path in (payload, lua):
            assert (shipped / path.relative_to(module)).read_bytes() == path.read_bytes()
        payload.unlink()
        invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and payload.name in invalid.stderr, invalid.stderr


def test_command_codegen_without_legacy_backend() -> None:
    """Run the generator with no Backend and no module adapter Python packages."""
    with TemporaryDirectory(prefix="mgt-cmd-json-") as tmp:
        bare = Path(tmp)
        tools = bare / "Tools"
        tools.mkdir()
        for name in ("generate_module_commands.py", "module_inventory.py", "command_metadata.py"):
            shutil.copyfile(ROOT / "Tools" / name, tools / name)
        modules = bare / "Modules"
        sources = [*sorted((ROOT / "Modules").glob("*/module.json")),
                   ROOT / "ContractFixtures/reference_module/module.json"]
        checked_in = {}
        for manifest in sources:
            raw = json.loads(manifest.read_text())
            module = modules / raw["id"]
            frontend = Path(raw["frontend"]["sourceDirectory"])
            filename = raw["commandContract"]["enumName"] + ".generated.swift"
            target = module / frontend / "Generated" / filename
            target.parent.mkdir(parents=True)
            checked_in[target] = (manifest.parent / frontend / "Generated" / filename).read_bytes()
            shutil.copyfile(manifest, module / "module.json")
            shutil.copyfile(manifest.with_name("commands.json"), module / "commands.json")
            locale_files = {f'{raw["id"]}.{language}.json' for language in ("zh-CN", "en")}
            for asset in raw.get("appResources", ()):
                if asset["destination"] in locale_files:
                    locale = Path(asset["source"])
                    (module / locale).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(manifest.parent / locale, module / locale)
        assert not (bare / "Backend").exists() and not list(modules.rglob("*.py"))

        def generate(*args):
            return subprocess.run([sys.executable, "-I", "-B", tools / "generate_module_commands.py", *args],
                                  cwd=bare, capture_output=True, text=True)

        result = generate("--all")
        assert result.returncode == 0, result.stderr
        assert {path: path.read_bytes() for path in checked_in} == checked_in
        assert generate("--check").returncode == 0

        # Reject obsolete executable metadata in every module, including shipping ones.
        other = next(path for path in modules.glob("*/module.json") if path.parent.name != MODULE_ID)
        original = other.read_bytes()
        raw = json.loads(original)
        raw["commandContract"]["metadata"] = f"games.{other.parent.name}.contract:commands"
        other.write_text(json.dumps(raw), encoding="utf-8")
        rejected = generate("--check")
        assert rejected.returncode == 2 and "metadata must be commands.json" in rejected.stderr, rejected
        other.write_bytes(original)

        metadata = modules / MODULE_ID / "commands.json"
        rows = json.loads(metadata.read_text())
        rows[0]["supportsOfflineIntent"] = True  # status is not trusted-target-only.
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require a trusted target" in invalid.stderr, invalid
        metadata.unlink()
        missing = generate("--all")
        assert missing.returncode == 2 and "commands.json" in missing.stderr, missing


if __name__ == "__main__":
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    test_swift_build_data_does_not_require_a_python_package()
    test_command_codegen_without_legacy_backend()
    print("build_input_contract_ok")
