"""Run the real build-manifest validator without the top-level Backend or imports."""

from itertools import combinations
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from reference_module_project import MODULE_ID, ROOT, create_swift_project, stage_project, tool

sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries


def validate(checkout, *arguments, save_contract=False):
    # -I disables the script path and environment; add only our copied tools.
    setup = """
from pathlib import Path
import sys
assert not Path("Backend").exists()
assert not list(Path("Modules").glob("*/backend"))
assert not list(Path("Modules").glob("*/tests"))
sys.path.insert(0, str(Path("Tools").resolve()))
import validate_game_module
status = validate_game_module.main(sys.argv[1:])
"""
    check_imports = """
assert not any(name.partition(".")[0] in {"core", "games", "debugger"} for name in sys.modules)
raise SystemExit(status)
"""
    code = setup + (SAVE_CONTRACT if save_contract else "") + check_imports
    return subprocess.run([sys.executable, "-I", "-B", "-S", "-c", code, *arguments],
                          cwd=checkout, capture_output=True, text=True, timeout=20)


SAVE_CONTRACT = """
import json
from manifest_contract import GameModuleManifest, ManifestError

source = Path("save-contract-input.json")
root = {
    "id": "main",
    "path": "~/Library/Application Support/Example Game",
    "include": ["Profile*.sav", "activeProfile", "saveinfo"],
}
provider = "games.example.save_provider:ExampleProvider"
base = {
    "id": "example",
    "displayName": "Example Game",
    "protocolVersion": 1,
    "buildRequirements": {"swiftWorker": True},
    "targetApplication": {"processName": "Example Game", "bundleIdentifier": "com.example.game"},
}
save = {"roots": [root], "hotBackup": True,
        "restorePolicy": "hotPreferred", "stagedRestore": True}


def load(raw):
    source.write_text(json.dumps(raw), encoding="utf-8")
    return GameModuleManifest.load(source)


manifest = load(dict(base, saveManagement=save))
spec = manifest.save_management
assert spec.hot_backup is True and spec.restore_policy == "hotPreferred" and spec.staged_restore is True
assert len(spec.roots) == 1
assert (spec.roots[0].id, spec.roots[0].path, spec.roots[0].include) == (
    root["id"], root["path"], tuple(root["include"]))
public = {"supported": True, "hotBackup": True, "restorePolicy": "hotPreferred", "stagedRestore": True}
assert manifest.public_metadata()["saveManagement"] == public
defaults = load(dict(base, saveManagement={"roots": [root], "stagedRestore": True}))
assert defaults.public_metadata()["saveManagement"] == public
manifest = load(base)
assert manifest.save_management is None and "saveManagement" not in manifest.public_metadata()

for label, overrides, reason in (
    ("invalid root ID", {"roots": [dict(root, id="Bad-ID")]}, "root id must be a lowercase safe identifier"),
    ("duplicate root", {"roots": [root, root]}, "root ids must be unique"),
    ("empty includes", {"roots": [dict(root, include=[])]}, "root include must be a non-empty array"),
    ("parent include", {"roots": [dict(root, include=["../Profile1.sav"])]}, "patterns must stay inside"),
    ("absolute include", {"roots": [dict(root, include=["/tmp/Profile1.sav"])]}, "patterns must stay inside"),
    ("retired provider", {"provider": provider}, "provider is a retired Python adapter field"),
    ("integer hotBackup", {"hotBackup": 1}, "hotBackup must be boolean"),
    ("string stagedRestore", {"stagedRestore": "yes"}, "stagedRestore must be boolean"),
    ("unknown restorePolicy", {"restorePolicy": "alwaysHot"}, "restorePolicy must be hotPreferred"),
):
    try:
        load(dict(base, saveManagement=dict(save, **overrides)))
    except ManifestError as error:
        assert reason in str(error), (label, str(error))
    else:
        raise AssertionError(f"{label}: accepted invalid saveManagement")
"""


with tempfile.TemporaryDirectory(prefix="mgt-passive-validation-") as temporary:
    checkout = Path(temporary)
    for name in ("Info.plist", "app.json"):
        shutil.copy2(ROOT / name, checkout / name)
    for directory in ("Tools", "Modules", "Resources/Localization"):
        for source in source_tree_entries(ROOT, ROOT / directory):
            relative = source.relative_to(ROOT)
            if directory == "Modules" and len(relative.parts) > 2 and relative.parts[2] in {"backend", "tests"}:
                continue
            destination = checkout / relative
            destination.parent.mkdir(exist_ok=True, parents=True)
            shutil.copy2(source, destination)

    good = validate(checkout, "--all", "--json", save_contract=True)
    assert good.returncode == 0, good.stderr
    manifest = json.loads(good.stdout)
    native = checkout / "native-module-validator"
    swift_tool = checkout / "Tools"
    support = swift_tool / "BuildSupport"
    subprocess.run(
        ["swiftc", *sorted((swift_tool / "BindingGenerator").glob("*.swift")),
         *(support / f"{name}.swift" for name in ("Manifest", "MetadataJSON", "SupportedBuild", "BuildManifest")),
         "-o", native], check=True, timeout=90,
    )

    def native_validate(*arguments):
        return subprocess.run([native, "--validate-source", checkout, *arguments],
                              capture_output=True, text=True, timeout=20)

    native_good = native_validate("--all", "--json")
    assert native_good.returncode == 0, native_good.stderr
    assert json.loads(native_good.stdout) == manifest
    declarations = {path.parent.name: path for path in (checkout / "Modules").glob("*/module.json")}
    assert [module["id"] for module in manifest] == sorted(declarations)
    assert {module["hostProtocolVersion"] for module in manifest} == {6}
    assert all(row["frontend"]["sourceDirectory"] for row in manifest)
    save_modules = {key for key, path in declarations.items() if json.loads(path.read_bytes()).get("saveManagement")}
    assert save_modules
    assert {row["id"] for row in manifest if row.get("saveManagement", {}).get("supported")} == save_modules

    # No legacy package or test fixture exists in this export. Stage every nonempty product combination.
    ids = sorted(declarations)
    selectors = [",".join(group) for size in range(1, len(ids)) for group in combinations(ids, size)] + ["all"]
    for selected in selectors:
        resources = checkout / "dist" / selected / "Contents/Resources"
        assert not stage_project(checkout, resources, selected).exists()
        plan = json.loads((checkout / "reference-selection.json").read_bytes())
        assert plan["swiftWorkerIDs"] == plan["moduleIDs"] and not plan["pythonModuleIDs"]
        for row in plan["modules"]:
            assert "backend" not in row
            packaged = resources / "Modules" / row["id"]
            expected = {"module.json": checkout / row["manifestPath"]}
            expected.update((asset["destination"], checkout / asset["source"]) for asset in row["appResources"])
            assert {p.relative_to(packaged).as_posix() for p in packaged.rglob("*") if p.is_file()} == expected.keys()
            for dest, src in expected.items():
                assert (packaged / dest).read_bytes() == src.read_bytes(), (selected, dest)
            assert set(row["buildRequirements"].get("luaScripts", ())) <= expected.keys()
    module_id = min(save_modules)
    path = declarations[module_id]
    app = checkout / "app.json"
    original = app.read_text(encoding="utf-8")
    assert '"schemaVersion": 1' in original
    try:
        for schema, succeeds in [
            ('"schemaVersion": 1.9', False),
            (r'"schemaVersion": 2, "\u0073chemaVersion": 1', True),
            ('"schemaVersion": 1, "schemaVersion": 2', False),
        ]:
            app.write_text(original.replace('"schemaVersion": 1', schema), encoding="utf-8")
            for arguments in ((module_id, "--json"), ("--all", "--json")):
                prior, migrated = validate(checkout, *arguments), native_validate(*arguments)
                assert (prior.returncode == 0) == (migrated.returncode == 0) == succeeds, (schema, migrated.stderr)
                if succeeds:
                    assert json.loads(migrated.stdout) == json.loads(prior.stdout)
    finally:
        app.write_text(original, encoding="utf-8")

    command_file = next(path.with_name("commands.json") for path in declarations.values()
                        if path.with_name("commands.json").is_file())
    command_bytes = command_file.read_bytes()
    try:
        invalid_command = json.loads(command_bytes)
        invalid_command[0]["timeoutSeconds"] = 0
        command_file.write_text(json.dumps(invalid_command), encoding="utf-8")
        for arguments in ((command_file.parent.name,), ("--all",)):
            assert validate(checkout, *arguments).returncode == native_validate(*arguments).returncode == 2
    finally:
        command_file.write_bytes(command_bytes)

    invalid = json.loads(path.read_bytes())
    invalid["protocolVersion"] = True
    path.write_text(json.dumps(invalid))
    result = validate(checkout, module_id)
    assert result.returncode == 2 and "protocolVersion must be a positive integer." in result.stderr, result
    assert native_validate(module_id).returncode == 2

    for non_object in ("[]", "null"):
        path.write_text(non_object)
        for rejected in (validate(checkout, module_id),
                         tool(checkout, "generate_game_binding.py", module_id, "--module-sources",
                              checkout / "generated", check=False)):
            assert rejected.returncode == 2 and rejected.stderr.strip() == "Game module manifest must be a JSON object.", rejected

# Staging must reject an obsolete selection without reading Python runtime sources
# or writing a partial App tree. Real Swift staging runs in the packaging contract.
with tempfile.TemporaryDirectory(prefix="mgt-passive-legacy-stage-") as temporary:
    root = Path(temporary)
    project = root / "source"
    create_swift_project(project)
    selection = json.loads(tool(project, "product_support.py", MODULE_ID).stdout)
    selection["pythonModuleIDs"] = [MODULE_ID]
    selection["swiftWorkerIDs"] = []
    plan = root / "legacy-plan.json"
    plan.write_text(json.dumps(selection), encoding="utf-8")
    resources = root / "Legacy.app/Contents/Resources"
    rejected = tool(project, "package_app.py", "stage-runtime", plan, project, resources, check=False)
    assert rejected.returncode != 0 and "requires a Swift worker" in rejected.stderr, rejected
    assert not resources.exists()

print("passive_module_validation_without_backend_ok")
