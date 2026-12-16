"""Aligned module-local controls drive the Host binding and both offline workers."""

from copy import deepcopy
import json
from pathlib import Path
import sys
import tempfile

from module_contract_helpers import verify_command_swift_flags
from reference_module_project import MODULE_ID, ROOT, create_project, tool

sys.path.insert(0, str(ROOT))
from Tools.headless_worker import WorkerSession  # noqa: E402


def exercise(argv, home, manifest):
    with WorkerSession([*argv, "--game", MODULE_ID], home=home, manifest=manifest) as session:
        def send(command, **params):
            return session.send(dict(id=str(len(session.steps)), command=command, params=params))

        assert send("hello")["ok"]
        assert send("status")["result"] == dict(connected=False, enabled=True)
        assert send("set_gold", value=17)["error"]["code"] == "not_connected"
        assert send("connect")["result"] == dict(connected=True, enabled=True, gold=17)
        assert send("disable_all")["result"]["enabled"] is False
        assert send("set_enabled", value=True)["result"]["enabled"] is True
        for amount in (3, 73):
            assert send("set_gold", value=amount)["result"]["gold"] == amount
        for bad in (2, 74, True, 3.0):
            reply = send("set_gold", value=bad)
            assert not reply["ok"] and "targetScope" not in reply
            error = reply["error"]
            assert error["code"] == "invalid_value" and error["arguments"] == ["3", "73"], error
            assert error["presentation"] == "referenceFixture.error.goldRange"
        assert send("status")["result"] == dict(connected=True, enabled=True, gold=73)


def check(root):
    project = root / "checkout"
    module = create_project(project)
    source = module / "backend/cheats.py"
    original = source.read_text()
    output = module / "frontend/Generated/ReferenceFixtureCommand.generated.swift"
    contract = module / "commands.json"
    original_commands = contract.read_text()
    original_rows = json.loads(original_commands)

    def customize(rows, name, changes):
        control, = next(row["controls"] for row in rows if row["name"] == name)
        control.update(changes)

    for name, changes, reason in [
        ("set_gold", {"id": "sampleFeature"}, "Duplicate generated control ID"),
        ("set_gold", {"shortcutId": "toggleFeature"}, "Duplicate generated shortcut ID"),
        ("set_gold", {"bounds": [4, 3]}, "Invalid standard"),
        ("set_gold", {"default": 10000}, "Invalid standard"),
        ("set_enabled", {"default": 0}, "Invalid standard"),
        ("set_gold", {"labelKey": "missing.label"}, "missing.label"),
    ]:
        rows = deepcopy(original_rows)
        customize(rows, name, changes)
        contract.write_text(json.dumps(rows))
        failed = tool(project, "generate_module_commands.py", MODULE_ID, output, check=False)
        assert failed.returncode and reason in failed.stderr, failed
    rows = deepcopy(original_rows)
    next(row for row in rows if row["name"] == "set_gold")["name"] = "invalid command"
    contract.write_text(json.dumps(rows))
    invalid = tool(project, "generate_module_commands.py", MODULE_ID, output, check=False)
    assert invalid.returncode and "invalid or duplicate Swift command name" in invalid.stderr, invalid
    contract.write_text(original_commands)

    for language in ("en", "zh-CN"):
        path = module / f"frontend/Presentation/Localization/reference_fixture.{language}.json"
        table = path.read_text()
        data = json.loads(table)
        data["entries"]["referenceFixture.metric.gold"] = " "
        path.write_text(json.dumps(data))
        failed = tool(project, "generate_module_commands.py", MODULE_ID, output, check=False)
        assert failed.returncode and "missing or empty label referenceFixture.metric.gold" in failed.stderr, failed
        path.write_text(table)

    rows = deepcopy(original_rows)
    customize(rows, "set_gold", {"default": 17, "bounds": [3, 73]})
    customize(rows, "set_enabled", {"default": True})
    contract.write_text(json.dumps(rows))
    source.write_text(original.replace("(0, 9999)", "(3, 73)").replace("default_value=0", "default_value=17")
                      .replace("default_value=False", "default_value=True"))
    tool(project, "generate_module_commands.py", MODULE_ID, output)
    first = output.read_bytes()
    tool(project, "generate_module_commands.py", MODULE_ID, output)
    assert first == output.read_bytes()
    verify_command_swift_flags("ReferenceFixture", [output], """
typealias Gold = ReferenceFixtureCommand.Gold
typealias Toggle = ReferenceFixtureCommand.SampleFeature
precondition(Gold.bounds == 3...73 && Gold.defaultValue == 17)
precondition(Gold.id == "gold" && Gold.labelKey == "referenceFixture.metric.gold")
precondition(Gold.command == .setGold && Gold.params(73)["value"] as? Int == 73)
precondition(Toggle.defaultValue && Toggle.shortcutID == "toggleFeature")
precondition(Toggle.id == "sampleFeature" && Toggle.labelKey == "referenceFixture.feature.sample")
precondition(Toggle.command == .setEnabled && Toggle.params(false)["value"] as? Bool == false)
""")
    worker = root / "Worker"
    tool(project, "build_swift_worker.py", MODULE_ID, "--development", "--output", worker)
    manifest = module / "module.json"
    exercise([sys.executable, "-I", "-B", "-u", project / "Backend/core/server.py"], root / "python", manifest)
    exercise([worker, manifest], root / "swift", manifest)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory))
    print("standard_controls_ok")
