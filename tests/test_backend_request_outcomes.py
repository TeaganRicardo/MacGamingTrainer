# mgt-test: macos
"""Exercise the unified App's Swift routes with quiet, synthetic packaged peers."""
import json
import os
from pathlib import Path
import re
import tempfile

from macos_fixture_policy import FixtureWorker, launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint
from generate_game_binding import descriptor_source
from product_support import load_selection


HARNESS = (Path(__file__).resolve().parents[1] / "tests/fixtures/swift/BackendRequestOutcomes.swift").read_text(encoding="utf-8")

selection = load_selection("all")
routes = [module for module in selection.modules if module.id in selection.swift_ids]
assert routes
with tempfile.TemporaryDirectory(prefix="mgt-request-outcomes-") as tmp:
    root = Path(tmp)
    declarations = ["import Foundation"]
    for module in routes:
        declarations.append(f"enum {module.frontend.module_type} {{}}")
        declarations.append(descriptor_source(module, swift_worker=True))
    descriptors = ", ".join(f"{module.frontend.module_type}.descriptor" for module in routes)
    source = root / "Harness.swift"
    source.write_text("\n".join(declarations) + main_actor_entrypoint(f"let descriptors = [{descriptors}]\n" + HARNESS))
    host = root / "Harness"
    build_offline_fixture("backend_request_outcomes", harness_sources=[source], output=host)

    def outcomes(log):
        return [json.loads(line.split(" RequestOutcome ", 1)[1])
                for line in log.splitlines() if " RequestOutcome " in line]

    for language, locale in (("en", "en_US"), ("zh-Hans", "zh_CN")):
        home = root / locale
        contents = home / "App/Contents"
        (contents / "Helpers").mkdir(parents=True)
        for module in routes:
            manifest = contents / f"Resources/Modules/{module.id}/module.json"
            manifest.parent.mkdir(parents=True)
            manifest.write_text(json.dumps({"id": module.id}))
        launch_fixture([str(host), str(home), FixtureWorker(str(host)),
                        "-AppleLanguages", f"({language})", "-AppleLocale", locale], check=True,
                       env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                       journey="native.backend_request_outcomes", provisional=True)

        for module in routes:
            directory = home / "Library/Application Support/MacGamingTrainer" / module.id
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
            assert re.search(r"queued unsent · [A-F0-9-]+", host_log), host_log
            # A failure records its command and code, so a session log says
            # which request failed and why without quoting the worker's text.
            expected = {"initial": ("success", None), "refuse": ("error", "fixture_refused"),
                        "status": ("success", None), "uncertain": ("unknown", "unrecognized"),
                        "missing": ("unknown", "backend_timeout"), "mismatch": ("unknown", "protocol_mismatch")}

            def record(name, outcome, code=None):
                value = {"request_id": ids[name], "command": name, "outcome": outcome}
                if code:
                    value["code"] = code
                return value

            records = outcomes(backend)
            print(locale, module.id, [(item["command"], item["outcome"], item.get("code")) for item in records])
            assert records == [record(name, *result) for name, result in expected.items()]
            assert all(backend.count(item["request_id"]) == 1 for item in records)
            unscoped = (directory / "trainer-host.log").read_text()
            unscoped_records = outcomes(unscoped)
            assert unscoped_records == [record("retired", "success")]
            assert set(greetings).isdisjoint(item["request_id"] for item in records + unscoped_records)
            assert "PRIVATE-" not in backend + unscoped + host_log
