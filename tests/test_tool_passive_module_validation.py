"""Exercise the production native validator and Worker binding in a source-only export."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from reference_module_project import ROOT

sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries
from manifest_contract import HOST_PROTOCOL_VERSION
from native_build_tool import native_run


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
        if file.is_file() and file.suffix != ".icns":
            value = file.read_text()
            value = (value.replace("reference_pack", "reference_other")
                     .replace("reference-pack", "reference-other")
                     .replace("referencePack", "referenceOther")
                     .replace("Reference Pack", "Reference Other"))
            file.write_text(value)
            file.rename(file.with_name(file.name.replace("reference_pack", "reference_other")))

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
    manifest = json.loads(native_good.stdout)
    declarations = {path.parent.name: path for path in (checkout / "Modules").glob("*/module.json")}
    assert [module["id"] for module in manifest] == sorted(declarations)
    assert {module["hostProtocolVersion"] for module in manifest} == {HOST_PROTOCOL_VERSION}
    assert all("frontend" not in row and "app" not in row for row in manifest)
    for row in manifest:
        assert row["buildRequirements"]["minimumMacOS"] and "architectures" in row["buildRequirements"]
    save_modules = {key for key, path in declarations.items() if json.loads(path.read_bytes()).get("saveManagement")}
    assert save_modules
    assert {row["id"] for row in manifest if row.get("saveManagement", {}).get("supported")} == save_modules

    # Exercise both CI routes without calling a module's own test entry point.
    def product_case(file, change, reason=None):
        target = first / file
        original = target.read_bytes()
        try:
            value = json.loads(original)
            change(value)
            target.write_text(json.dumps(value))
            for scope in (first.name, "--all"):
                result = native_validate(scope)
                if reason is None:
                    assert result.returncode == 0, result
                else:
                    assert result.returncode == 2 and reason in result.stderr, (scope, reason, result)
        finally:
            target.write_bytes(original)

    def common(plan):
        return next(s["groups"] for s in plan["sections"] if s["id"] == "common")

    def power(plan):
        return next(card for s in plan["sections"] for group in s["groups"]
                    for card in group.get("metrics", []) if card["id"] == "power")

    product_case("module.json", lambda m: m.update(app={}), "legacy module.json app")
    product_case("module.json", lambda m: m["hostCapabilities"].pop("sidebarIconResource"), "sidebarIconResource")
    product_case("workbench.json", lambda w: w["management"].pop("diagnostics"), "management.diagnostics")
    product_case("commands.json", lambda c: c.remove(next(r for r in c if r["name"] == "diagnostics")),
                    "diagnostics command")
    product_case("workbench.json", lambda w: common(w).append(common(w)[0]), "common needs")
    product_case("workbench.json", lambda w: common(w)[0]["rows"][0].update(kind="action"), "common needs")
    product_case("workbench.json", lambda w: common(w)[1]["rows"][0].update(id="speed"), "gameSpeed alone")
    product_case("workbench.json", lambda w: power(w).pop("resetTitle"), "power needs resetTitle")
    product_case("workbench.json", lambda w: power(w)["edit"]["percent"].pop("reset"), "multiplier reset")
    for meaning, factor, reason in (("relativeScale", False, "multiplier reset"),
                                    ("cappedScale", True, "multiplier reset"),
                                    ("addedPoints", False, None), ("absoluteProbability", True, None)):
        def without_reset(plan):
            card = power(plan)
            card.pop("resetTitle")
            card["edit"]["percent"] = dict(meaning=meaning, minimum=0, maximum=100, factor=factor)
        product_case("workbench.json", without_reset, reason)

    def stat_scale_without_reset(plan):
        card = power(plan)
        card["style"] = "stat"
        card.pop("resetTitle")
        card["edit"]["percent"] = dict(meaning="relativeScale", minimum=10, maximum=1000, factor=False)
    product_case("workbench.json", stat_scale_without_reset, "multiplier reset")

    def stat_scale_without_reset_title(plan):
        card = power(plan)
        card["style"] = "stat"
        card.pop("resetTitle")
        card["edit"]["percent"] = dict(meaning="relativeScale", minimum=10, maximum=1000, factor=False, reset=100)
    product_case("workbench.json", stat_scale_without_reset_title, "power needs resetTitle")

    def stat_scale_with_relative(plan):
        card = power(plan)
        card["style"] = "stat"
        card.pop("resetTitle")
        card["edit"]["percent"] = dict(meaning="relativeScale", minimum=10, maximum=1000, factor=False, reset=100)
        card["relative"] = dict(measurement="referencePack.power.help", resetTitle="host.control.reset",
                                clearTitle="referencePack.power", clear=dict(id="clearPower", action=dict(command="disable_all")))
    product_case("workbench.json", stat_scale_with_relative, None)

    for relative, reason in (("data_tools/generate.py", "tools/"), ("scripts/catalog.sh", "tools/"),
                             ("reference_pack.en.json", "presentation/Localization")):
        unexpected = first / relative
        unexpected.parent.mkdir(exist_ok=True)
        unexpected.touch()
        try:
            failed = native_validate(first.name)
            assert failed.returncode == 2 and reason in failed.stderr, failed
        finally:
            unexpected.unlink()

    # Core-only selection and the rejection of an embedded independent
    # Worker are exercised by test_native_direct_inputs_and_worker_routes.
    module_id = min(save_modules)

    # The native validator uses the same production Swift contract as Core.
    # Preserve save defaults and invalid root/flag cases without a Python mirror
    # or recompiling the identical contract in a standalone test-only executable.
    declaration = declarations[module_id]
    original_save_declaration = declaration.read_bytes()
    valid = json.loads(original_save_declaration)
    save = valid["saveManagement"]
    root = save["roots"][0]
    expected = {"supported": True, "hotBackup": True, "restorePolicy": "hotPreferred", "stagedRestore": True}
    assert next(row for row in manifest if row["id"] == module_id)["saveManagement"] == expected
    try:
        declaration.write_text(json.dumps({**valid, "saveManagement": {"roots": [root], "stagedRestore": True}}))
        assert json.loads(native_validate(module_id, "--json").stdout)["saveManagement"] == expected
        for overrides, reason in (
            ({"roots": []}, "saveManagement.roots"),
            ({"roots": [dict(root, id="Bad-ID")]}, "root IDs"),
            ({"roots": [root, root]}, "root IDs"),
            ({"roots": [dict(root, include=[])]}, "include"),
            ({"roots": [dict(root, include=["../Profile1.sav"])]}, "include pattern"),
            ({"roots": [dict(root, include=["/tmp/Profile1.sav"])]}, "include pattern"),
            ({"provider": "retired:Provider"}, "saveManagement.provider"),
            ({"hotBackup": 1}, "hotBackup"),
            ({"stagedRestore": "yes"}, "stagedRestore"),
            ({"restorePolicy": "alwaysHot"}, "restorePolicy"),
        ):
            declaration.write_text(json.dumps({**valid, "saveManagement": {**save, **overrides}}))
            rejected = native_validate(module_id)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected
        invalid = {**valid, "targetApplication": {"processName": "Target", "executablePathSuffix": "../escape"}}
        declaration.write_text(json.dumps(invalid))
        rejected = native_validate(module_id)
        assert rejected.returncode == 2 and "executablePathSuffix" in rejected.stderr, rejected
    finally:
        declaration.write_bytes(original_save_declaration)
    pack_versions = (None, 1, "", "1.0", "1.0.0.0", "01.0.0", "1.0.0-beta", " 1.0.0", "1.0.0\n")

    # Alter the single declaration in this disposable export, without editing
    # the binding generator. Native metadata and actual Worker bindings must
    # see the same new version.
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
        # The Python protocol view must follow the changed compiled owner too,
        # using only the exported tooling and no live checkout imports.
        protocol = subprocess.check_output([
            sys.executable, "-I", "-S", "-c",
            "import json, sys; sys.path.insert(0, sys.argv[1]); "
            "from manifest_contract import host_protocol; print(json.dumps(host_protocol()))",
            str(checkout / "Tools"),
        ], text=True, timeout=180)
        assert json.loads(protocol) == {"minimum": new_version, "maximum": new_version}
        id_ = next(iter(declarations))
        prior = json.loads(native_validate(id_, "--json").stdout)
        migrated = subprocess.check_output([alternate, "--validate-source", checkout, id_, "--json"], text=True)
        assert json.loads(migrated) == {**prior, "hostProtocolVersion": new_version}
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
        destinations = [f"{id_}.en.json", f"{id_}.zh-CN.json"]
        planned = [*generate, "--localization-inputs", *("presentation/Localization/" + name for name in destinations)]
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
        english = next(r for r in resources if r["destination"] == destinations[0])
        other = [r for r in resources if r["destination"] not in destinations]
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

    path = declarations[module_id]
    app = checkout / "app.json"
    original = app.read_text(encoding="utf-8")
    assert '"schemaVersion": 1' in original
    arguments = ((module_id, "--json"), ("--all", "--json"))
    independent_packs = {args: json.loads(native_validate(*args).stdout) for args in arguments}
    try:
        for schema, succeeds in [
            ('"schemaVersion": 1.9', False),
            (r'"schemaVersion": 2, "\u0073chemaVersion": 1', True),
            ('"schemaVersion": 1, "schemaVersion": 2', False),
        ]:
            app.write_text(original.replace('"schemaVersion": 1', schema), encoding="utf-8")
            # Standalone Pack validation is independent of the Core App schema.
            for args in arguments:
                result = native_validate(*args)
                assert result.returncode == 0 and json.loads(result.stdout) == independent_packs[args], (schema, result.stderr)
            # Only the actual Core product entry point owns the App schema.
            core = native_run(checkout, "product-selection", ":core", check=False)
            assert (core.returncode == 0) == succeeds, (schema, core.stderr)
            if not succeeds:
                assert "schemaVersion" in core.stderr, core.stderr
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
                assert native_validate(*arguments).returncode == 2
        invalid_command = json.loads(command_bytes)
        invalid_command[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False,
                                  supportsOfflineIntent=True, pureObservation=False)
        command_file.write_text(json.dumps(invalid_command), encoding="utf-8")
        assert native_validate(command_file.parent.name).returncode == 2
        command_file.write_bytes(command_bytes)
        for timeout in (1e-12, 86_400.1, 1e30):
            invalid_manifest = json.loads(manifest_bytes)
            invalid_manifest["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(invalid_manifest), encoding="utf-8")
            assert native_validate(command_file.parent.name).returncode == 2
        command_manifest.write_bytes(manifest_bytes)
        for timeout in (1e-9, 12.5, 86_400):
            valid_command = json.loads(command_bytes)
            valid_command[0]["timeoutSeconds"] = timeout
            command_file.write_text(json.dumps(valid_command), encoding="utf-8")
            valid_manifest = json.loads(manifest_bytes)
            valid_manifest["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(valid_manifest), encoding="utf-8")
            assert native_validate(command_file.parent.name).returncode == 0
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
        result = native_validate(module_id)
        assert result.returncode == expected, (resources, result.stderr)
        if expected:
            assert "residentResources" in result.stderr
    path.write_bytes(declared)
    for value in pack_versions:
        path.write_text(json.dumps({**json.loads(declared), "packVersion": value}))
        rejected = native_validate(module_id)
        assert rejected.returncode == 2 and "packVersion" in rejected.stderr, (value, rejected)
    invalid = json.loads(declared)
    del invalid["packVersion"]
    path.write_text(json.dumps(invalid))
    rejected = native_validate(module_id)
    assert rejected.returncode == 2 and "packVersion" in rejected.stderr, rejected
    invalid = json.loads(declared)
    invalid["protocolVersion"] = True
    path.write_text(json.dumps(invalid))
    result = native_validate(module_id)
    assert result.returncode == 2 and "protocolVersion" in result.stderr, result

    for non_object in ("[]", "null"):
        path.write_text(non_object)
        rejected = native_validate(module_id)
        assert rejected.returncode == 2 and "object" in rejected.stderr, rejected

print("passive_module_validation_without_backend_ok")
