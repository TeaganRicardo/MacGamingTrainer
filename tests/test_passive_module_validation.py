"""Run the real build-manifest validator without the top-level Backend or imports."""

from itertools import combinations
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from reference_module_project import ROOT, stage_project, tool

sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries
from manifest_contract import HOST_PROTOCOL_VERSION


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
    "packVersion": "1.0.0",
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
assert manifest.pack_version == "1.0.0" and "packVersion" not in manifest.public_metadata()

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
    subprocess.run(
        ["bash", checkout / "Tools/compile_binding_tool.sh", "--compile", native, "MGTModuleValidator"],
        check=True, timeout=90,
    )

    def native_validate(*arguments):
        return subprocess.run([native, "--validate-source", checkout, *arguments],
                              capture_output=True, text=True, timeout=20)

    native_good = native_validate("--all", "--json")
    assert native_good.returncode == 0, native_good.stderr
    assert json.loads(native_good.stdout) == manifest
    declarations = {path.parent.name: path for path in (checkout / "Modules").glob("*/module.json")}
    assert [module["id"] for module in manifest] == sorted(declarations)
    assert {module["hostProtocolVersion"] for module in manifest} == {HOST_PROTOCOL_VERSION}
    legacy_ids = {game for game, path in declarations.items() if "frontend" in json.loads(path.read_bytes())}
    assert {row["id"] for row in manifest if "frontend" in row} == legacy_ids
    for row in manifest:
        if row["id"] in legacy_ids:
            assert row["frontend"]["sourceDirectory"]
        else:
            assert row["buildRequirements"]["minimumMacOS"] and "architectures" in row["buildRequirements"]
    save_modules = {key for key, path in declarations.items() if json.loads(path.read_bytes()).get("saveManagement")}
    assert save_modules
    assert {row["id"] for row in manifest if row.get("saveManagement", {}).get("supported")} == save_modules

    # The scripted-peer layout starts with a normalized build manifest, whose
    # public Save projection has no roots. Its binding must still come from
    # the validated source declaration rather than validating the projection.
    module_id = min(save_modules)
    fixture_layout = checkout / "fixture-layout"
    if module_id in legacy_ids:
        fixture = json.loads(subprocess.check_output(
            [native, "--fixture-layout", ROOT, fixture_layout, module_id], text=True,
        ))
        swift_module = next(row["frontend"]["swiftModule"] for row in manifest if row["id"] == module_id)
        assert [row[0] for row in fixture["modules"]] == ["TrainerCore", swift_module]
        generated = (fixture_layout / swift_module / "GameBinding.generated.swift").read_text()
        assert "swiftWorker: false" in generated and "supportsSaveManagement: true" in generated
    else:
        # Pure modules have no scripted-peer SwiftUI target. The Core-only
        # fixture graph is real; asking it to compile a pure pack as a game
        # frontend must fail. Save metadata remains validated below and by
        # the actual standalone manifest/descriptor journeys.
        fixture = json.loads(subprocess.check_output([native, "--fixture-layout", ROOT, fixture_layout], text=True))
        assert [row[0] for row in fixture["modules"]] == ["TrainerCore"]
        refused = subprocess.run([native, "--fixture-layout", ROOT, fixture_layout, module_id], capture_output=True, text=True)
        assert refused.returncode == 1 and "swiftModule" in refused.stderr, refused

    # Only the Core source and a tiny probe compile here. Neither Bundle/App
    # packaging, Git nor Tools are needed to normalize module metadata.
    core = checkout / "core-manifest-probe"
    subprocess.run([
        "swiftc", "-swift-version", "6", "-strict-concurrency=targeted", "-warnings-as-errors",
        ROOT / "Sources/Core/Runtime/ModuleManifestContract.swift",
        ROOT / "tests/fixtures/swift/ModuleManifestContractProbe.swift", "-o", core,
    ], check=True, timeout=60)
    projected = json.loads(subprocess.check_output([core, *declarations.values()]))
    fields = {"id", "displayName", "packVersion", "protocolVersion", "hostProtocolVersion", "targetApplication", "saveManagement"}
    assert sorted(projected, key=lambda row: row["id"]) == [
        {key: value for key, value in row.items() if key in fields} for row in manifest
    ]
    negative = checkout / "invalid-core.json"
    valid = json.loads(next(iter(declarations.values())).read_bytes())
    pack_versions = (None, 1, "", "1.0", "1.0.0.0", "01.0.0", "1.0.0-beta", " 1.0.0", "1.0.0\n")
    for patch, reason in (
        *(({"packVersion": value}, "packVersion") for value in pack_versions),
        ({"protocolVersion": True}, "protocolVersion"),
        ({"targetApplication": {"processName": "Target", "executablePathSuffix": "../escape"}}, "executablePathSuffix"),
        ({"saveManagement": {"roots": []}}, "saveManagement.roots"),
    ):
        negative.write_text(json.dumps({**valid, **patch}))
        rejected = subprocess.run([core, negative], capture_output=True, text=True)
        assert rejected.returncode == 2 and reason in rejected.stderr, rejected

    # Alter the single declaration in this disposable export, without editing
    # either Python or Swift generation/manifest code. Both metadata paths and
    # the actual frontend/Worker binding outputs must see the same new version.
    owner = checkout / "Tools/BuildSupport/ModuleManifestContract.swift"
    original_owner = owner.read_text()
    old_literal = f"static let hostProtocolVersion = {HOST_PROTOCOL_VERSION}"
    new_version = HOST_PROTOCOL_VERSION + 1
    assert original_owner.count(old_literal) == 1
    owner.write_text(original_owner.replace(old_literal, f"static let hostProtocolVersion = {new_version}"))
    try:
        alternate = checkout / "alternate-native-validator"
        subprocess.run([
            "bash", checkout / "Tools/compile_binding_tool.sh", "--compile", alternate, "MGTModuleValidator",
        ], check=True, timeout=90)
        id_ = next(iter(declarations))
        prior = validate(checkout, id_, "--json")
        migrated = subprocess.check_output([alternate, "--validate-source", checkout, id_, "--json"], text=True)
        assert prior.returncode == 0 and json.loads(prior.stdout) == json.loads(migrated)
        assert json.loads(migrated)["hostProtocolVersion"] == new_version
        module = declarations[id_].parent
        raw = json.loads(declarations[id_].read_bytes())
        cases = [("worker", module / "worker", f"hostProtocolVersion: {new_version}")]
        frontend = raw.get("frontend")
        if frontend is not None:
            cases.insert(0, ("frontend", module / frontend["sourceDirectory"],
                            f"expectedHostProtocolRange: BackendHostProtocolRange(minimum: {new_version}, maximum: {new_version})"))
        for label, target, needle in cases:
            # This passive export intentionally omits shared backend sources,
            # but the generator still emits its normal binding and metadata.
            output = checkout / f"alternate-{label}"
            name = (frontend["swiftModule"] + ("Worker" if label == "worker" else "")) if frontend is not None else "IndependentWorker"
            if label == "worker":
                for relative in (
                    "Sources/Core/Runtime/BackendWire.swift", "Sources/Core/Runtime/WorkbenchState.swift",
                    "Sources/Core/Runtime/TrainerTargetExecutable.swift",
                    "Sources/Core/Save/TrainerSaveRequest.swift",
                ):
                    target_source = checkout / relative
                    target_source.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(ROOT / relative, target_source)
                (checkout / "Sources/Backend").mkdir(exist_ok=True)
            subprocess.run([alternate, checkout, output, name, target], check=True, timeout=20)
            filename = "WorkerBinding.swift" if label == "worker" else "GameBinding.generated.swift"
            assert needle in (output / filename).read_text()
    finally:
        owner.write_text(original_owner)

    # Stage every legacy App combination while it still exists, plus the
    # real default selection. Independently built packs may not be smuggled
    # into that App. Their bytes are checked in the pack artifact contract.
    ids = sorted(legacy_ids)
    selectors = [",".join(group) for size in range(1, len(ids)) for group in combinations(ids, size)] + ["all", ":core"]
    for game in declarations.keys() - legacy_ids:
        refused = tool(checkout, "product_support.py", game, check=False)
        assert refused.returncode == 2 and "standalone pack has no bundled App frontend" in refused.stderr, refused
    for selected in selectors:
        resources = checkout / "dist" / selected / "Contents/Resources"
        assert not stage_project(checkout, resources, selected).exists()
        plan = json.loads((checkout / "reference-selection.json").read_bytes())
        assert plan["swiftWorkerIDs"] == plan["moduleIDs"] and not plan["pythonModuleIDs"]
        if not plan["moduleIDs"]:
            assert not list(resources.glob("Modules/**/*"))
        for row in plan["modules"]:
            assert "backend" not in row
            packaged = resources / "Modules" / row["id"]
            expected = {"module.json": checkout / row["manifestPath"]}
            expected.update((asset["destination"], checkout / asset["source"]) for asset in row["appResources"])
            assert {p.relative_to(packaged).as_posix() for p in packaged.rglob("*") if p.is_file()} == expected.keys()
            for dest, src in expected.items():
                assert (packaged / dest).read_bytes() == src.read_bytes(), (selected, dest)
            assert set(row["buildRequirements"].get("luaScripts", ())) <= expected.keys()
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
    command_manifest = command_file.with_name("module.json")
    manifest_bytes = command_manifest.read_bytes()
    try:
        for timeout in (0, 1e-12, 86_400.1, 1e30):
            invalid_command = json.loads(command_bytes)
            invalid_command[0]["timeoutSeconds"] = timeout
            command_file.write_text(json.dumps(invalid_command), encoding="utf-8")
            for arguments in ((command_file.parent.name,), ("--all",)):
                assert validate(checkout, *arguments).returncode == native_validate(*arguments).returncode == 2
        invalid_command = json.loads(command_bytes)
        invalid_command[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False, supportsOfflineIntent=True)
        command_file.write_text(json.dumps(invalid_command), encoding="utf-8")
        assert validate(checkout, command_file.parent.name).returncode == native_validate(command_file.parent.name).returncode == 2
        command_file.write_bytes(command_bytes)
        for timeout in (1e-12, 86_400.1, 1e30):
            invalid_manifest = json.loads(manifest_bytes)
            invalid_manifest["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(invalid_manifest), encoding="utf-8")
            assert validate(checkout, command_file.parent.name).returncode == native_validate(command_file.parent.name).returncode == 2
        command_manifest.write_bytes(manifest_bytes)
        for timeout in (1e-9, 12.5, 86_400):
            valid_command = json.loads(command_bytes)
            valid_command[0]["timeoutSeconds"] = timeout
            command_file.write_text(json.dumps(valid_command), encoding="utf-8")
            valid_manifest = json.loads(manifest_bytes)
            valid_manifest["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(valid_manifest), encoding="utf-8")
            assert validate(checkout, command_file.parent.name).returncode == native_validate(command_file.parent.name).returncode == 0
    finally:
        command_file.write_bytes(command_bytes)
        command_manifest.write_bytes(manifest_bytes)

    declared = path.read_bytes()
    for value in pack_versions:
        path.write_text(json.dumps({**json.loads(declared), "packVersion": value}))
        for rejected in (validate(checkout, module_id), native_validate(module_id)):
            assert rejected.returncode == 2 and "packVersion" in rejected.stderr, (value, rejected)
    invalid = json.loads(declared)
    del invalid["packVersion"]
    path.write_text(json.dumps(invalid))
    for rejected in (validate(checkout, module_id), native_validate(module_id)):
        assert rejected.returncode == 2 and "packVersion" in rejected.stderr, rejected
    invalid = json.loads(declared)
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

print("passive_module_validation_without_backend_ok")
