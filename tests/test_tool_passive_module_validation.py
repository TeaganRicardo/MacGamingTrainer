"""Run the real build-manifest validator without the top-level Backend or imports."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from reference_module_project import ROOT, tool

sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries
from fixture_worker_build import stage_worker_runtime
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
    for directory in ("Tools", "Resources/Localization"):
        for source in source_tree_entries(ROOT, ROOT / directory):
            relative = source.relative_to(ROOT)
            destination = checkout / relative
            destination.parent.mkdir(exist_ok=True, parents=True)
            shutil.copy2(source, destination)

    # Two representative source-only declarations prove --all, identity and
    # version/negative paths without exporting every real game's source. The
    # production current-tree declaration check is now separate.
    template = ROOT / "ContractFixtures/reference_pack"
    first = checkout / "Modules/reference_pack"
    shutil.copytree(template, first)
    second = checkout / "Modules/reference_other"
    shutil.copytree(template, second)
    for file in second.rglob("*"):
        if file.is_file():
            value = file.read_text()
            value = (value.replace("reference_pack", "reference_other")
                     .replace("reference-pack", "reference-other")
                     .replace("referencePack", "referenceOther")
                     .replace("Reference Pack", "Reference Other"))
            file.write_text(value)
            file.rename(file.with_name(file.name.replace("reference_pack", "reference_other")))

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
    assert all("frontend" not in row for row in manifest)
    for row in manifest:
        assert row["buildRequirements"]["minimumMacOS"] and "architectures" in row["buildRequirements"]
    save_modules = {key for key, path in declarations.items() if json.loads(path.read_bytes()).get("saveManagement")}
    assert save_modules
    assert {row["id"] for row in manifest if row.get("saveManagement", {}).get("supported")} == save_modules

    # Core-only selection and the rejection of an embedded independent
    # Worker are exercised by test_native_direct_inputs_and_worker_routes.
    module_id = min(save_modules)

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
        # This passive export intentionally omits the rest of the backend.
        # Its Worker still receives the changed protocol version.
        target = module / "worker"
        output = checkout / "alternate-worker"
        for relative in (
            "Sources/Core/Runtime/BackendWire.swift", "Sources/Core/Runtime/WorkbenchState.swift",
            "Sources/Core/Runtime/TrainerTargetExecutable.swift",
            "Sources/Core/Save/TrainerSaveRequest.swift",
        ):
            target_source = checkout / relative
            target_source.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / relative, target_source)
        (checkout / "Sources/Backend").mkdir(exist_ok=True)
        generate = [alternate, checkout, output, "IndependentWorker", target]
        subprocess.run(generate, check=True, timeout=20)
        binding = output / "WorkerBinding.swift"
        assert f"hostProtocolVersion: {new_version}" in binding.read_text()
        # A stale SwiftPM plan must never acknowledge a Worker while ignoring
        # future edits to one of its language tables. Refuse before touching output.
        planned = [*generate, "--localization-inputs", f"{id_}.en.json", f"{id_}.zh-CN.json"]
        subprocess.run(planned, check=True, timeout=20)
        prior_binding = binding.read_bytes()
        for inputs in ([], [planned[-2], "old/zh-CN"], ["old/en", planned[-1]]):
            stale = subprocess.run([*generate, "--localization-inputs", *inputs],
                                   capture_output=True, text=True, timeout=20)
            assert stale.returncode == 1 and "--disable-build-manifest-caching" in stale.stderr, stale
            assert binding.read_bytes() == prior_binding
        # A fresh plan with no language inputs must not lose the requirement
        # itself. A Workbench needs one destination per language, even without
        # control labels. Duplicate destinations are ambiguous at installation.
        declaration = declarations[id_]
        original_declaration = declaration.read_bytes()
        raw = json.loads(original_declaration)
        resources = raw["appResources"]
        english = next(r for r in resources if r["destination"] == planned[-2])
        other = [r for r in resources if r["destination"] not in planned[-2:]]
        try:
            for inventory in (other, "invalid", [*resources, english],
                              [*resources, dict(english, destination="./" + english["destination"])]):
                declaration.write_text(json.dumps({**raw, "appResources": inventory}))
                rejected = subprocess.run(generate, capture_output=True, text=True, timeout=20)
                assert rejected.returncode == 1 and "localization" in rejected.stderr, rejected
                assert binding.read_bytes() == prior_binding
            # An alias alone still names the destination used by the Pack.
            normalized = [dict(r, destination="./" + r["destination"]) for r in resources]
            declaration.write_text(json.dumps({**raw, "appResources": normalized}))
            subprocess.run(planned, check=True, timeout=20)
            # A selected Worker's declared language inputs follow the same
            # relative-source contract as the Pack, even if a noncanonical
            # spelling would happen to find a real table inside the module.
            for source, valid in (("./" + english["source"], True),
                                  ("worker/../" + english["source"], False),
                                  ("/" + english["source"], False)):
                changed = [dict(r, source=source) if r == english else r for r in resources]
                declaration.write_text(json.dumps(dict(raw, appResources=changed)))
                # SwiftPM omits invalid hints for unselected Workers. Even
                # with that exact plan the selected generator must refuse.
                selected_plan = planned if valid else [*planned[:-2], planned[-1]]
                strict = native_validate(id_, "--json")
                for command in (generate, selected_plan):
                    result = subprocess.run(command, capture_output=True, text=True, timeout=20)
                    if valid:
                        assert strict.returncode == result.returncode == 0, (strict, result)
                    else:
                        assert strict.returncode == 2 and "appResources.source" in strict.stderr, strict
                        assert result.returncode == 1 and "localization" in result.stderr, result
                        assert "--disable-build-manifest-caching" not in result.stderr, result
                        assert binding.read_bytes() == prior_binding
            no_workbench = dict(raw, appResources=other)
            no_workbench.pop("hostCapabilities")
            declaration.write_text(json.dumps(no_workbench))
            subprocess.run([*generate, "--localization-inputs"], check=True, timeout=20)
        finally:
            declaration.write_bytes(original_declaration)
        # The Pack reads @supportedBuild from the evidence directory. A
        # same-named literal folder must never satisfy the dependency instead.
        alias = "@supportedBuild/English.json"
        redirected = [dict(r, source=alias) if r == english else r for r in resources]
        shadow = module / alias
        shadow.parent.mkdir()
        english_bytes = (module / english["source"]).read_bytes()
        shadow.write_bytes(english_bytes)
        previous_plan = [*planned[:-2], alias, planned[-1]]
        try:
            declaration.write_text(json.dumps(dict(raw, appResources=redirected)))
            missing_build = subprocess.run([*planned[:-2], planned[-1]], capture_output=True, text=True, timeout=20)
            assert missing_build.returncode == 1 and "supportedBuild.referenceDirectory" in missing_build.stderr, missing_build
            for directory in ("evidence/current", "evidence/replacement"):
                table = module / directory / "English.json"
                table.parent.mkdir(parents=True)
                table.write_bytes(english_bytes)
                supported = {"referenceDirectory": f"./{directory}/."}
                declaration.write_text(json.dumps(dict(raw, appResources=redirected, supportedBuild=supported)))
                stale = subprocess.run(previous_plan, capture_output=True, text=True, timeout=20)
                assert stale.returncode == 1 and "--disable-build-manifest-caching" in stale.stderr, stale
                assert binding.read_bytes() == prior_binding
                previous_plan = [*planned[:-2], f"{directory}/English.json", planned[-1]]
                shadow.write_text('{"entries":[]}')
                subprocess.run(previous_plan, check=True, timeout=20)
                shadow.write_bytes(english_bytes)
                table.write_text('{"entries":[]}')
                failed = subprocess.run(previous_plan, capture_output=True, text=True, timeout=20)
                assert failed.returncode == 1 and directory in failed.stderr, failed
                assert binding.read_bytes() == prior_binding
                table.write_bytes(english_bytes)
                subprocess.run(previous_plan, check=True, timeout=20)
            table.unlink()
            table.symlink_to(shadow)
            escaped = subprocess.run(previous_plan, capture_output=True, text=True, timeout=20)
            assert escaped.returncode == 1 and "supported localization" in escaped.stderr, escaped
            assert binding.read_bytes() == prior_binding
        finally:
            declaration.write_bytes(original_declaration)
        # This Worker has no command-level controls. Its two language tables
        # still have to be readable when SwiftPM requests its bindings.
        for table in planned[-2:]:
            path = module / table
            original_table = path.read_bytes()
            try:
                for invalid in ('{"entries":[]}', '{"entries":{"name":false}}',
                                '{"schemaVersion":true,"entries":{}}', '{"schemaVersion":1.0,"entries":{}}',
                                '{"schemaVersion":2,"entries":{}}',
                                '{"entries":{"name":"first","name":"second"}}',
                                r'{"entries":{"name":"first","na\u006de":"second"}}',
                                r'{"entries":{"\u00e9":"first","e\u0301":"second"}}',
                                '{"schemaVersion":1,"schemaVersion":1,"entries":{}}',
                                '{"extra":{"a":1,"a":2},"entries":{}}'):
                    path.write_text(invalid)
                    failed = subprocess.run(planned, capture_output=True, text=True, timeout=20)
                    assert failed.returncode == 1 and table in failed.stderr, failed
                    assert binding.read_bytes() == prior_binding
                # Only the declared Workbench in a SwiftPM plan uses the
                # loader's unique keys. The standalone CLI keeps the last key.
                path.write_text('{"entries":{},"entries":{"name":"Last"}}')
                subprocess.run(generate, check=True, timeout=20)
                duplicate = subprocess.run(planned, capture_output=True, text=True, timeout=20)
                assert duplicate.returncode == 1 and table in duplicate.stderr, duplicate
                assert binding.read_bytes() == prior_binding
                try:
                    declaration.write_text(json.dumps(dict(no_workbench, appResources=resources)))
                    subprocess.run(planned, check=True, timeout=20)
                finally:
                    declaration.write_bytes(original_declaration)
                path.write_text('{"extra":true,"entries":{"name":"Legacy"}}')
                subprocess.run(planned, check=True, timeout=20)
                path.write_bytes(b"\xef\xbb\xbf" + original_table)
                subprocess.run(planned, check=True, timeout=20)
            finally:
                path.write_bytes(original_table)
        subprocess.run(planned, check=True, timeout=20)
    finally:
        owner.write_text(original_owner)

    # No production game is bundled into the Core App. The independent
    # artifact contracts verify their resource bytes separately.
    for game in declarations:
        refused = tool(checkout, "product_support.py", game, check=False)
        assert refused.returncode == 2 and "standalone pack has no bundled App frontend" in refused.stderr, refused
    for selected in ("all", ":core"):
        resources = checkout / "dist" / selected / "Contents/Resources"
        plan_path = checkout / "core-selection.json"
        stage_worker_runtime(checkout, selected, resources, plan=plan_path)
        plan = json.loads(plan_path.read_bytes())
        assert plan["swiftWorkerIDs"] == plan["moduleIDs"] == [] and "pythonModuleIDs" not in plan
        assert not (resources / "Backend").exists() and not list(resources.glob("Modules/**/*"))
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
        invalid_command[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False,
                                  supportsOfflineIntent=True, pureObservation=False)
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
    for resources, expected in [
        (["workbench.json"], 0),
        (["missing.json"], 2),
        ({"workbench.json": True}, 2),
        (None, 2),
        (["workbench.json", "workbench.json"], 2),
    ]:
        declaration = json.loads(declared)
        declaration["hostCapabilities"]["residentResources"] = resources
        path.write_text(json.dumps(declaration))
        for result in (validate(checkout, module_id), native_validate(module_id)):
            assert result.returncode == expected, (resources, result.stderr)
            if expected:
                assert "residentResources" in result.stderr
    path.write_bytes(declared)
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
        rejected = validate(checkout, module_id)
        assert rejected.returncode == 2 and rejected.stderr.strip() == "Game module manifest must be a JSON object.", rejected
        assert native_validate(module_id).returncode == 2

print("passive_module_validation_without_backend_ok")
