# mgt-test: macos
"""Exercise Hades II Swift worker Host replies and session recovery contracts."""

from hades2_test_resources import localization_files
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
FIXTURES = MODULE / "tests/fixtures"
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
import build_swift_worker
from diagnostics_report_contract import assert_diagnostic_report
from hades2_session_contract import fixture_text, run
from hades2_worker_scenes import DATA_DIR
from swift_build import build_probe, main_actor_entrypoint

_PROTOCOL_HEADER = (ROOT / "Native/CommandMailbox/MailboxProtocol.h").read_text(encoding="utf-8")
LUA_TRANSPORT_RESULT_LIMIT_BYTES = int(
    re.search(r"#define\s+MGT_MAILBOX_RESULT_CAPACITY\s+UINT32_C\((\d+)\)", _PROTOCOL_HEADER).group(1)
)
LUA_EXPRESSION_TIMEOUT_SECONDS = 2

HOST = (FIXTURES / "Hades2RecordedReadsHost.swift").read_text(encoding="utf-8")


def build(root, optimize=False):
    build_swift_worker.build_worker("hades2", root / "worker", optimize=optimize, source_overrides={
        "Hades2WorkerEntry.swift": (FIXTURES / "Hades2RecordedReads.swift").read_text(encoding="utf-8"),
    })
    main = root / "main.swift"
    main.write_text("import Foundation\n" + main_actor_entrypoint(HOST))
    build_probe("hades2_recorded_reads_host", core=True,
                          harness_sources=[main], output=root / "host")
    shutil.copyfile(MODULE / "module.json", root / "module.json")
    for table in localization_files(MODULE):
        shutil.copyfile(table, root / table.name)
    manifest = json.loads((MODULE / "module.json").read_text(encoding="utf-8"))
    reference_dir = MODULE / manifest["supportedBuild"]["referenceDirectory"]
    shutil.copyfile(reference_dir / "ui_terminology.json", root / "ui_terminology.json")


def fixture(root):
    fixture_text(root)
    limit = LUA_TRANSPORT_RESULT_LIMIT_BYTES
    frames, requests = [], []

    def request(command, **params):
        requests.append({"id": str(len(requests)), "command": command, "params": params})

    def reply(key, data, *, stale=False, ack=True, terminal=False):
        raw = json.dumps(data, ensure_ascii=False)
        total = len(raw.encode())
        if total <= limit:
            frames.append([key, "terminal:" + raw if terminal else raw])
        else:
            assert not terminal, "Use explicit terminal frame for a single native packet."
            offset = 0
            generation = key.split(":")[1] if key.startswith("catalog:") else ""
            for start in range(0, len(raw), limit // 6):
                fragment = raw[start:start + limit // 6]
                if offset:
                    frames.append(["ack", ""])
                    key = f"page:{generation}:{offset}"
                    if stale:
                        frames.append([key, '{"catalogUnavailable":true}'])
                        break
                page = {"__trainerStatusPage": fragment, "offset": offset, "totalBytes": total}
                frames.append([key, json.dumps(page, ensure_ascii=False)])
                offset += len(fragment.encode())
        if ack:
            frames.append(["ack", ""])

    def observation(generation, revision, **fields):
        retained = fields.pop("retained", [])
        return dict(fields, scene="run", status="ready",
                    __trainerObservation=dict(generation=generation, revision=revision, retained=retained))

    a, b = "A", "B"
    rewards = [{"kind": "trait", "trait": "Leaf", "group": "exact"}]
    catalog = dict(catalogGeneration=a, rewards=rewards, boons=[], occurrenceTargets=[], nativeRarityOrder=[])
    rows = dict(resources=[{"id": "Leaf", "count": 12}], currentRunTraits=[{"name": "Leaf"}], elements=[])
    large = "月🌙" * (limit // 6)
    request("hello")
    request("catalog", generation=a)
    request("status")
    reply("status:0", observation(a, 1, **rows, pageText=large, pid=1))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, pageText=large, pid=1))
    requests.append(requests[-1])
    requests.append(dict(requests[-1], params={"generation": b}))
    request("status")
    reply("status:1", observation(a, 2, money=4, retained=list(rows)))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, pageText=large), stale=True)
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, rewards=None))
    request("catalog", generation=a)
    reply("catalog:A", dict(catalog, catalogGeneration=b))
    request("catalog", generation=a)
    reply("catalog:A", catalog)
    request("status")
    reply("status:2", observation(b, 1, **rows, capabilities={"hotRestore": True}))
    request("catalog", generation=a)
    request("catalog", generation=b)
    reply("catalog:B", dict(catalog, catalogGeneration=b))
    request("catalog", generation=b)
    frames.extend([["catalog:B", '{"catalogGeneration":"B",}'], ["ack", ""]])
    request("status")
    reply("status:1", observation(b, 1, **rows), terminal=True)  # Terminal stale revision: ACK once, invalidate owner.
    request("catalog", generation=b)
    request("status")  # Explicit new baseline; do not replay the invalid body.
    reply("status:0", observation(b, 2, **rows, lastAction={"outcome": "outcome_unknown"}))
    request("status")
    reply("status:2", observation(b, 3, **rows), ack=False)
    frames.append(["ack", "fixture release failed"])
    request("status")  # Lost release: surface the same connection error without a resident call.
    transcript = dict(pid=4242, resultLimit=limit, seconds=LUA_EXPRESSION_TIMEOUT_SECONDS,
                      frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript, ensure_ascii=False))
    (root / "requests.json").write_text(json.dumps(requests))


def isolated_home(root, name):
    # The existing readings suite leaves recovery/profile cases in its home.
    isolated = root / name
    isolated.mkdir()
    for file in ("worker", "host"):
        shutil.copy2(root / file, isolated / file)
    for file in ("module.json", "ui_terminology.json", *(path.name for path in localization_files(MODULE))):
        shutil.copy2(root / file, isolated / file)
    return isolated


def check_declared_read_ownership(root):
    """Fetch one catalog per changed resident revision, never on passive status."""
    root = isolated_home(root, "catalog")
    fixture_text(root)
    frames, requests = [], []

    def request(command):
        requests.append({"id": str(len(requests)), "command": command, "params": {}})

    def observation(generation, revision, count, profile):
        return dict(scene="run", status="ready", version="1", health=20, maxHealth=50,
                    capabilities={"setResource": True, "acquireExactReward": True, "spawnReward": True},
                    resources=[dict(id="Leaf", count=count, locked=False)], elements=[], currentRunTraits=[],
                    metricOwnerScope={"profile": {"token": f"{generation}:metric:profile:{profile}"}},
                    __trainerObservation=dict(generation=generation, revision=revision, retained=[]))

    def status(before, generation, revision, count, command="status", outcome=None, profile=1, catalog_revision=1,
               action_id="modal-observed"):
        request(command)
        state = observation(generation, revision, count, profile)
        state["catalogRevision"] = catalog_revision
        if outcome:
            state["lastAction"] = dict(requestId=action_id, command="open_sell_traits", outcome=outcome)
        frames.extend([[f"status:{before}", json.dumps(state)], ["ack", ""]])

    def catalog(generation, identifier, revision=1):
        reward = dict(id=identifier, trait="Leaf", kind="trait", group="exact", acquisitionMode="ordinaryNative",
                      sourceGroup={"id": "source", "title": "神祇", "englishTitle": "Source"},
                      rarities=["Common"], supportsLevel=True)
        pickup = dict(id="MoneyDrop", kind="consumable", group="pickup", name="Money")
        frames.extend([[f"catalog:{generation}", json.dumps(dict(catalogGeneration=generation,
                        catalogRevision=revision, rewards=[reward, pickup],
                        boons=[], occurrenceTargets=[], nativeRarityOrder=["Common"]))], ["ack", ""]])

    request("hello")
    status(0, "A", 1, 0, outcome="accepted"); catalog("A", "exact-A")
    request("observe_status"); frames.append(["observe", json.dumps({"4242": "birth-A"})])
    status(1, "A", 2, 9, outcome="failed")
    status(2, "A", 3, 9, "resource_status", outcome="failed")
    status(3, "A", 4, 50, profile=2)
    request("runtime_reset"); frames.append(["observe", json.dumps({"4242": "birth-A"})])
    status(0, "B", 1, 4); catalog("B", "exact-B")
    status(1, "B", 2, 4, catalog_revision=2); catalog("B", "stale-B", 1)
    request("observe_status"); frames.append(["observe", json.dumps({"4242": "birth-A"})])
    status(2, "B", 3, 4, catalog_revision=2); catalog("B", "exact-B2", 2)
    status(3, "B", 4, 5, catalog_revision=2)
    status(4, "B", 5, 5, "resource_status", outcome="opened", catalog_revision=3, action_id="modal-refreshed")
    catalog("B", "exact-B3", 3)
    select = dict(packGroup="pickup", selection="MoneyDrop",
                  selectionEvidence={"MoneyDrop": dict(command="spawn_reward", params={"reward": "MoneyDrop"},
                                                       generation="B", prior=3)})
    request("spawn_reward")
    requests[-1]["params"] = select
    ticket = requests[-1]["id"]
    action = dict(observation("B", 6, 5, 1), catalogRevision=4, requestId=ticket, applied=True,
                  actionOutcome="completed", lastAction=dict(command="spawn_reward", requestId=ticket, outcome="completed"))
    frames.extend([["mutate:spawn_reward:B:5", json.dumps(action)], ["ack", ""]])
    catalog("B", "exact-B4", 4)
    request("spawn_reward")
    requests[-1]["params"] = select  # Same target, stale revision. No second mutation.
    transcript = dict(pid=4242, identity="birth-A", declaredWorkbench=True,
                      resultLimit=LUA_TRANSPORT_RESULT_LIMIT_BYTES, seconds=LUA_EXPRESSION_TIMEOUT_SECONDS, frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript, ensure_ascii=False))
    (root / "requests.json").write_text(json.dumps(requests))
    replies = run(root, "swift", journey="hades2.declared_read_ownership")
    assert replies[-1]["error"]["code"] == "stale_action", replies[-1]
    assert all(reply["ok"] for reply in replies[:-1]), replies
    workbenches = [reply["result"]["workbench"] for reply in replies[1:-1]]
    reports = [report["controls"] for report in workbenches]
    assert workbenches[0]["notice"]["text"]["key"] == "hades2.receipt.accepted"
    assert "notice" not in workbenches[1]  # No stale modal notice from passive observation.
    assert workbenches[2]["notice"]["text"]["key"] == "hades2.receipt.failed"
    assert workbenches[2]["notice"]["tone"] == "warning"
    assert "notice" not in workbenches[3]
    assert workbenches[-2]["notice"]["text"]["key"] == "hades2.receipt.opened"
    assert workbenches[-2]["notice"]["tone"] == "success"
    assert "notice" not in workbenches[-1]  # The later mutation cannot borrow the observed modal receipt.
    original, updated = reports[:7], reports[7:]
    first, passive, second, refreshed, other_profile, reset, replacement = [row["materials"]["resource"] for row in original]
    assert first["items"]["Leaf"]["value"] == 0 and first["catalog"]["items"]
    version = first["catalogVersion"]
    assert passive["catalogVersion"] == second["catalogVersion"] == refreshed["catalogVersion"] == version
    assert "catalog" not in passive and "catalog" not in second and second["items"]["Leaf"]["value"] == 9
    assert refreshed["catalog"] == first["catalog"] and refreshed["items"]["Leaf"]["value"] == 9
    assert first["items"]["Leaf"]["binding"]["expectedMetricOwner"] == "A:metric:profile:1"
    assert other_profile["catalog"] == first["catalog"] and other_profile["items"]["Leaf"]["value"] == 50
    assert other_profile["catalogVersion"] != version
    assert other_profile["items"]["Leaf"]["binding"] == {
        "expectedGeneration": "A", "expectedResourceVersion": other_profile["catalogVersion"],
        "expectedMetricOwner": "A:metric:profile:2"}
    assert not reset["items"] and "binding" not in original[-2]["acquireExactBoon"]
    # The real catalog localizer derives the source group; the synthetic
    # raw sourceGroup is not authoritative. The same exact group and row
    # must remain browseable after reset, without any action authority.
    source = reports[0]["exactSource"]["choices"][0]["id"]
    assert [choice["id"] for choice in original[-2]["exactSource"]["choices"]] == [source]
    assert [choice["id"] for choice in original[-2]["exactReward"]["variants"][source]["choices"]] == ["exact-A"]
    assert not original[-2]["acquireExactBoon"]["allowedSubjects"]
    assert replacement["catalogVersion"] != version and replacement["items"]["Leaf"]["value"] == 4
    assert reports[0]["acquireExactBoon"]["allowedSubjects"] == ["exact-A"]
    assert original[-1]["acquireExactBoon"]["allowedSubjects"] == ["exact-B"]
    # A raced catalog read and passive observation retain browse-only rows.
    for report in updated[:2]:
        assert not report["acquireExactBoon"]["allowedSubjects"]
        assert "binding" not in report["acquireExactBoon"]
        choices = report["exactReward"]["variants"][source]["choices"]
        assert [row["id"] for row in choices] == ["exact-B"]
    assert [report["acquireExactBoon"]["allowedSubjects"] for report in updated[2:]] == [
        ["exact-B2"], ["exact-B2"], ["exact-B3"], ["exact-B4"]]
    binding = updated[-1]["acquireExactBoon"]["binding"]["selectionEvidence"]["exact-B4"]
    assert binding["catalogRevision"] == 4
    print("hades2_declared_native_catalog_and_passive_receipts_ok")


def check_compatibility_report(root):
    # The player sees a localized result. The exported report keeps the path.
    scans = root / "scans.json"
    symbols = root / "backend/symbols.json"
    scans.write_text("[{}]")
    symbols.parent.mkdir(exist_ok=True)
    (root / "requests.json").write_text(json.dumps([dict(id="report", command="diagnostics_passive")]))
    try:
        for present in (False, True):
            if present:
                symbols.write_text("{}")
            reply, = run(root)
            check = next(item for item in assert_diagnostic_report(reply)["checks"] if item["id"] == "symbols")
            assert check["ok"] is present and check["diagnostic"] == str(symbols), check
            status = "Present" if present else "Missing"
            assert check["detail"] == "hades2.diagnostics.detail.compatibility" + status, check
    finally:
        symbols.unlink(missing_ok=True)
        scans.unlink(missing_ok=True)


def check_metric_existing_process(root):
    # Exercise actual Worker scan and publication against a synthetic compatible
    # ARM64 bundle, never a retail process. The recorded probe owns the PIDs.
    root = isolated_home(root, "metric-first-process")
    config = root / "module.json"
    original = config.read_bytes()
    manifest = json.loads(original)
    worker_uuid = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", root / "worker"], text=True)
    match = re.search(r"UUID: ([A-Fa-f0-9-]+) \(arm64\)", worker_uuid)
    assert match, worker_uuid
    manifest["supportedBuild"]["uuid"] = match[1].upper()
    supported = manifest["supportedBuild"]
    steam = root / "Library/Application Support/Steam/steamapps"
    bundle = steam / "common/Hades II/Hades II.app"
    executable = bundle / "Contents/MacOS/Hades II"
    executable.parent.mkdir(parents=True)
    shutil.copy2(root / "worker", executable)
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleExecutable="Hades II", CFBundleIdentifier=manifest["targetApplication"]["bundleIdentifier"],
        CFBundleVersion=supported["bundleVersion"])))
    (steam / "appmanifest_1145350.acf").write_text(
        f'"AppState" {{ "appid" "1145350" "installdir" "Hades II" "buildid" "{supported["steamBuildID"]}" }}')
    frames = root / "scans.json"
    marker = root / "metric-scan-fixture"
    ordinary = ("health", "maxHealth", "healthLock", "mana", "maxMana", "manaLock", "armor", "armorLock", "primedMana", "primedManaLock")
    owner, replacement = {"4242": str(bundle)}, {"4243": str(bundle)}

    def exercise(commands, scans):
        frames.write_text(json.dumps(scans))
        (root / "requests.json").write_text(json.dumps([
            {"id": str(index), "command": command, "params": {}} for index, command in enumerate(commands)]))
        replies = run(root, "swift", journey="hades2.declared_metric_first_process")
        assert all(reply["ok"] for reply in replies), replies
        return [reply["result"]["workbench"]["controls"] for reply in replies]

    def awaiting(controls):
        scope = controls["health"]["preEntry"]
        assert scope["phase"] == "awaitingOwner", controls["health"]
        for key in ordinary:
            assert controls[key]["preEntry"] == scope and not {"value", "binding", "active", "issue"} & controls[key].keys(), controls[key]
        for key in ("money", "rerolls", "grasp", "crit", "elementFire", "attackRange"):
            assert "preEntry" not in controls[key], controls[key]
        return scope

    try:
        marker.touch()
        config.write_text(json.dumps(manifest))
        first, passive, disconnected, repeated, scanned = exercise(
            ("scan", "observe_status", "disconnect", "observe_status", "scan"), (owner, owner, owner, owner))
        token = awaiting(first)
        assert awaiting(passive) == token
        assert all("preEntry" not in row["health"] for row in (disconnected, repeated, scanned))

        stopped, first_pid, verified_pid, replaced, scanned = exercise(
            ("scan", "observe_status", "scan", "observe_status", "scan"), ({}, owner, owner, replacement, replacement))
        token = awaiting(stopped)
        assert awaiting(first_pid) == token and awaiting(verified_pid) == token
        assert all("preEntry" not in row["health"] for row in (replaced, scanned))

        # Another image is another build. Its closed page says so, and offers no signature for it.
        other = dict(manifest, supportedBuild=dict(supported, uuid="00000000-0000-0000-0000-000000000000"))
        for declared, issues in ((manifest, []), (other, [f"{supported['bundleVersion']} · Steam {supported['steamBuildID']}"])):
            config.write_text(json.dumps(declared))
            frames.write_text("[{}]")
            (root / "requests.json").write_text(json.dumps([dict(id="0", command="scan", params={})]))
            reply, = run(root, "swift", journey="hades2.declared_metric_first_process")
            page = reply["result"]["workbench"]
            assert [row["text"]["arguments"][0] for row in page.get("currentIssues", [])
                    if row["id"] == "unsupportedGame"] == issues, page["currentIssues"]
            assert ("issue" in page["controls"]["prepareSigning"]) == bool(issues)
            assert "issue" not in page["controls"]["restoreSigning"], page["controls"]["restoreSigning"]
            assert "unverifiedBuild" not in json.dumps(page.get("currentIssues", [])), page["currentIssues"]
    finally:
        marker.unlink(missing_ok=True)
        frames.unlink(missing_ok=True)
        config.write_bytes(original)
        shutil.rmtree(bundle)
        (steam / "appmanifest_1145350.acf").unlink(missing_ok=True)
    print("hades2_declared_default_hero_first_process_ok")


def failed_page_release(root):
    # The old Python finally block acknowledges twice; only the first error is authoritative.
    source = root / "transcript.json"
    data = json.loads(source.read_bytes())
    frames = data["frames"]
    index = next(i for i, (key, value) in enumerate(frames) if key == "catalog:A")
    data["frames"] = frames[:index + 1] + [["ack", "lost non-final ACK"]]
    source.write_text(json.dumps(data))
    requests = root / "requests.json"
    rows = json.loads(requests.read_bytes())[:4]
    rows.append({"id": "after-loss", "command": "status", "params": {}})
    requests.write_text(json.dumps(rows))
    replies = run(root, "swift")
    error = replies[3]["error"]
    assert error["code"] == "restart_required" and error["diagnostic"] == "lost non-final ACK"
    assert replies[4]["error"] == error


def check_observations(root):
    journal = root / DATA_DIR / "runtime-recovery.json"
    journal.parent.mkdir(parents=True, exist_ok=True)
    pending = dict(schemaVersion=1, pid=4242, identity="birth-A", requests=[
        dict(id="operation", method="set_resource", requestId="prior", outcome="unknown", receipt=None),
        dict(id="known", method="set_resource", requestId="later", outcome="confirmed", receipt={"applied": True}),
    ])
    owner = {4242: "birth-A"}
    frames, requests = [], []

    def observe(targets):
        requests.append({"command": "observe_status", "id": str(len(requests))})
        frames.append(["observe", json.dumps(targets)])

    def status(health, fault=None):
        revision = 1 if health == 37 else 2
        requests.append({"command": "status", "id": str(len(requests))})
        row = dict(scene="run", status="ready", health=health, requestId="old", duplicate=False, applied=True,
                   activeFeatures={"invincibility": True}, capabilities={"setFeature": True},
                   runtimeDiagnostics={"gameSpeedAppliedValue": 2},
                   actionOutcome="completed", lootObjectId=4, lastAction={"command": "example"},
                   __trainerObservation=dict(generation="A", revision=revision, retained=[]))
        if fault == "unknown":
            row["runtimeOutcomeUnknown"] = True
        if fault == "stale":
            row["__trainerObservation"]["revision"] = 1
        frames.append([f"status:{revision - 1}", json.dumps(row)])
        if fault != "stale":
            frames.append(["ack", "fixture release failed" if fault == "release" else ""])

    observe(owner)  # No earlier resident state, even with the same recovery lifetime.
    status(37)
    observe(owner)
    observe({4242: None})
    observe({4242: "birth-B"})
    observe({99: "other"})
    observe({})
    observe({**owner, 99: "other"})
    observe(None)
    status(42)
    requests.append(requests[1])  # Serve the old receipt without replacing the current observation.
    observe(owner)
    n = 0

    def check_case(raw, *, allow_reset=True):
        nonlocal n
        transcript = dict(pid=4242, identity="birth-A", refused=True, resultLimit=8192, seconds=2, frames=frames)
        (root / "transcript.json").write_text(json.dumps(transcript))
        (root / "requests.json").write_text(json.dumps(requests))
        if raw is None:
            journal.unlink(missing_ok=True)
        else:
            journal.write_text(raw)
        closed = root / "transcript.json.closed"
        closed.unlink(missing_ok=True)
        actual = run(root, "swift")
        # BackendProcess.stop has waited for worker termination. Release the
        # source exactly once, without another resident read or ACK.
        assert json.loads(closed.read_bytes()) == dict(calls=1, frames=len(frames), allowSpeedReset=allow_reset)
        assert (journal.read_text() if journal.exists() else None) == raw
        n += len(actual)
        return actual

    for raw in (json.dumps(pending), json.dumps(dict(pending, requests=pending["requests"][1:])), "bad", None):
        actual = check_case(raw)
        assert actual[1] == actual[10]
        first = actual[0]["result"]
        assert not first["connected"] and not first["capabilities"]["setFeature"]
        assert first["status"] == ("restart_required" if raw else "disconnected")
        assert "health" not in first and actual[11]["result"]["health"] == 42
        seen = actual[2]["result"]
        assert seen["health"] == 37 and seen["runtimeImageRequired"] and "receipt" not in (seen["recovery"] or {})
        assert not {"lastAction", "duplicate", "applied", "requestId", "actionOutcome", "lootObjectId"} & seen.keys()
        assert all("health" not in row["result"] for row in actual[3:7])
        assert all("state" not in row and not row["ok"] for row in actual[7:9])
        assert actual[3]["result"]["runtimeImageRequired"] and not actual[4]["result"]["runtimeImageRequired"]
        if raw and raw != "bad":
            assert actual[3]["result"]["status"] == "restart_required"
            assert actual[4]["result"]["recovery"] is None

    for fault in ("release", "unknown", "stale"):
        frames, requests = [], []
        status(37)
        status(42, fault)
        observe(owner)
        observe({4242: "birth-B"})
        observe({4242: None})
        observe({})
        requests.append(requests[0])  # Replaying a successful reply must not revive the earlier owner state.
        observe(owner)
        for raw in (None, json.dumps(pending)):
            actual = check_case(raw, allow_reset=fault == "unknown")
            seen = actual[2]["result"]
            if fault == "unknown":
                # A current read of an earlier uncertain result remains a read.
                assert actual[1]["ok"] and seen["connected"] and seen["health"] == 42
                assert seen["status"] == ("restart_required" if raw else "ready")
            else:
                assert actual[1]["error"]["code"] == ("restart_required" if fault == "release" else "outcome_unknown")
                assert seen["status"] == "restart_required" and seen["health"] == (37 if fault == "stale" else 42)
                assert not seen["connected"] and not seen["capabilities"]["setFeature"]
                assert not seen["hasCurrentRuntimeObservations"] and not seen["activeFeatures"]["invincibility"]
            assert actual[2]["result"] == actual[7]["result"] and actual[0] == actual[6]
            assert actual[3]["result"]["status"] == "disconnected"
            assert all("health" not in row["result"] for row in actual[3:6])
    print(f"Hades II host-only observation: {n} replies checked; recovery files unchanged")


if __name__ == "__main__":
    # Short private socket pathname also fits Darwin's sockaddr_un.
    with tempfile.TemporaryDirectory(prefix="mgt-h2-", dir="/tmp") as directory:
        root = Path(directory).resolve()
        build(root)
        from hades2_worker_profiles import check_profiles
        from hades2_worker_legacy_settings_backup import check_legacy_settings_backup
        check_legacy_settings_backup(root, run)
        check_profiles(root, run)
        fixture(root)
        actual = run(root, "swift")
        assert actual[2]["targetScope"] == {"kind": "process", "pid": 4242}
        assert actual[2]["result"]["resources"][0]["officialDescription"]["en"]["text"] == "Root 🌱"
        assert actual[3] == actual[4] and actual[5]["error"]["code"] == "duplicate_conflict"
        assert actual[6]["result"]["resources"] == actual[2]["result"]["resources"]
        assert all(actual[i]["result"] == {} for i in (1, 7, 8, 9, 12, 14, 16))
        assert actual[13]["result"]["catalogGeneration"] == "B"
        assert actual[15]["error"]["code"] == "outcome_unknown" and actual[15]["error"]["completedUnconfirmed"]
        assert actual[17]["ok"] and actual[17]["result"]["lastAction"]["outcome"] == "outcome_unknown"
        assert actual[18]["error"]["code"] == "restart_required"
        assert actual[19]["error"] == actual[18]["error"]
        failed_page_release(root)
        check_declared_read_ownership(root)
        check_metric_existing_process(root)
        check_compatibility_report(root)
        print(f"Hades II diagnostic worker: {len(actual)} Host IPC replies checked")
        limit = LUA_TRANSPORT_RESULT_LIMIT_BYTES
        subprocess.run([sys.executable, "-I", "-S", MODULE / "tests/hades2_session_contract.py", root,
                        "--limit", str(limit)], check=True)
        check_observations(root)
