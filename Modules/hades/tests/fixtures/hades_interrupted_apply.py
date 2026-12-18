"""A source change and an interrupted hot Apply, with separate Python/Swift writers."""

from dataclasses import replace
from hashlib import sha256
import json
from pathlib import Path
import sys
from time import perf_counter
from unittest.mock import patch

import build_swift_worker
from build_inputs import runtime_source_files
from core.save_restore import SaveRestoreError
from core.save_service import CoreSaveService
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, lua, sized
from hades_save_comparison import compare_stored_rows
from save_transaction_fixture import intercept_save_mutations
from hades_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture


def build_interrupted_worker(binary):
    def files(checkout, directory):
        for path in runtime_source_files(checkout, directory):
            yield Path(__file__).with_name("InterruptedApply.swift") if path.name == "HadesWorker.swift" else path

    with patch.object(build_swift_worker, "runtime_source_files", files):
        build_swift_worker.build_worker("hades", binary, optimize=False)


def check_interrupted_apply(root, host, manifest, fixture, invoke, binary):
    home = root / "interrupted"
    oracle = root / "oracle-interrupted"
    worker = root / "interrupted-worker"
    started = perf_counter()
    build_interrupted_worker(worker)
    print(f"mgt_hades_catalog_compile build=interrupted-worker wall_seconds={perf_counter() - started:.3f}", flush=True)
    module = root / "interrupted.json"
    metadata = json.loads(fixture.read_bytes())
    metadata["saveManagement"]["roots"][0]["path"] = "~/saves"
    module.write_text(json.dumps(metadata))
    driver = Path(__file__).with_name("hades_storage_contract.py")
    launch_fixture(
        [sys.executable, "-I", "-S", str(driver), str(host), FixtureWorker(str(binary)), str(fixture),
         FixtureWorker(str(worker)), str(module)], cwd=root, check=True,
        journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
    )

    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    untouched = [("duplicate", RawNumber("010000000000f07f")), ("duplicate", -0.0)]
    state = {"GameState": Entries([("discard", 1), ("Resources", {"MetaPoints": 12}), *untouched])}
    extra = (b"\x80", False, None)
    original = build_save(state=state, extra=extra)
    initial = {"Profile1.sav": original, "Profile2.sav": build_save(111), "Profile1_Temp.sav": build_save(33),
               "Profile2.v.sav": b"validator", "Profile2.ctrls": b"bindings", "Profile2.sjson": b"settings",
               "activeProfile": b"SGB1" + sized("Profile1"), "Hades.log": b"not a save"}
    newer = {"Profile1.sav": build_save(222), "Profile2.sav": build_save(333),
             "activeProfile": b"SGB1" + sized("Profile2")}
    before = initial | newer

    def write(folder, files):
        for name, data in files.items():
            (folder / name).write_bytes(data)

    def read(folder):
        return {p.name: p.read_bytes() for p in folder.iterdir()}

    def setup(base):
        folder = base / "saves"
        folder.mkdir(parents=True)
        write(folder, initial)
        spec = manifest.save_management
        scoped = replace(spec, roots=(replace(spec.roots[0], path=str(folder)),))
        return CoreSaveService("hades", scoped, base / "Library/Application Support/MacGamingTrainer", lambda: True)

    swift, python = setup(home), setup(oracle)
    write(home, {"new-" + name: data for name, data in newer.items()})

    def edit(label, op, **params):
        return {"id": label, "command": "save_editor_" + op,
                "params": dict(workspaceId="$open", baselineGeneration="$open", **params)}

    batch = [edit("remove", "stage", entryId="p:$open:0/1/0", operation="unset"),
             edit("amount", "stage", entryId="resource:MetaPoints", operation="set", value={"luaType": "number", "value": 47}),
             edit("review", "review", language="en")]
    first, retry = edit("interrupt", "apply"), edit("retry", "apply")
    requests = [{"id": "open", "command": "save_editor_open", "params": {"target": target}}, *batch,
                first, first, edit("retained", "review", language="en"),
                {"id": "rolledBack", "command": "core.save.list"}, retry, retry,
                {"id": "reopened", "command": "save_editor_open", "params": {"target": target}}]
    replies = invoke(home, host, requests, worker=worker, module=module)["replies"]
    for label in ("interrupt", "retry"):
        sent, replay = [reply for reply in replies if reply["id"] == label]
        assert sent == replay
    actual = {r["id"]: r for r in replies}
    assert actual["open"]["result"]["source"] == dict(source, kind="currentFile")
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert read(home / "rolled-back") == before
    rolled_back = actual["rolledBack"]["result"]
    assert not rolled_back["recoveryPaths"] and len(rolled_back["snapshots"]) == 1

    ws = HadesSaveWorkspace.open(python, target=target)
    compare_stored_rows(ws, actual["open"], batch, actual)
    generation = ws.baseline_generation
    write(oracle / "saves", newer)
    attempted = []

    def interrupt(path, perform):
        result = perform()
        if not attempted:
            attempted.append(Path(path).read_bytes())
            raise OSError("Interrupted post-install verification")
        return result

    with intercept_save_mutations(interrupt):
        try:
            ws.apply(baseline_generation=generation)
        except SaveRestoreError as failure:
            error = actual["interrupt"]["error"]
            assert error["code"] == failure.code == "restore_failed"
            assert error["presentation"] == failure.presentation
        else:
            raise AssertionError("interrupted Apply reported success")
    assert read(oracle / "saves") == before and ws.baseline_generation == generation
    assert ws.review()["count"] == 2 and not python.list_state()["recoveryPaths"]
    expected = ws.apply(baseline_generation=generation)
    saved = actual["retry"]["result"]
    for key in ("applied", "hot", "verified", "runtimeReloaded", "changeCount", "sourceSHA256", "relativePath"):
        assert saved[key] == expected[key], key
    assert saved["hot"] and saved["verified"] and not saved["runtimeReloaded"]
    assert saved["sourceSHA256"] == sha256(original).hexdigest()
    assert saved["baselineGeneration"] != actual["open"]["result"]["baselineGeneration"]
    assert saved["previousSnapshotId"] != rolled_back["snapshots"][0]["id"]
    reopened = actual["reopened"]["result"]
    assert reopened["source"] == dict(target, kind="currentFile")
    assert reopened["sourceSHA256"] == saved["installedSHA256"]

    for service, base, attempt, receipt in ((swift, home, (home / "attempt.sav").read_bytes(), saved),
                                            (python, oracle, attempted[0], expected)):
        assert read(base / "saves") == before | {"Profile2.sav": attempt}
        assert sha256(attempt).hexdigest() == receipt["installedSHA256"]
        snapshots = service.list_state()["snapshots"]
        assert len(snapshots) == 2 and receipt["previousSnapshotId"] in {s["id"] for s in snapshots}
        for snapshot in snapshots:
            archive = service.store.load_verified_snapshot(snapshot["id"])["root"]
            assert read(archive / "files/main") == {k: v for k, v in before.items() if k != "Hades.log"}
    decoded = HadesSaveDocument.from_bytes(attempted[0])
    native = HadesSaveDocument.load(home / "saves/Profile2.sav")
    wanted = {"GameState": Entries([("Resources", {"MetaPoints": 47}), *untouched])}
    payload = bytes([1 + len(extra)]) + b"".join(lua(value) for value in (wanted, *extra))
    assert native.header == decoded.header == HadesSaveDocument.from_bytes(original).header
    assert encode_lua(native.lua_values) == encode_lua(decoded.lua_values) == payload

    # Reopen through a new Host and worker after restoring the retry's checkpoint.
    restore = {"id": "restore", "command": "core.save.restore",
               "params": {"snapshotId": saved["previousSnapshotId"], "preserveCurrent": True}}
    restored, reopened = invoke(home, host, [restore, requests[-1]], worker=worker, module=module)["replies"]
    operation = restored["result"]["operation"]
    previous = python.restore(expected["previousSnapshotId"])
    assert operation["hot"] and operation["restored"] and previous["hot"] and previous["restored"]
    assert read(home / "saves") == read(oracle / "saves") == before
    assert reopened["result"]["sourceSHA256"] == sha256(newer["Profile2.sav"]).hexdigest()
    for service, rollback, apply in ((swift, operation, saved), (python, previous, expected)):
        backup = service.store.load_verified_snapshot(rollback["previousSnapshotId"])["root"]
        assert sha256((backup / "files/main/Profile2.sav").read_bytes()).hexdigest() == apply["installedSHA256"]
    print("Hades Swift Save: changed source, interrupted install, hot retry, checkpoints, restore and reopen verified")
