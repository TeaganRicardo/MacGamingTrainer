"""Behavior contracts for module command contracts, inner/outer budgets, and typed requests."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
sys.path.insert(0, str(ROOT / "Backend"))

from module_inventory import discover_module_ids  # noqa: E402
from module_support import load_manifest  # noqa: E402
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test, resolve_swiftc  # noqa: E402


def test_manifests_declare_command_contract_and_generate_parity() -> None:
    generator = ROOT / "Tools/generate_module_commands.py"
    assert generator.is_file(), f"missing generic generator {generator}"
    assert not (ROOT / "Modules/hades2/tools/generate_hades2_command_binding.py").exists()

    discovered = discover_module_ids()
    assert discovered, "expected at least one shipped module"
    for game_id in discovered:
        manifest = load_manifest(game_id)
        contract = manifest.command_contract
        assert contract is not None, f"{game_id}/module.json missing commandContract"
        checked_in = ROOT / manifest.frontend.source_directory / "Generated" / f"{contract.enum_name}.generated.swift"
        assert checked_in.is_file(), f"missing checked-in generated file {checked_in}"
        with tempfile.TemporaryDirectory(prefix=f"mgt-cmd-{game_id}-") as tmp:
            out = Path(tmp) / f"{contract.enum_name}.generated.swift"
            subprocess.run(
                [sys.executable, str(generator), game_id, str(out)],
                cwd=ROOT,
                check=True,
            )
            assert out.read_bytes() == checked_in.read_bytes(), f"{game_id} generated command contract drifted"


def test_generated_flags_match_both_swift_apis() -> None:
    swiftc = resolve_swiftc()
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-swift-") as tmp:
        work = Path(tmp)
        stub = work / "Stub.swift"
        stub.write_text(
            """
import Foundation

package struct GameModuleDescriptor: Identifiable, Hashable, Sendable {
    package let id: String
    package let displayName: String
    package let targetProcessName: String
    package let targetBundleIdentifier: String
    let targetExecutablePathSuffix: String
    package let expectedHostProtocolVersion: Int
    package let expectedModuleProtocolVersion: Int
    let supportsSaveManagement: Bool
    package init(id: String, displayName: String, targetProcessName: String, targetBundleIdentifier: String,
                 targetExecutablePathSuffix: String = "", expectedHostProtocolVersion: Int,
                 expectedModuleProtocolVersion: Int, supportsSaveManagement: Bool) {
        self.id = id; self.displayName = displayName
        self.targetProcessName = targetProcessName; self.targetBundleIdentifier = targetBundleIdentifier
        self.targetExecutablePathSuffix = targetExecutablePathSuffix
        self.expectedHostProtocolVersion = expectedHostProtocolVersion
        self.expectedModuleProtocolVersion = expectedModuleProtocolVersion
        self.supportsSaveManagement = supportsSaveManagement
    }
}
""",
            encoding="utf-8",
        )
        main = work / "main.swift"
        main.write_text(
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

precondition(HadesCommand.setFeature.offlineIntent(connected: false))
precondition(!HadesCommand.setFeature.offlineIntent(connected: true))
precondition(!HadesCommand.setFeature.requiresTrustedTarget(connected: false))
precondition(HadesCommand.setFeature.requiresTrustedTarget(connected: true))
precondition(!HadesCommand.catalog.requiresTrustedTarget(connected: true))
precondition(!HadesCommand.saveEditorOpen.requiresTrustedTarget(connected: true))
precondition(HadesCommand.addTrait.requiresTrustedTarget(connected: false))
precondition(HadesCommand.connect.timeout == 190.0)
precondition(HadesCommand.launch.timeout > 32.0)

let rarityReq = Hades2Request.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: false)
precondition(rarityReq.params["multiplier"] == nil)
""",
            encoding="utf-8",
        )
        binary = work / "cmd-contract-check"
        compile_swift_test(
            modules=[
                SwiftModule(
                    SWIFT_CORE_MODULE,
                    [
                        ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
                        ROOT / "Sources/Core/Runtime/BackendProcess.swift",
                        ROOT / "Sources/Core/Runtime/BackendClient.swift",
                        ROOT / "Sources/Core/Runtime/TrainerBackendSession.swift",
                        ROOT / "Sources/Core/Host/TrainerTargetOwnership.swift",
                        stub,
                    ],
                ),
                SwiftModule(
                    "Hades2",
                    [
                        ROOT / "Modules/hades2/frontend/Hades2API.swift",
                        ROOT / "Modules/hades2/frontend/Hades2Types.swift",
                        ROOT / "Modules/hades2/frontend/Generated/Hades2Command.generated.swift",
                        ROOT / "Modules/hades2/frontend/Generated/Hades2Feature.generated.swift",
                    ],
                    (SWIFT_CORE_MODULE,),
                ),
                SwiftModule(
                    "Hades",
                    [
                        ROOT / "Modules/hades/frontend/HadesAPI.swift",
                        ROOT / "Modules/hades/frontend/Generated/HadesCommand.generated.swift",
                    ],
                    (SWIFT_CORE_MODULE,),
                ),
            ],
            harness_sources=[main],
            output=binary,
            flags=(),
            swiftc=swiftc,
            cwd=ROOT,
        )
        subprocess.run([str(binary)], check=True)


def test_small_timeout_values_preserved() -> None:
    import generate_module_commands as generator
    spec = SimpleNamespace(metadata='fixture:commands', enum_name='FixtureCommand', default_timeout_seconds=1e-10)
    rows = [{'name': 'quick', 'timeoutSeconds': 0.04, 'requiresTrustedTarget': True, 'supportsOfflineIntent': False},
            {'name': 'precise', 'timeoutSeconds': 2e-10, 'requiresTrustedTarget': True, 'supportsOfflineIntent': False},
            {'name': 'normal', 'timeoutSeconds': 1e-10, 'requiresTrustedTarget': True, 'supportsOfflineIntent': False}]
    with patch.object(generator, 'load_manifest', return_value=SimpleNamespace(command_contract=spec)), \
            patch.object(generator, 'load_command_rows', return_value=rows):
        text = generator.render_commands('fixture')
    import re
    for label, expected in (('case .quick', 0.04), ('case .precise', 2e-10), ('default', 1e-10)):
        value = re.search(re.escape(label) + r': return ([0-9.e+-]+)', text)
        assert value is not None and float(value.group(1)) == expected, text


def test_every_command_outer_timeout_exceeds_worst_case_inner_budget() -> None:
    from games.hades.command_contract import command_budget_audit as hades_audit
    from games.hades2.command_contract import command_budget_audit as hades2_audit

    for game_id, rows in (("hades", hades_audit()), ("hades2", hades2_audit())):
        assert rows, game_id
        for row in rows:
            outer = float(row["timeoutSeconds"])
            inner = float(row["worstCaseInnerSeconds"])
            assert outer > inner, f"{game_id}.{row['name']}: outer {outer}s <= worst-case inner {inner}s"


def test_hades2_retired_boon_rarity_multiplier_rejected_on_wire() -> None:
    from games.hades2.command_contract import Hades2CommandContract

    class _Probe:
        def set_boon_rarity_desired(self, config):
            return config

    contract = Hades2CommandContract(_Probe())
    accepted = contract.dispatch(
        "set_boon_rarity_desired",
        {"target": "Epic", "forceLegendary": True, "forceDuo": False},
        "r1",
    )
    assert accepted == {"target": "Epic", "forceLegendary": True, "forceDuo": False}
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


def test_uniform_command_flag_contracts_typecheck() -> None:
    import generate_module_commands as generator

    swiftc = resolve_swiftc()
    cases = (
        (
            "AllDefaultTimeoutTrusted",
            6.0,
            [
                {"name": "status", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
                {"name": "ping", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
            ],
        ),
        (
            "AllCustomOfflineUntrusted",
            6.0,
            [
                {"name": "inventory", "timeoutSeconds": 12.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True},
                {"name": "save_apply", "timeoutSeconds": 18.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True},
            ],
        ),
        (
            "SingleCustomTimeout",
            6.0,
            [
                {"name": "only_action", "timeoutSeconds": 15.0, "requiresTrustedTarget": False, "supportsOfflineIntent": False},
            ],
        ),
    )
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-uniform-") as tmp:
        work = Path(tmp)
        for index, (enum_name, default_timeout, rows) in enumerate(cases):
            spec = SimpleNamespace(
                metadata="fixture:commands",
                enum_name=enum_name,
                default_timeout_seconds=default_timeout,
            )
            with patch.object(generator, "load_manifest", return_value=SimpleNamespace(command_contract=spec)), \
                    patch.object(generator, "load_command_rows", return_value=rows):
                text = generator.render_commands("fixture")
            swift_file = work / f"{enum_name}_{index}.swift"
            swift_file.write_text(text, encoding="utf-8")
            subprocess.run(
                [swiftc, "-typecheck", "-warnings-as-errors", str(swift_file)],
                cwd=ROOT,
                check=True,
            )


if __name__ == "__main__":
    test_manifests_declare_command_contract_and_generate_parity()
    test_small_timeout_values_preserved()
    test_uniform_command_flag_contracts_typecheck()
    test_generated_flags_match_both_swift_apis()
    test_every_command_outer_timeout_exceeds_worst_case_inner_budget()
    test_hades2_retired_boon_rarity_multiplier_rejected_on_wire()
    print("module_command_contracts_ok")
