# mgt-test: macos
"""Exercise Dead Cells Save Editor refresh and the management action with handwritten replies."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402
from swift_fixture_layout import SwiftModule, SWIFT_CORE_MODULE  # noqa: E402

WORKER = r"""
import json
from pathlib import Path
import sys
import time

home = Path.cwd()
slot1 = {"rootId": "local", "relativePath": "user_0.dat"}
slot2 = {"rootId": "local", "relativePath": "user_1.dat"}
domain = {"id": "progression", "title": "Permanent Progression"}
options = {"rootId": "local", "relativePath": "dc_options.json"}
options_domain = {"id": "options", "title": "Options"}
field = "progression.deathCells"
generation = "fixture-baseline"
opened = set()
writes = 0
assist_writes = 0
assist_fields = {
    "trapDamage": ("Trap damage", "陷阱伤害"),
    "enemyHealth": ("Enemies’ health", "敌人生命"),
    "enemyDamage": ("Enemies’ damage", "敌人伤害"),
}
assist_domains = {
    "assist": ("Saved Assist Mode", "已保存的辅助模式", 0.35, "35%"),
    "assistCurrent": ("Current Assist Mode", "当前辅助模式", 0.85, "85%"),
}


def assist_rows(domain, language):
    locale = int(language == "zh-CN")
    group = assist_domains[domain]
    return [
        {"id": f"{domain}.{field}", "baselineGeneration": generation, "domain": domain,
         "group": group[locale], "groupId": domain, "owner": group[locale], "ownerId": domain,
         "name": names[locale], "englishName": names[0], "valueType": "number",
         "value": group[2], "displayValue": group[3], "editable": True, "operations": ["set"],
         "choices": [], "constraints": {"min": 0.2, "max": 1.0}, "relativePercentBasis": field}
        for field, names in assist_fields.items()
    ]


def hold(name):
    gate = home / f"hold-{name}"
    if not gate.exists():
        return False
    gate.unlink()
    (home / f"waiting-{name}").touch()
    release = home / f"release-{name}"
    deadline = time.monotonic() + 8
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.005)
    assert release.exists(), name
    release.unlink()
    return True


def review(*actions):
    return {"baselineGeneration": generation, "actions": actions, "count": len(actions), "effectCount": 0}


for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": "deadcells", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": "deadcells"}}}), flush=True)
        continue
    command, params = request["command"], request["params"]
    module_window = (home / "module-options").exists()
    assist_window = (home / "assist-percent").exists()
    language = params.get("language", "en")
    localized_assist = [{"id": key, "title": group[int(language == "zh-CN")]}
                        for key, group in assist_domains.items()]
    if command == "save_editor_inventory":
        sources = [slot1, slot2, options] if module_window else [slot1, slot2]
        result = {"sources": sources, "targets": sources, "defaultSource": options if module_window else slot1}
    elif command == "save_editor_open":
        source = params["source"]
        if module_window:
            assert source == options and params["target"] == options, params
            workspace, initial_domain = "options", options_domain
        else:
            assert source in (slot1, slot2), params
            workspace, initial_domain = ("second" if source == slot2 else "first"), domain
            hold("open")
        opened.add(workspace)
        result = {
            "workspaceId": workspace, "baselineGeneration": generation, "sourceSHA256": "fixture-hash",
            "source": {**source, "kind": "currentFile"}, "target": params.get("target", source),
            "domains": localized_assist if assist_window else [initial_domain], "review": review(),
        }
    elif command == "save_editor_query" and assist_window:
        selected = params["domain"]
        assert opened == {"options"} and selected in assist_domains, params
        rows = assist_rows(selected, language)
        result = {"baselineGeneration": generation, "domain": selected, "domains": localized_assist,
                  "rows": rows, "total": len(rows), "offset": 0, "limit": len(rows), "nextOffset": len(rows)}
    elif command == "save_editor_query" and module_window:
        assert opened == {"options"} and params["workspaceId"] == "options" and params["domain"] == "options", params
        title = "Show the mod selection menu"
        row = {"id": "options.showModsUI", "baselineGeneration": generation, "domain": "options",
               "group": "Options", "groupId": "options", "owner": "Options", "ownerId": "options",
               "name": title, "englishName": title, "valueType": "boolean", "value": False,
               "displayValue": "false", "editable": True, "operations": ["set"], "choices": []}
        result = {"baselineGeneration": generation, "domain": "options", "domains": [options_domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
        (home / "queried-options").touch()
    elif command == "save_editor_query":
        workspace = params["workspaceId"]
        assert workspace in opened and params["domain"] == "progression", params
        held = hold("query")
        if not held:
            hold("next")
        # A valid, distinguishable old observation. The two documents
        # deliberately reuse the same baseline string and field ID.
        value = 111 if held else (15 if workspace == "first" else 23)
        row = {
            "id": field, "baselineGeneration": generation, "domain": "progression",
            "name": "Carried cells", "englishName": "Carried cells",
            "group": domain["title"], "groupId": domain["id"], "owner": domain["title"], "ownerId": domain["id"],
            "valueType": "integer", "value": value, "displayValue": str(value), "editable": True,
            "operations": ["set"], "choices": [], "constraints": {"min": 0, "max": 99999},
        }
        result = {"baselineGeneration": generation, "domain": "progression", "domains": [domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
    elif command == "save_editor_stage" and assist_window:
        selected, field_id = params["entryId"].split(".")
        assert params == {"workspaceId": "options", "baselineGeneration": generation,
                          "entryId": f"{selected}.{field_id}", "operation": "set",
                          "value": 0.75, "language": language}, params
        row = next(row for row in assist_rows(selected, language) if row["id"] == params["entryId"])
        result = review({"id": row["id"], "name": row["name"], "before": row["displayValue"],
                         "after": "75%", "operation": "set", "valueType": "number", "value": 0.75, "effects": []})
        assist_writes += 1
        (home / "assist-writes").write_text(str(assist_writes))
    elif command == "save_editor_unstage" and assist_window:
        result = review()
    elif command == "save_editor_stage":
        assert writes == 0, request
        assert params == {"workspaceId": "first", "baselineGeneration": generation, "entryId": field,
                          "operation": "set", "value": 77, "language": "en"}, params
        writes += 1
        result = review({"id": field, "name": "Carried cells", "before": "15", "after": "77", "operation": "set",
                         "valueType": "integer", "value": 77, "effects": []})
    elif command == "workshop_catalog" or command == "export_workshop":
        source = str(home / "sample.pak")
        assert params["source"] == source, params
        if command == "export_workshop":
            assert params["changes"] == {"shopPrices": 0.8} and params["destination"] == str(home), params
            result = {"sourcePath": source, "folder": str(home / "export"), "changed": {"shopPrices": 1}}
        elif "preview" in params:
            assert params["preview"] == {"shopPrices": 0.8}, params
            result = {"sourcePath": source, "changed": {"shopPrices": 1},
                      "examples": {"shopPrices": {"before": "100", "after": "80"}}}
        else:
            result = {"sourcePath": source, "rules": [{"id": "shopPrices", "titleKey": "deadcells.mod.shopPrices",
                      "category": "resources", "kind": "number", "minimum": 0, "maximum": 5, "value": 1,
                      "percentPresentation": "discount"}]}
    elif command == "save_editor_close":
        workspace = params["workspaceId"]
        opened.remove(workspace)
        (home / f"closed-{workspace}").write_text(str(writes))
        result = {}
    else:
        raise AssertionError(request)
    print(json.dumps({"id": request["id"], "type": "result", "gameID": "deadcells", "protocolVersion": 6,
                      "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True,
                      "result": result, "targetScope": {"kind": "independent"}}), flush=True)
"""


def main():
    protocol = str(json.loads((ROOT / "Modules/deadcells/module.json").read_bytes())["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-refresh-") as temporary:
        home = Path(temporary).resolve()
        for language in ("en", "zh-CN"):
            destination = home / f"{language}.lproj"
            destination.mkdir()
            shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj" / "Host.strings",
                         destination / "Host.strings")
        worker = home / "worker.py"
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol))
        swift = home / "Probe.swift"
        swift.write_text((Path(__file__).with_name("fixtures") / "SaveRefreshJourney.swift").read_text())
        core = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)
        probe = build_offline_fixture("deadcells_save_refresh_macos",
            modules=[core], support_flags=("-parse-as-library", "-swift-version", "5"),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                ROOT / "Modules/deadcells/tests/fixtures/LoadedWorkshopJourney.swift",
                swift,
            ],
            output=home / "probe",
            cwd=home,
        )
        launch_fixture(
            [probe, FixtureWorker(sys.executable), worker, home, protocol, ROOT / "Modules/deadcells"],
            journey="deadcells_save_refresh",
            provisional=True,
            cwd=home,
            check=True,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home)},
        )


if __name__ == "__main__":
    main()
