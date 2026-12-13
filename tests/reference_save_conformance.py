"""Hand an offline Save and its recovery checkpoint between real workers."""

from hashlib import sha256
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID
from reference_replay import receipt
from save_conformance import check_bytes, check_reply, require_mismatch
from Tools.headless_worker import WorkerSession
from test_reference_module_save_editor import ORIGINAL, UPDATED

SOURCE = {"rootId": "main", "relativePath": "Slot1.json"}
INDEPENDENT = {"ok": True, "targetScope": {"kind": "independent"}}


def request(worker, name, command, *, refusal=None, **params):
    reply = worker.send(dict(id=name, command=command, params=params))
    if refusal is not None:
        check_reply(name, receipt(reply), {"ok": False, "terminal": False, "outcomeUnknown": False})
        assert "result" not in reply
        error = reply["error"]
        assert (error["code"], error["presentation"]) == refusal, error
        return
    check_reply(name, receipt(reply), INDEPENDENT)
    return reply["result"]


def inspect_slot(worker, slot, expected, gold):
    opened = request(worker, "open", "save_editor_open", source=SOURCE)
    assert opened["sourceSHA256"] == sha256(expected).hexdigest()
    assert opened["recoveryPath"] is None and not opened["recoveryUnresolved"]
    workspace = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
    page = request(worker, "query", "save_editor_query", **workspace, domain="inventory")
    row, = page["rows"]
    check_reply("inventory", row, dict(
        id="gold", baselineGeneration=workspace["baselineGeneration"], domain="inventory",
        name="Gold", englishName="Gold", group="Currency", groupId="currency", owner="Player",
        ownerId="player", valueType="integer", value=gold, displayValue=str(gold),
        editable=True, operations=["set"], choices=[], constraints=None, warning=None, hasChildren=False,
    ))
    check_bytes("read only", slot.read_bytes(), expected)
    return workspace


def migration(home, manifest, first, second):
    slot = home / "ReferenceFixture/Saves/Slot1.json"
    slot.parent.mkdir(parents=True)
    slot.write_bytes(ORIGINAL)

    def start(command):
        return WorkerSession([*command, "--game", MODULE_ID], home=home, manifest=manifest)

    with start(first) as writer:
        workspace = inspect_slot(writer, slot, ORIGINAL, 12)
        stage = dict(**workspace, entryId="gold", operation="set", value=46)
        review = request(writer, "stage", "save_editor_stage", **stage)
        assert review["count"] == 1 and review["actions"][0]["value"] == 46
        check_bytes("staging", slot.read_bytes(), ORIGINAL)
        applied = request(writer, "apply", "save_editor_apply", **workspace)
        assert applied["verified"] and applied["changeCount"] == 1 and not applied["runtimeReloaded"]
        assert applied["baselineGeneration"] != workspace["baselineGeneration"]
        assert applied["installedSHA256"] == sha256(UPDATED).hexdigest()
        repeated = request(writer, "apply", "save_editor_apply", **workspace)
        check_reply("repeat apply", repeated, applied)
        request(writer, "stale", "save_editor_stage", **stage,
                refusal=("stale_baseline", "host.saveEditor.staleBaseline"))
        check_bytes("single edit", slot.read_bytes(), UPDATED)

    # Sequential ownership of the same disposable tree, never two live writers.
    with start(second) as successor:
        inspect_slot(successor, slot, UPDATED, 46)
        snapshot = applied["previousSnapshotId"]
        result = request(successor, "restore", "core.save.restore", snapshotId=snapshot)
        assert result["operation"]["restored"] and result["operation"]["snapshotId"] == snapshot
        assert len(result["snapshots"]) == 2  # one pre-apply plus one pre-restore
        check_bytes("checkpoint restore", slot.read_bytes(), ORIGINAL)

    with start(first) as reader:
        inspect_slot(reader, slot, ORIGINAL, 12)
        for name, raw in (
            ("truncated", b"{"),
            ("future", ORIGINAL.replace(b'"formatVersion":1', b'"formatVersion":2')),
            ("ambiguous", ORIGINAL.replace(b'"gold" : 12', b'"gold":1,"gold":2')),
        ):
            slot.write_bytes(raw)
            request(reader, name, "save_editor_open", source=SOURCE,
                    refusal=("invalid_request", "host.backend.error.invalidRequest"))
            check_bytes(name, slot.read_bytes(), raw)


def check_migrations(project, worker):
    manifest = project / "Modules" / MODULE_ID / "module.json"
    python = [sys.executable, "-I", "-B", "-u", project / "Backend/core/server.py"]
    swift = [worker, manifest]
    with TemporaryDirectory(prefix="mgt-save-handoff-") as root:
        migration(Path(root) / "python-first", manifest, python, swift)
        migration(Path(root) / "swift-first", manifest, swift, python)
    require_mismatch("unknown lost", check_bytes, UPDATED.replace(b', "n":1.20', b""), UPDATED)
