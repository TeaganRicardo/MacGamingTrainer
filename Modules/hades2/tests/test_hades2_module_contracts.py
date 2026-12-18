"""Hades II module-owned structural, contract, budget, localization, and packaging checks."""

from __future__ import annotations

import ast
from functools import lru_cache
import inspect
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools"), str(ROOT / "tests")]

from core.reply_target import reply_target  # noqa: E402
from games.hades2 import localization, operation_budgets as budgets, preparation  # noqa: E402
from games.hades2.command_contract import Hades2CommandContract, command_metadata  # noqa: E402
from games.hades2.reply_projection import Hades2ReplyProjection  # noqa: E402
from games.hades2.transport_client import Hades2LuaTransport  # noqa: E402
from legacy_command_metadata_parity import check_legacy_command_metadata  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_native_tool_paths,
    check_single_module_production_isolation,
    check_supported_build_contract,
    verify_command_swift_flags,
)
import module_support  # noqa: E402
from legacy_module_contract_helpers import check_command_budget_audit, check_legacy_adapter_resolution  # noqa: E402
from package_app import stage_runtime  # noqa: E402
from product_support import load_selection  # noqa: E402
from supported_build import resolved_resource_source, supported_reference_directory  # noqa: E402

# 1. Single-folder module layout, adapter resolution, and declared resources.
check_module_layout("hades2", expected_swift_module="Hades2", expected_lua=("runtime/hades.lua",))
check_legacy_adapter_resolution("hades2")

# 2. Supported-build governance (bundleVersion, terminology, preparation, C sources).
hades2_supported = check_supported_build_contract(
    "hades2", c_sources=("EffectBlockQuery.c", "CommandMailbox.c")
)
assert "bundleVersion" in hades2_supported and "contentBuildInfo" not in hades2_supported
assert supported_reference_directory("hades2") == (
    ROOT / "Modules/hades2" / hades2_supported["referenceDirectory"]
)
terms = json.loads((supported_reference_directory("hades2") / "ui_terminology.json").read_text(encoding="utf-8"))
assert terms["target"]["gameVersion"] == "1." + hades2_supported["bundleVersion"]
assert terms["target"]["steamBuild"] == hades2_supported["steamBuildID"]
assert resolved_resource_source("@supportedBuild/ui_terminology.json", hades2_supported) == (
    hades2_supported["referenceDirectory"] + "/ui_terminology.json"
)
for c_name in ("EffectBlockQuery.c", "CommandMailbox.c"):
    assert "0x35,0xcd,0x2e,0x50" not in (ROOT / "Modules/hades2/native" / c_name).read_text(encoding="utf-8")
prep_source = (ROOT / "Modules/hades2/backend/preparation.py").read_text(encoding="utf-8")
for symbol in ("bundleVersion", "steamBuildID", "uuid", "originalExecutableSHA256"):
    assert "SUPPORTED_BUILD[" + repr(symbol) + "]" in prep_source
assert hades2_supported["originalExecutableSHA256"] not in prep_source
assert hades2_supported["uuid"] not in prep_source

# 3. Localization completeness, backend error keys, and SJSON cleanup.
_, tables = check_module_localization(
    "hades2",
    expected_namespace="hades2",
    check_swift_cjk=True,
)
assert {lang: tables["hades2"][lang]["hades2.gameSpeed.title"] for lang in ("zh-CN", "en")} == {
    "zh-CN": "游戏速度",
    "en": "Game Speed",
}
assert {lang: tables["hades2"][lang]["hades2.gameSpeed.a11y"] for lang in ("zh-CN", "en")} == {
    "zh-CN": "游戏速度",
    "en": "Game Speed",
}

sys.path.insert(0, str(ROOT / "Modules/hades2/tools"))
import generate_hades2_runtime_errors as runtime_error_codegen  # noqa: E402

registry = runtime_error_codegen.load_registry()
for key in {rule["key"] for rule in registry["rules"]} | {registry["fallbackKey"]}:
    for language in ("en", "zh-CN"):
        assert key in tables["hades2"][language], f"Hades II runtime key {key} is not localized in {language}"

with tempfile.TemporaryDirectory(prefix="mgt-hades2-runtime-errors-") as temporary:
    module = Path(temporary) / "hades2"
    inputs = {
        "tools/generate_hades2_runtime_errors.py": Path(runtime_error_codegen.__file__),
        "data/runtime_error_registry.json": runtime_error_codegen.REGISTRY,
        "worker/Hades2RuntimeErrorPresentation.generated.swift": runtime_error_codegen.OUTPUT,
    }
    for relative, source in inputs.items():
        copy = module / relative
        copy.parent.mkdir(exist_ok=True, parents=True)
        shutil.copy2(source, copy)
    subprocess.run(
        [sys.executable, "-I", "-B", "-S", str(module / "tools/generate_hades2_runtime_errors.py"), "--check"],
        cwd=module, check=True,
    )

for raw, expected in {
    "(#Echo) 回声祝福": "回声祝福",
    "（#Echo） 回声祝福": "回声祝福",
    "{#Echo}回声祝福": "回声祝福",
    "#Echo 回声祝福": "回声祝福",
    "{#Emph}Soul Tonic": "Soul Tonic",
    "{!Icons.Mana} Moon Boon": "Moon Boon",
    "{UnrenderableControl}Clean Name": "Clean Name",
}.items():
    assert localization._clean_display_name(raw) == expected, (raw, localization._clean_display_name(raw))

localization._OFFICIAL_TEXT_CACHE.clear()
with tempfile.TemporaryDirectory(prefix="mgt-hades2-localization-") as temporary:
    game = Path(temporary)
    text = game / "Contents/Resources/Content/Game/Text"
    text.mkdir(parents=True)
    (text / "Traits.zh-CN.sjson").write_text(
        """
Thing = { Id = "EchoMockTrait" DisplayName = "(#Echo) 回声之赐" }
Mana = { Id = "MaxManaDrop" DisplayName = "{#Emph}灵魂滋补剂" }
Owner = { Id = "ArcanaOwner" DisplayName = "猎手" }
Child = { Id = "ArcanaMountedTrait" InheritFrom = "ArcanaOwner" }
Grandchild = { Id = "ArcanaTrayTrait" InheritFrom = "ArcanaMountedTrait" }
""",
        encoding="utf-8",
    )
    names = localization.official_display_names(
        {"EchoMockTrait", "MaxManaDrop", "ArcanaMountedTrait", "ArcanaTrayTrait"}, "zh-CN", game_path=game
    )
    assert names == {
        "EchoMockTrait": "回声之赐",
        "MaxManaDrop": "灵魂滋补剂",
        "ArcanaMountedTrait": "猎手",
        "ArcanaTrayTrait": "猎手",
    }, names
localization._OFFICIAL_TEXT_CACHE.clear()

with tempfile.TemporaryDirectory(prefix="mgt-hades2-loc-escapes-") as temporary:
    game = Path(temporary)
    text = game / "Contents/Resources/Content/Game/Text"
    text.mkdir(parents=True)
    for language, title in (("en", 'The "Quiet" Shore'), ("zh-CN", '“静谧”之岸的"回声"')):
        labels = {
            "Quoted": title,
            "Newline": "First\nSecond",
            "CarriageReturn": "First\rSecond",
            "Tab": "First\tSecond",
            "LiteralNewline": r"Literal \n marker",
            "LiteralEscapes": r"Literal \r \t \\ markers",
            "LiteralQuote": 'A \\"quoted" path',
            "Markup": r"{#Emph}Literal \n marker",
            "Objective_Escapes": r"{$Keywords.LiteralNewline} {!Icons.Omega}{!Icons.ObjectiveSeparator}Press {A2}",
        }
        records = []
        expected_map = {}
        for identifier, value in labels.items():
            records.append('{ Id = "' + identifier + '" DisplayName = ' + json.dumps(value, ensure_ascii=False) + " }")
            if identifier != "Objective_Escapes":
                records.append('{ Id = "Child_' + identifier + '" InheritFrom = "' + identifier + '" }')
                expected_map[identifier] = value.replace("{#Emph}", "")
                expected_map["Child_" + identifier] = expected_map[identifier]
        expected_map["Objective_Escapes"] = r"Literal \n marker Ω"
        (text / ("Escapes." + language + ".sjson")).write_text("\n".join(records), encoding="utf-8")
        names = localization.official_display_names(expected_map, language, game_path=game)
        assert names == expected_map, (language, names, expected_map)
localization._OFFICIAL_TEXT_CACHE.clear()

assert module_support.load_manifest("hades2").requirements.lua_scripts == ("runtime/hades.lua",)

# 4. Command contract codegen parity, retired wire checks, Swift flag check, and watchdog budgets.
assert not (ROOT / "Modules/hades2/tools/generate_hades2_command_binding.py").exists()
check_command_contract_codegen("hades2")
check_legacy_command_metadata(ROOT / "Modules/hades2/module.json")
check_command_budget_audit("hades2")


class _Probe:
    def set_boon_rarity_desired(self, config):
        return config


contract = Hades2CommandContract(_Probe())
assert contract.dispatch(
    "set_boon_rarity_desired",
    {"target": "Epic", "forceLegendary": True, "forceDuo": False},
    "r1",
) == {"target": "Epic", "forceLegendary": True, "forceDuo": False}
try:
    contract.dispatch(
        "set_boon_rarity_desired",
        {"target": "Epic", "multiplier": 100, "forceLegendary": True, "forceDuo": False},
        "r2",
    )
except Exception:
    pass
else:
    raise AssertionError("set_boon_rarity_desired accepted retired multiplier field")


def _maximum_subprocess_calls(function: str) -> int:
    tree = ast.parse((ROOT / "Modules/hades2/backend/preparation.py").read_text(encoding="utf-8"))
    functions = {node.name: node for node in tree.body if isinstance(node, ast.FunctionDef)}

    @lru_cache(None)
    def function_cost(name: str) -> int:
        return sequence_cost(functions[name].body)

    def expression_cost(node: ast.AST) -> int:
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
            if node.func.id == "_command":
                return 1
            if node.func.id in functions:
                return function_cost(node.func.id)
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
            if node.func.attr == "run" and isinstance(node.func.value, ast.Name) and node.func.value.id == "subprocess":
                return 1
        return sum(expression_cost(child) for child in ast.iter_child_nodes(node))

    def statement_cost(statement: ast.stmt) -> int:
        if isinstance(statement, ast.If):
            return expression_cost(statement.test) + max(sequence_cost(statement.body), sequence_cost(statement.orelse))
        if isinstance(statement, (ast.For, ast.AsyncFor, ast.While)):
            return expression_cost(
                statement.iter if isinstance(statement, (ast.For, ast.AsyncFor)) else statement.test
            ) + max(sequence_cost(statement.body), sequence_cost(statement.orelse))
        if isinstance(statement, ast.Try):
            branches = [sequence_cost(statement.body) + sequence_cost(statement.orelse)]
            branches.extend(sequence_cost(handler.body) for handler in statement.handlers)
            return max(branches) + sequence_cost(statement.finalbody)
        if isinstance(statement, (ast.With, ast.AsyncWith)):
            return sum(expression_cost(item.context_expr) for item in statement.items) + sequence_cost(statement.body)
        return expression_cost(statement)

    def sequence_cost(statements: list[ast.stmt]) -> int:
        return sum(statement_cost(statement) for statement in statements)

    if function == "prepare":
        body = functions[function].body
        loop_index = next(i for i, statement in enumerate(body) if isinstance(statement, ast.For))
        prefix = sequence_cost(body[:loop_index])
        return prefix + max(statement_cost(body[loop_index]), sequence_cost(body[loop_index + 1 :]))
    return function_cost(function)


assert preparation.TIMEOUT == budgets.SUBPROCESS_TIMEOUT_SECONDS
assert _maximum_subprocess_calls("prepare") <= budgets.PREPARATION_MAX_SUBPROCESS_CALLS
assert _maximum_subprocess_calls("restore") <= budgets.RESTORE_MAX_SUBPROCESS_CALLS
timeouts = {row["name"]: float(row["timeoutSeconds"]) for row in command_metadata()}
assert budgets.PREPARATION_OPERATION_BUDGET_SECONDS == (
    budgets.PREPARATION_MAX_SUBPROCESS_CALLS * budgets.SUBPROCESS_TIMEOUT_SECONDS
    + budgets.POST_PREPARATION_SCAN_BUDGET_SECONDS
)
assert budgets.RESTORE_OPERATION_BUDGET_SECONDS == (
    budgets.RESTORE_MAX_SUBPROCESS_CALLS * budgets.SUBPROCESS_TIMEOUT_SECONDS
    + budgets.SUBPROCESS_TIMEOUT_SECONDS
    + budgets.PROCESS_QUERY_TIMEOUT_SECONDS
)
assert timeouts["prepare"] > budgets.PREPARATION_OPERATION_BUDGET_SECONDS
assert timeouts["restore"] > budgets.RESTORE_OPERATION_BUDGET_SECONDS
assert budgets.STATUS_CHECK_BUDGET_SECONDS == 2 * (
    budgets.LUA_BOUNDARY_TIMEOUT_SECONDS
    + budgets.LUA_EXPRESSION_TIMEOUT_SECONDS
    + 2 * budgets.LUA_CLEANUP_TIMEOUT_SECONDS
)
assert budgets.DIAGNOSTICS_OPERATION_BUDGET_SECONDS == sum(
    (
        budgets.SUBPROCESS_TIMEOUT_SECONDS,
        budgets.STATUS_CHECK_BUDGET_SECONDS,
        budgets.LLDB_DISCOVERY_TIMEOUT_SECONDS,
        budgets.LLDB_PYTHON_TIMEOUT_SECONDS,
    )
)
assert timeouts["diagnostics"] > budgets.DIAGNOSTICS_OPERATION_BUDGET_SECONDS
assert budgets.SAVE_EDITOR_OPEN_BUDGET_SECONDS == (
    budgets.PROCESS_QUERY_TIMEOUT_SECONDS + budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS
)
assert budgets.LOAD_PROFILE_OPERATION_BUDGET_SECONDS == (
    budgets.STATUS_CHECK_BUDGET_SECONDS + budgets.STATUS_COMMAND_BUDGET_SECONDS
)
assert timeouts["save_editor_inventory"] > budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS
assert timeouts["save_editor_open"] > budgets.SAVE_EDITOR_OPEN_BUDGET_SECONDS
assert timeouts["load_profile"] > budgets.LOAD_PROFILE_OPERATION_BUDGET_SECONDS
assert (
    inspect.signature(Hades2LuaTransport.execute).parameters["expression_timeout_seconds"].default
    == budgets.LUA_EXPRESSION_TIMEOUT_SECONDS
)

verify_command_swift_flags(
    "Hades2",
    [
        ROOT / "Modules/hades2/frontend/Hades2API.swift",
        ROOT / "Modules/hades2/frontend/Hades2Types.swift",
        ROOT / "Modules/hades2/frontend/Generated/Hades2Command.generated.swift",
        ROOT / "Modules/hades2/frontend/Generated/Hades2Feature.generated.swift",
    ],
    """
import Foundation

precondition(Hades2Command.setDesired.offlineIntent(connected: false))
precondition(!Hades2Command.setDesired.offlineIntent(connected: true))
precondition(!Hades2Command.setDesired.requiresTrustedTarget(connected: false))
precondition(Hades2Command.setDesired.requiresTrustedTarget(connected: true))
precondition(!Hades2Command.scan.requiresTrustedTarget(connected: true))
precondition(!Hades2Command.saveEditorApply.requiresTrustedTarget(connected: true))
precondition(Hades2Command.spawnReward.requiresTrustedTarget(connected: false))
precondition(!Hades2Command.diagnostics.requiresTrustedTarget(connected: true))
precondition(!Hades2Command.diagnostics.requiresTrustedTarget(connected: false))
precondition(Hades2Command.launch.requiresTargetOwnership && Hades2Command.reloadPreferences.requiresTargetOwnership)
precondition(Hades2Command.setDesired.requiresTargetOwnership && Hades2Command.loadProfile.requiresTargetOwnership)
precondition(!Hades2Command.diagnostics.requiresTargetOwnership && !Hades2Command.spawnReward.requiresTargetOwnership)

let rarityReq = Hades2Request.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: false)
precondition(rarityReq.params["multiplier"] == nil)
""",
)

# 5. Native tool paths, fixture preference isolation, and packaged worker import check.
check_native_tool_paths(
    {
        "Modules/hades2/backend/command_contract.py": {"run": ["/usr/bin/open"]},
        "Modules/hades2/backend/transport.py": {},
    }
)
check_module_fixture_preference_isolation(
    "hades2",
    model_file="test_hades2_model_flow.py",
    model_ctor="Hades2TrainerModel",
    defaults_label="shortcutDefaults",
)
assert not check_module_test_isolation(ROOT, "hades2"), check_module_test_isolation(ROOT, "hades2")
assert not check_single_module_production_isolation(ROOT, "hades2"), (
    check_single_module_production_isolation(ROOT, "hades2")
)

# 6. The default App uses the Swift worker and Direct for Hades II in both standalone and unified builds.
for selection in ("hades2", "all"):
    default = load_selection(selection)
    candidate = load_selection(selection, swift_worker="hades2")
    assert default == candidate and "hades2" in default.swift_ids
    assert "hades2" not in default.python_ids
    assert "hades2" in default.normalized()["swiftWorkerIDs"]
    with tempfile.TemporaryDirectory() as directory:
        resources = Path(directory) / "Contents/Resources"
        plan = candidate.normalized()
        stage_runtime(plan, ROOT, resources)
        assert (resources / "Backend/core/server.py").exists() == bool(candidate.python_ids)
        assert not (resources / "Backend/debugger").exists()
        assert (resources / "Modules/hades2/backend/runtime/hades.lua").read_bytes() == (ROOT / "Modules/hades2/runtime/hades.lua").read_bytes()
        assert (resources / "Modules/hades2/backend/symbols.json").read_bytes() == (ROOT / "Modules/hades2/runtime/symbols.json").read_bytes()
        assert (resources / "Modules/hades2/ui_terminology.json").is_file()
        notice = "Modules/hades2/data/SAVE_FORMAT_NOTICE.md"
        assert (resources / notice).read_bytes() == (ROOT / notice).read_bytes()
        assert not (resources / "Modules/hades2/backend/SAVE_FORMAT_NOTICE.md").exists()
        assert plan["buildRequirements"]["processTimeWarp"] is True
        assert plan["buildRequirements"]["lldbPython"] == any(
            item.requirements.lldb_python for item in default.modules if item.id != "hades2"
        )
        assert not any((resources / "Modules/hades2/backend").rglob("*.py"))

# The Materials picker passes the workbench locale to its read-only grouping projection.
resource_view = (ROOT / "Modules/hades2/frontend/Views/Hades2ResourcesSection.swift").read_text(encoding="utf-8")
picker_groups = resource_view[resource_view.index("private func resourceGroups(") : resource_view.index("private var gainMultipliers")]
assert "model.materialDisplay.groups(options, language: localization.language," in picker_groups
material_display = (ROOT / "Modules/hades2/frontend/Hades2MaterialDisplayCatalog.swift").read_text(encoding="utf-8")
group_projection = material_display[material_display.index("func groups(") :]
assert "options.sorted(by: { $0.sortOrder < $1.sortOrder })" in group_projection
assert "language == .en ? item.englishSectionTitle : item.sectionTitle" in group_projection

projection = Hades2ReplyProjection()
projection.publish({"connected": True, "pid": 42, "health": 80}, "snapshot")
sparse = projection.publish({"connected": True, "pid": 42, "health": 81}, "patch")
assert sparse == {"health": 81} and reply_target(sparse) == {"kind": "process", "pid": 42}
explicit_null = projection.publish({"connected": True, "pid": None, "health": 82}, "patch")
assert "pid" in explicit_null and reply_target(explicit_null) == {"kind": "process", "pid": None}
assert reply_target(projection.publish({"profiles": []}, "independent")) == {"kind": "independent"}

def test_hades2_management_views_contract() -> None:
    # Hades2ManagementViews Profile manager binds TrainerProfileManagerView and shortcut warnings.
    hades2 = (ROOT / "Modules/hades2/frontend/Views/Hades2ManagementViews.swift").read_text(encoding="utf-8")
    adapter_slice = hades2[hades2.index("struct Hades2ProfileManagerView") : hades2.index("struct Hades2DiagnosticsView")]
    assert "TrainerProfileManagerView(" in adapter_slice
    assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
    workbench = (ROOT / "Modules/hades2/frontend/Hades2View.swift").read_text(encoding="utf-8")
    sheet = workbench[workbench.index(".sheet(isPresented: $profiles") : workbench.index(".sheet(isPresented: $model.diagnostics")]
    for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile", "model.manageNewerProfile"):
        assert command in sheet
    assert "enabled: { model.canUseLocalManagement }" in sheet
    assert "loadEnabled: { model.canEditDesired }" in sheet
    assert "entries: section.entries" in adapter_slice
    assert "activity.error.map" in adapter_slice
    assert "section.warning.map" in adapter_slice
    assert ".onDisappear { section.clearWarning() }" in adapter_slice


test_hades2_management_views_contract()

print("hades2_module_contracts_ok")
