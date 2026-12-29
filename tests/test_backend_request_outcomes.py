# mgt-test: macos
"""Exercise Core's standalone pack transport with quiet, synthetic peers."""
import json
import os
from pathlib import Path
import re
import tempfile

from build_support_fixture import compile_build_tool
from macos_fixture_policy import FixtureWorker, launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint


ROOT = Path(__file__).resolve().parents[1]
HARNESS = (ROOT / "tests/fixtures/swift/BackendRequestOutcomes.swift").read_text(encoding="utf-8")

# Request identity and protocol matching are owned by Core; two distinct
# sealed synthetic peers prove isolation without repeating the same state
# machine for every installed or newly authored Pack. Real Pack declarations
# and compatibility are checked separately from these protocol fault cases.
routes = {
    "outcome_fixture_a": {"displayName": "Outcome Fixture A", "packVersion": "1.0.0", "protocolVersion": 1},
    "outcome_fixture_b": {"displayName": "Outcome Fixture B", "packVersion": "1.1.0", "protocolVersion": 17},
}


def prepare_sources(root: Path) -> Path:
    sources = root / "sources"
    commands = ["initial", "refuse", "status", "uncertain", "retired", "missing", "unsent", "mismatch"]
    for game, raw in routes.items():
        source = sources / game
        source.mkdir(parents=True)
        # A sealed test-only manifest gives the existing synthetic peer the
        # real command admission and protocol boundary. It never owns a game.
        target = "com.example.mgt.outcomes." + game.replace("_", "-") + "." + root.name.rsplit("-", 1)[-1]
        (source / "module.json").write_text(json.dumps({
            "id": game, "displayName": raw["displayName"], "packVersion": raw["packVersion"],
            "protocolVersion": raw["protocolVersion"],
            "targetApplication": {"processName": "Request Outcome Fixture", "bundleIdentifier": target},
            "hostCapabilities": {"recoversLostOutcomes": False, "quitResetSettingsPaths": [],
                                 "presentationKeyPrefix": "outcomeFixture."},
            "commandContract": {"metadata": "commands.json"}, "appResources": [],
        }))
        (source / "commands.json").write_text(json.dumps([
            {"name": name, "timeoutSeconds": 0.15 if name == "missing" else 5.0,
             "requiresTrustedTarget": False, "requiresTargetOwnership": False, "supportsOfflineIntent": False}
            for name in commands
        ]))
    return sources


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-request-outcomes-") as tmp:
        root = Path(tmp).resolve()
        tool = compile_build_tool(root / "mgt-build-tool")
        sources = prepare_sources(root)
        source = root / "Harness.swift"
        game_ids = json.dumps(list(routes))
        source.write_text("import Foundation\n" + main_actor_entrypoint(f"let gameIDs = {game_ids}\n" + HARNESS))
        host = root / "Harness"
        build_offline_fixture("backend_request_outcomes", harness_sources=[source], output=host)

        def outcomes(log):
            return [json.loads(line.split(" RequestOutcome ", 1)[1])
                    for line in log.splitlines() if " RequestOutcome " in line]

        for language, locale in (("en", "en_US"), ("zh-Hans", "zh_CN")):
            home = root / locale
            home.mkdir()
            launch_fixture([str(host), str(home), FixtureWorker(str(host)), str(tool), str(sources),
                            "-AppleLanguages", f"({language})", "-AppleLocale", locale], check=True,
                           env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_BUILD_ROOT=str(ROOT)),
                           journey="native.backend_request_outcomes", provisional=True)

            for index, game in enumerate(routes):
                directory = home / "Library/Application Support/MacGamingTrainer" / game
                bundle, = (directory / "sessions").iterdir()
                host_log = (bundle / "host.log").read_text()
                backend = (bundle / "backend.log").read_text()
                wire_requests = re.findall(r"request (\w+) · ([A-F0-9-]+)", host_log)
                # The two process lifetimes each verify a private hello, which
                # appears in transport diagnostics but isn't a business outcome.
                greetings = [request_id for command, request_id in wire_requests if command == "hello"]
                assert len(greetings) == 2 and len(set(greetings)) == 2, host_log
                business = [(command, request_id) for command, request_id in wire_requests if command != "hello"]
                ids = dict(business)
                assert len(ids) == len(business), host_log
                if index == 0:
                    assert re.search(r"queued unsent · [A-F0-9-]+", host_log), host_log
                # A failure records its command and code, so a session log says
                # which request failed and why without quoting the worker's text.
                expected = {"initial": ("success", None), "refuse": ("error", "fixture_refused"),
                            "status": ("success", None), "uncertain": ("unknown", "unrecognized"),
                            "missing": ("unknown", "backend_timeout"), "mismatch": ("unknown", "protocol_mismatch")}

                if index:
                    expected = {name: expected[name] for name in ("initial", "mismatch")}

                def record(name, outcome, code=None):
                    value = {"request_id": ids[name], "command": name, "outcome": outcome}
                    if code:
                        value["code"] = code
                    return value

                records = outcomes(backend)
                print(locale, game, [(item["command"], item["outcome"], item.get("code")) for item in records])
                assert records == [record(name, *result) for name, result in expected.items()]
                assert all(backend.count(item["request_id"]) == 1 for item in records)
                unscoped = (directory / "trainer-host.log").read_text()
                unscoped_records = outcomes(unscoped)
                assert unscoped_records == [record("retired", "success")]
                assert set(greetings).isdisjoint(item["request_id"] for item in records + unscoped_records)
                assert "PRIVATE-" not in backend + unscoped + host_log


if __name__ == "__main__":
    main()
