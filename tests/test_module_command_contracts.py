"""Behavior contracts for generic module command contract generator and Swift flag emission."""

from __future__ import annotations

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from unittest import TestCase
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend")]

from command_metadata import CommandContractSpec  # noqa: E402
from core.module_location import ModuleLocation, use_module_location  # noqa: E402
from core.save_editor import CatalogSaveWorkspace  # noqa: E402
from legacy_command_metadata_parity import check_legacy_command_metadata  # noqa: E402
from legacy_module_contract_helpers import check_command_budget_audit  # noqa: E402
from module_contract_helpers import verify_command_swift_flags  # noqa: E402
from reference_module_project import MODULE_ID, create_project  # noqa: E402


def check_reference_editor_budgets(project: Path) -> None:
    with use_module_location(ModuleLocation(project / "Modules", "source")):
        from games.reference_fixture import command_contract as contract

    for row in contract.command_metadata():
        name = row["name"]
        if name.startswith("save_editor_"):
            assert row["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name

    # Removing an operation from both tables must still fail for a workspace
    # editor. A backup-only adapter has no such obligation.
    specs = contract._COMMAND_SPECS
    without_close = tuple(spec for spec in specs if spec.name != "save_editor_close")
    with patch.object(contract, "_COMMAND_SPECS", without_close), TestCase().assertRaisesRegex(
        AssertionError, "save_editor_close"
    ):
        check_command_budget_audit(MODULE_ID, root=project)
    without_editor = tuple(spec for spec in specs if not spec.name.startswith("save_editor_"))
    with patch.object(contract, "_COMMAND_SPECS", without_editor), patch.object(
        CatalogSaveWorkspace, "registry", return_value=None
    ):
        check_command_budget_audit(MODULE_ID, root=project)


def test_reference_module_command_contract_codegen_parity() -> None:
    generator = ROOT / "Tools/generate_module_commands.py"
    assert generator.is_file(), f"missing generic generator {generator}"
    with tempfile.TemporaryDirectory(prefix="mgt-ref-cmd-") as tmp:
        project = Path(tmp) / "project"
        module = create_project(project)
        check_reference_editor_budgets(project)
        check_legacy_command_metadata(module / "module.json")
        checked_in = module / "frontend/Generated/ReferenceFixtureCommand.generated.swift"
        out = Path(tmp) / "ReferenceFixtureCommand.generated.swift"
        subprocess.run(
            [sys.executable, str(project / "Tools/generate_module_commands.py"), MODULE_ID, str(out)],
            cwd=project,
            check=True,
        )
        assert out.read_bytes() == checked_in.read_bytes(), "reference_fixture command contract drifted"
        check_command_budget_audit(MODULE_ID, root=project)
        verify_command_swift_flags(
            "ReferenceFixture",
            [checked_in],
            """
var status = TrainerBackendStatus()
func refusal(_ command: ReferenceFixtureCommand) -> String? {
    status.admissionIssue(for: command, connected: true)?.key
}
precondition(refusal(.status) == "host.backend.error.unavailable")
status.backendAvailable = true
status.protocolCompatible = false
precondition(refusal(.status) == "host.backend.error.protocolMismatch")
status.protocolCompatible = true
status.requiresTargetRestart = true
precondition(refusal(.status) == nil && refusal(.diagnostics) == nil)
precondition(refusal(.setGold) == "host.backend.admission.targetRestartRequired")
status.requiresTargetRestart = false
status.targetOwnershipIssue = TrainerTextToken(key: "host.liveSession.unavailable")
precondition(refusal(.setGold) == "host.liveSession.unavailable")
""",
        )


def test_codegen_without_legacy_backend() -> None:
    """Run the generator with no Backend and no module adapter Python packages."""
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-json-") as tmp:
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

        metadata = modules / MODULE_ID / "commands.json"
        rows = json.loads(metadata.read_text())
        rows[0]["supportsOfflineIntent"] = True  # status is not trusted-target-only.
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require a trusted target" in invalid.stderr, invalid
        metadata.unlink()
        missing = generate("--all")
        assert missing.returncode == 2 and "commands.json" in missing.stderr, missing


def test_small_timeout_values_preserved() -> None:
    import generate_module_commands as generator

    spec = CommandContractSpec("fixture:commands", "FixtureCommand", 1e-10)
    rows = [
        {"name": "quick", "timeoutSeconds": 0.04, "requiresTrustedTarget": True, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
        {"name": "precise", "timeoutSeconds": 2e-10, "requiresTrustedTarget": True, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
        {"name": "normal", "timeoutSeconds": 1e-10, "requiresTrustedTarget": True, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
    ]
    text = generator.render_contract(spec, rows)
    for label, expected in (("case .quick", 0.04), ("case .precise", 2e-10), ("default", 1e-10)):
        value = re.search(re.escape(label) + r": return ([0-9.e+-]+)", text)
        assert value is not None and float(value.group(1)) == expected, text


def test_uniform_command_flag_contracts_typecheck() -> None:
    import generate_module_commands as generator

    cases = (
        (
            "AllDefaultTimeoutTrusted",
            6.0,
            [
                {"name": "status", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
                {"name": "ping", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
            ],
        ),
        (
            "AllCustomOfflineUntrusted",
            6.0,
            [
                {"name": "inventory", "timeoutSeconds": 12.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True, "requiresTargetOwnership": True},
                {"name": "save_apply", "timeoutSeconds": 18.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True, "requiresTargetOwnership": True},
            ],
        ),
        (
            "SingleCustomTimeout",
            6.0,
            [
                {"name": "only_action", "timeoutSeconds": 15.0, "requiresTrustedTarget": False, "supportsOfflineIntent": False, "requiresTargetOwnership": False},
            ],
        ),
    )
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-uniform-") as tmp:
        work = Path(tmp)
        for index, (enum_name, default_timeout, rows) in enumerate(cases):
            spec = CommandContractSpec("fixture:commands", enum_name, default_timeout)
            text = generator.render_contract(spec, rows)
            swift_file = work / f"{enum_name}_{index}.swift"
            swift_file.write_text(text, encoding="utf-8")
            # Each enum conforms to Core's contract, so Core can send it.
            first = rows[0]["name"]
            verify_command_swift_flags(
                f"{enum_name}Module",
                [swift_file],
                f"""
func ownership<Command: TrainerCommandContract>(_ command: Command) -> Bool {{ command.requiresTargetOwnership }}
precondition(ownership({enum_name}(rawValue: "{first}")!) == {str(rows[0]["requiresTargetOwnership"]).lower()})
""",
            )


if __name__ == "__main__":
    test_reference_module_command_contract_codegen_parity()
    test_codegen_without_legacy_backend()
    test_small_timeout_values_preserved()
    test_uniform_command_flag_contracts_typecheck()
    print("module_command_contracts_ok")
