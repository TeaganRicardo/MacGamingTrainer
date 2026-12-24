# mgt-test: macos hades2.workbench_percent hades2_native_workbench_percent_ok
"""Run the mounted percent editors against an isolated JSON fixture, not the game."""

import json
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).with_name("fixtures")
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from manifest_contract import HOST_PROTOCOL_VERSION
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import harness_layout

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


WORKER = r"""
import argparse, json, pathlib, sys, time
parser = argparse.ArgumentParser()
parser.add_argument("--game", required=True)
arguments, _ = parser.parse_known_args()
folder = pathlib.Path(__file__).parent
command_log = folder / "percent-commands.jsonl"
factors = {"gameSpeed": 1.0, "damageMultiplier": 3.75, "moneyMultiplier": 2.0, "resourceMultiplier": 2.0}
toggles = {"moneyMultiplierEnabled": False, "resourceMultiplierEnabled": False}
original_stats = {
    "enemyDamage": {"value": 100},
    "chargeSpeed": {"value": 100},
    "attackRange": {"value": 100},
    "specialRange": {"value": 100},
    "enemyHealth": {"value": 100},
    "enemyProjectileSpeed": {"value": 65, "target": 42},
    "manaCost": {"value": 80.1234, "target": 80.1234},
    "dodge": {"value": 12.5},
    "crit": {"value": 20},
    "castDuration": {"value": 2.25},
    "dashInterval": {"value": 0.25},
    "manaRegen": {"value": 9},
    "grasp": {"value": 50},
}
# Keep an editable multiplier separate from a game's already-buffed reading.
# The fixture exercises presentation and requests, not game calculations.
readings = {"moveSpeed": 130, "sprintSpeed": 120, "dashSpeed": 135, "attackSpeed": 125, "castRadius": 150}
original_stats.update({key: {"value": 100, "observedPercent": native} for key, native in readings.items()})
stats = {key: row.copy() for key, row in original_stats.items()}
locks = {"manaCost": 80.1234}
connected = True
for raw in sys.stdin:
    request = json.loads(raw)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": __HOST__,
                          "moduleProtocolVersion": __MODULE__, "gameID": arguments.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": __HOST__,
                                     "game": {"id": arguments.game}}}), flush=True)
        continue
    cmd, params = request["command"], request.get("params", {})
    with command_log.open("a") as log:
        log.write(raw)
    result = {"type": "result", "id": request["id"], "protocolVersion": __HOST__,
              "moduleProtocolVersion": __MODULE__, "gameID": arguments.game, "ok": True}
    if cmd == "diagnostics":
        applied = None if (folder / "missing-diagnostic-speed").exists() else 1.125
        errors = {"gameSpeed": {"presentation": "hades2.error.outcomeUnknown"}} if (folder / "diagnostic-speed-error").exists() else {}
        result["result"] = {
            "checks": [{"id": "featureSupport.gameSpeed", "name": "hades2.diagnostics.check.featureSupport",
                        "nameArguments": ["hades2.gameSpeed.title"], "status": "passed", "ok": True,
                        "detail": "hades2.diagnostics.detail.supported"}],
            "state": {"connected": True, "runtimeDiagnostics": {"gameSpeedAppliedValue": applied},
                      "featureErrorPresentations": errors},
        }
        print(json.dumps(result), flush=True)
        continue
    if cmd == "set_desired":
        feature = params["feature"]
        pause = folder / "hold-factor"
        deadline = time.monotonic() + 3
        while pause.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert not pause.exists(), "percent fixture timed out waiting for acknowledgment"
        if feature == "gameSpeed" and (folder / "unknown-speed-receipt").exists():
            result.update(ok=False, error={"code": "outcome_unknown", "presentation": "hades2.error.multiplierRange",
                                           "outcomeUnknown": True})
        elif (folder / "refuse-factor").exists():
            result.update(ok=False, error={"code": "fixture_percent_refusal", "presentation": "hades2.error.multiplierRange"})
        elif feature in factors:
            factors[feature] = params["value"]
        else:
            toggles[feature] = params["value"]
    elif cmd == "set_stat":
        name = params["stat"]
        row = stats[name]
        if "value" in params:
            row.update(value=params["value"], target=params["value"])
        if "locked" in params:
            row["locked"] = params["locked"]
            if row["locked"]:
                row["target"] = locks[name] = row["value"]
            else:
                locks.pop(name, None)
                if name in readings and not params.get("preserveValue"):
                    row.update(value=100)
                    row.pop("target", None)
        if name in readings:
            row["observedPercent"] = row["value"] * readings[name] / 100
    elif cmd == "disconnect":
        connected = False
    elif cmd == "connect":
        connected = True
    elif cmd == "load_profile":
        if params["name"] in {"speed-wide", "speed-profile"}:
            factors["gameSpeed"] = 8.0 if params["name"] == "speed-wide" else 2.0
        else:
            wide = params["name"] == "wide"
            factors["damageMultiplier"] = 99.9999 if wide else 3.75
            mana_cost = 91.2345 if wide else 80.1234
            stats["manaCost"] = {"value": mana_cost, "target": mana_cost, "locked": True}
            locks["manaCost"] = mana_cost
    elif cmd in {"reset_desired", "disable_all"}:
        factors.update(damageMultiplier=1.0, moneyMultiplier=2.0, resourceMultiplier=2.0)
        toggles.update(moneyMultiplierEnabled=False, resourceMultiplierEnabled=False)
        locks.clear()
    elif cmd == "save_profile":
        (folder / "saved-profile.json").write_text(json.dumps({"desired": factors, "statLocks": locks}))
    elif cmd not in {"scan", "status", "reload_preferences", "list_profiles"}:
        raise AssertionError(f"Unexpected command for the percentage fixture: {cmd}")
    payload = {
        **factors, "desiredFeatures": toggles, "desiredLocks": {"stats": locks},
        "status": "ready" if connected else "disconnected", "connected": connected,
        "scene": "run" if connected else "unknown",
        "featureSupport": {"gameSpeed": not (folder / "disable-speed-support").exists(), **dict.fromkeys(toggles, True)},
        "runtimeDiagnostics": {"gameSpeedAppliedValue": factors["gameSpeed"] if connected else None},
        "capabilities": {"setStats": connected, "setFeature": connected},
        "statSupport": dict.fromkeys(stats, True), "statAvailable": dict.fromkeys(stats, connected),
        "stats": stats if connected else {}, "boonRarity": {"target": "Heroic", "multiplier": 100},
    }
    result["result" if result["ok"] else "state"] = payload
    print(json.dumps(result), flush=True)
"""


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-percent-ui-") as directory:
        temp = Path(directory)
        binary = temp / "percent"
        worker = temp / "percent_worker.py"
        proto = json.loads((ROOT / "Modules/hades2/module.json").read_bytes())["protocolVersion"]
        worker.write_text(WORKER.replace("__HOST__", str(HOST_PROTOCOL_VERSION)).replace("__MODULE__", str(proto)))
        for lang in ("en", "zh-CN"):
            host = temp / f"{lang}.lproj"
            host.mkdir()
            (host / "Host.strings").write_bytes((ROOT / "Resources/Localization" / host.name / "Host.strings").read_bytes())

        # Reuse the shipping frontend layout; provide only its UI assets.
        # No packaged support code or game worker is staged or launched.
        for locale in (ROOT / "Modules/hades2/frontend/Presentation/Localization").glob("hades2.*.json"):
            tables = temp / "Modules/hades2"
            tables.mkdir(parents=True, exist_ok=True)
            (tables / locale.name).write_bytes(locale.read_bytes())
        modules = harness_layout(("hades2",), temp / "generated")
        build_offline_fixture("hades2_workbench_percent_ui",
            modules=modules, output=binary, cwd=ROOT,
            harness_sources=[
                ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                ROOT / "tests/fixtures/swift/SpeedFeedbackFixture.swift",
                FIXTURES / "WorkbenchPercentJourney.swift",
            ],
        )
        home = temp / "home"
        home.mkdir()
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_MODULE_RESOURCES_ROOT=str(temp))
        result = launch_fixture(
            [str(binary), FixtureWorker(sys.executable), str(worker)], cwd=ROOT, env=env,
            journey="hades2.workbench_percent", budgets={}, provisional=True, text=True, capture_output=True,
            native_completion=NATIVE_NUMERIC_COVERAGE[1],
        )
        if result.returncode != 0:
            raise SystemExit(result.stdout + "\n" + result.stderr)
        assert "hades2_native_workbench_percent_ok" in result.stdout, result.stdout
        print(result.stdout.strip())


if __name__ == "__main__":
    main()
