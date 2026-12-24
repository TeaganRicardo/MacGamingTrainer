# mgt-test: macos deadcells.model_flow deadcells_model_flow_ok
"""Dead Cells first journey before launch: Host context, model and real backend.

The player can set desired values and profiles, discover the Save tools, and
use Workshop while live actions and observations are disconnected.
"""

import json
import os
from pathlib import Path
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from build_swift_worker import build_worker  # noqa: E402
from cheat_catalog_contract import catalog_rows_contract  # noqa: E402
from deadcells_flow_journey_budgets import JOURNEY_BUDGETS  # noqa: E402
from fixtures.offline_contract import DEFAULTS  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-flow-") as td:
        temp = Path(td).resolve()
        home = temp / "home"
        home.mkdir()
        harness = Path(__file__).with_name("fixtures") / "ModelFlowJourney.swift"
        catalog_contract = temp / "CatalogRowsContract.swift"
        controls = json.loads(Path(__file__).with_name("fixtures").joinpath("ui_controls.json").read_bytes())
        contract = catalog_rows_contract(controls, "DeadCells", "deadcells", [
            "disableAll", "decreaseGameSpeed", "increaseGameSpeed",
        ])
        worker = temp / "worker"
        build_worker("deadcells", worker, optimize=False)
        catalog_contract.write_text("import AppKit\nimport SwiftUI\n" + contract, encoding="utf-8")
        binary = temp / "deadcells-flow"
        model = ROOT / "Modules/deadcells/frontend/DeadCellsModel.swift"
        model_text = model.read_text()
        header = "    func applyDecodedBackendReply(_ reply: BackendReply) -> Bool {"
        applied = "        applyProfileMetadata(payload, inventory: inventory)"
        diagnostics = "            if reply.isForCurrentTarget { applyBackendPayload(payload, diagnosticSummary: decoded.diagnostics) }"
        assert model_text.count(header) == model_text.count(applied) == model_text.count(diagnostics) == 1
        patched_model = temp / model.name
        patched_model.write_text(model_text
            .replace(header, "    @ObservationIgnored var testDecodedProfiles: [String] = []\n"
                            "    @ObservationIgnored var testDecodedOfflineDiagnostics = false\n\n" + header)
            .replace(applied, "        testDecodedProfiles.append(reply.command)\n" + applied)
            .replace(diagnostics, "            testDecodedOfflineDiagnostics = true\n" + diagnostics))
        build_offline_fixture(
            "deadcells_model_flow",
            games=("deadcells",),
            patched={model: patched_model},
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                catalog_contract,
                harness,
            ],
            output=binary,
            cwd=temp,
        )
        result = launch_fixture(
            [str(binary), FixtureWorker(str(worker)), str(ROOT / "Modules/deadcells/module.json"), str(temp)],
            journey="deadcells.model_flow",
            native_completion=NATIVE_NUMERIC_COVERAGE[1],
            budgets=JOURNEY_BUDGETS,
            cwd=temp,
            env={
                **os.environ,
                "HOME": str(home),
                "CFFIXED_USER_HOME": str(home),
                "TMPDIR": str(temp),
            },
            text=True,
            capture_output=True,
        )
        log = temp / "trainer.log"
        assert result.returncode == 0 and "deadcells_model_flow_ok" in result.stdout, (
            result.stdout,
            result.stderr,
            log.read_text(encoding="utf-8") if log.exists() else "",
        )
        profiles = home / "Library/Application Support/MacGamingTrainer/deadcells/profiles"
        records = [json.loads(path.read_bytes()) for path in profiles.glob("*.json")]
        settings = {item["name"]: item["features"] for item in records}
        assert settings["Stock"] == DEFAULTS
        assert all(settings["Speedrun"][key] is True for key in ("invincible", "unlimitedFlasks", "stopGameTime"))
    print("deadcells_model_flow_test_ok")


if __name__ == "__main__":
    main()
