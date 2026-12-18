"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
import os
import plistlib
from pathlib import Path
import shutil
import sys
import subprocess
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_swift_project, stage_project, tool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from package_app import app_build_identity


def test_app_asset_catalog_reuse():
    with TemporaryDirectory(prefix="mgt-assets-") as temporary:
        root = Path(temporary)
        count = root / "actool.calls"
        actool = root / "actool"
        actool.write_text(f"#!{sys.executable}\n" + """
import os
from pathlib import Path
import plistlib
import sys

catalog = Path(sys.argv[1])
def arg(option):
    return sys.argv[sys.argv.index(option) + 1]

with Path(os.environ["ACTOOL_CALLS"]).open("a") as stream:
    stream.write("compile\\n")
data = (catalog / "Contents.json").read_bytes()
compiled = Path(arg("--compile"))
(compiled / "Assets.car").write_bytes(data)
(compiled / "additional-resource").write_bytes(b"keep all actool outputs")
Path(arg("--output-partial-info-plist")).write_bytes(plistlib.dumps({
    "NSAccentColorName": arg("--accent-color"),
    "FixtureSDK": os.environ["SDKROOT"],
    "FixtureMinimum": arg("--minimum-deployment-target"),
}))
""")
        actool.chmod(0o755)
        cache = root / "cache"

        def build(name, inputs=b"same inputs", sdk="MacOSX.sdk", minimum="26.0", accent="AccentColor", cached=True):
            staging = root / name
            catalog = staging / "Assets.xcassets"
            catalog.mkdir(parents=True)
            (catalog / "Contents.json").write_bytes(inputs)
            resources = staging / "App.app/Contents/Resources"
            resources.mkdir(parents=True)
            info = staging / "partial.plist"
            env = dict(os.environ, ACTOOL_CALLS=str(count))
            env.pop("MGT_BUILD_APP_ASSET_CACHE_DIR", None)
            if cached:
                env["MGT_BUILD_APP_ASSET_CACHE_DIR"] = str(cache)
            run = subprocess.run(
                [sys.executable, ROOT / "Tools/app_asset_catalog.py", actool, catalog,
                 resources, info, root / sdk, minimum, accent],
                env=env, capture_output=True, text=True, check=True,
            )
            assert (resources / "Assets.car").read_bytes() == inputs
            assert (resources / "additional-resource").read_bytes() == b"keep all actool outputs"
            assert plistlib.loads(info.read_bytes()) == {
                "NSAccentColorName": accent, "FixtureSDK": str(root / sdk), "FixtureMinimum": minimum,
            }
            return run.stdout.strip()

        assert build("unified") == "MGT_APP_ASSET_CACHE miss"
        for diagnostic in ("diagnostic-a", "diagnostic-b", "diagnostic-c"):
            assert build(diagnostic) == "MGT_APP_ASSET_CACHE hit"
        assert count.read_text().splitlines() == ["compile"]

        assert build("new-asset", inputs=b"new bytes") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-sdk", sdk="MacOSX-next.sdk") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-deployment", minimum="27.0") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-accent", accent="Blue") == "MGT_APP_ASSET_CACHE miss"
        assert build("cold-release", cached=False) == ""
        assert count.read_text().splitlines() == ["compile"] * 6
        assert len(list(cache.iterdir())) == 5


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


def declare_backend_data(module):
    """Declare an inert data-only layout, not a Python fixture."""
    declaration = module / "module.json"
    raw = json.loads(declaration.read_text())
    raw["backend"] = {"sourceDirectory": "backend", "adapter": f"games.{MODULE_ID}.adapter:UnusedAdapter"}
    declaration.write_text(json.dumps(raw))
    (module / "backend").mkdir()


def test_indexed_file_replaced_by_directory():
    with TemporaryDirectory(prefix="mgt-input-file-type-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        declare_backend_data(module)
        paths = (
            module / "backend/nested/fixture.json",
            checkout / "Resources/Extra/nested/fixture.json",
        )
        for path in paths:
            path.parent.mkdir(parents=True)
            path.write_text('{"fixture": true}\n', encoding="utf-8")

        # Real directories in a standalone source export are traversal nodes.
        resources = base / "Export.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "backend/nested/fixture.json").is_file()
        assert not (resources / "Backend").exists()

        index_project(checkout)
        paths[0].unlink()
        paths[0].mkdir()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.json" in invalid.stderr, invalid.stderr

        paths[0].rmdir()
        paths[0].write_text('{"fixture": true}\n', encoding="utf-8")
        paths[1].unlink()
        paths[1].mkdir()
        invalid = tool(
            checkout, "package_app.py", "stage-source-tree", checkout,
            checkout / "Resources/Extra", base / "export", check=False,
        )
        assert invalid.returncode == 1 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.json" in invalid.stderr, invalid.stderr


def test_declared_lua_is_in_packaging_inventory():
    with TemporaryDirectory(prefix="mgt-input-declared-lua-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        declare_backend_data(module)
        manifest_path = module / "module.json"
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        index_project(checkout)
        script = module / "backend/scripts/fixture.lua"
        script.parent.mkdir()
        script.write_text("-- synthetic fixture\n", encoding="utf-8")

        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "buildRequirements.luaScripts" in invalid.stderr, invalid.stderr
        assert "packaging inventory" in invalid.stderr and "scripts/fixture.lua" in invalid.stderr, invalid.stderr

        subprocess.run(["git", "-C", str(checkout), "add", str(script)], check=True)
        tool(checkout, "validate_game_module.py", MODULE_ID)
        resources = base / "Indexed.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "backend/scripts/fixture.lua").read_bytes() == script.read_bytes()

        # Even indexed files excluded by runtime policy cannot be declared.
        excluded = module / "backend/__pycache__/fixture.lua"
        excluded.parent.mkdir()
        excluded.write_text("-- excluded fixture\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(checkout), "add", "-f", str(excluded)], check=True)
        raw["buildRequirements"]["luaScripts"] = ["__pycache__/fixture.lua"]
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "packaging inventory" in invalid.stderr, invalid.stderr


def test_swift_build_data_does_not_require_a_python_package():
    with TemporaryDirectory(prefix="mgt-input-swift-data-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        declare_backend_data(module)
        backend = module / "backend"
        payload = backend / "fixture.json"
        payload.write_bytes(b'{"fixture": true}\n')
        lua = backend / "resident.lua"
        lua.write_bytes(b"-- inert fixture\n")
        manifest_path = module / "module.json"
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        raw["buildRequirements"]["luaScripts"] = [lua.name]
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")

        index_project(checkout)
        raw["buildRequirements"]["swiftWorker"] = False
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        legacy = tool(checkout, "product_support.py", MODULE_ID, check=False)
        assert legacy.returncode == 2 and "must be a Python package" in legacy.stderr, legacy.stderr

        raw["buildRequirements"]["swiftWorker"] = True
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        tool(checkout, "validate_game_module.py", MODULE_ID)
        plan = json.loads(tool(checkout, "product_support.py", MODULE_ID).stdout)
        assert plan["pythonModuleIDs"] == [] and plan["swiftWorkerIDs"] == [MODULE_ID]
        assert plan["modules"][0]["backend"]["files"] == [payload.name, lua.name]
        resources = base / "Swift.app/Contents/Resources"
        assert not stage_project(checkout, resources).exists()
        shipped = resources / "Modules" / MODULE_ID / "backend"
        assert (shipped / payload.name).read_bytes() == payload.read_bytes()
        assert (shipped / lua.name).read_bytes() == lua.read_bytes()

        # The legacy loader helper still requires a real package.
        importer = subprocess.run([
            sys.executable, "-I", "-B", "-c",
            "import json, sys; from pathlib import Path; sys.path.insert(0, 'Tools'); "
            "from manifest_contract import module_backend_directory; "
            "p = Path(sys.argv[1]); module_backend_directory(p, json.loads(p.read_bytes()))",
            str(manifest_path),
        ], cwd=checkout, text=True, capture_output=True)
        assert importer.returncode != 0 and "must be a Python package" in importer.stderr, importer.stderr

        payload.unlink()
        invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr, invalid.stderr
        assert payload.name in invalid.stderr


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

        # The synthetic Reference sentinel does not relax other module manifests.
        other = next(path for path in modules.glob("*/module.json") if path.parent.name != MODULE_ID)
        original = other.read_bytes()
        raw = json.loads(original)
        raw["commandContract"]["metadata"] = "commands.json"
        other.write_text(json.dumps(raw), encoding="utf-8")
        rejected = generate("--check")
        assert rejected.returncode == 2 and "metadata must look like" in rejected.stderr, rejected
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
    test_app_asset_catalog_reuse()
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    test_swift_build_data_does_not_require_a_python_package()
    test_command_codegen_without_legacy_backend()
    print("build_input_contract_ok")
