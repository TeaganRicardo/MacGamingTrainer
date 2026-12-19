"""Preserve exact bytes, hot rollback and the staged snapshot through the real Swift worker."""

from hashlib import sha256
from pathlib import Path
import tempfile
import sys

from reference_module_project import MODULE_ID, create_swift_project, stage_project, tool
from reference_save_conformance import request
from reference_save_data import ORIGINAL, UPDATED
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from Tools.headless_worker import WorkerSession


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-reference-save-") as temporary:
        root = Path(temporary)
        checkout = root / "project"
        module = create_swift_project(checkout)
        adapter = module / "worker/ReferenceWorker.swift"
        adapter.write_text(adapter.read_text().replace("running: { false }", "running: { true }").replace(
            "codec: ReferenceSaveCodec())", "codec: ReferenceSaveCodec(), running: { true })"
        ))
        path = checkout / "Sources/Backend/Save/SaveTransaction.swift"
        source = path.read_text()
        anchor = "            func verifySet() throws {"
        assert source.count(anchor) == 1
        path.write_text(source.replace(anchor, anchor + """
                let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("reject-install").path) {
                    throw SaveFailure.restore("Fixture rejects bytes after installation.")
                }
        """))
        resources = root / "Fixture.app/Contents/Resources"
        assert not stage_project(checkout, resources).exists()
        manifest = resources / "Modules" / MODULE_ID / "module.json"
        assert (manifest.parent / "reference_fixture.en.json").is_file()
        worker = root / "worker"
        tool(checkout, "build_swift_worker.py", MODULE_ID, "--development", "--output", worker)
        home = root / "home"
        slot = home / "ReferenceFixture/Saves/Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
        failure_gate = home / "reject-install"

        with WorkerSession([worker, manifest, "--game", MODULE_ID], home=home, manifest=manifest) as session:
            for name, raw in (
                ("future", ORIGINAL.replace(b'"formatVersion":1', b'"formatVersion":2')),
                ("boolean", ORIGINAL.replace(b'"formatVersion":1', b'"formatVersion":true')),
                ("duplicate", ORIGINAL.replace(b'"gold" : 12', b'"gold":1,"gold":12')),
            ):
                slot.write_bytes(raw)
                request(session, name, "save_editor_open",
                        refusal=("invalid_request", "host.backend.error.invalidRequest"))
                assert slot.read_bytes() == raw
            slot.write_bytes(ORIGINAL)

            def stage(name):
                opened = request(session, name + "-open", "save_editor_open", language="zh-CN")
                assert opened["target"]["relativePath"] == slot.name
                scope = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
                request(session, name + "-stage", "save_editor_stage", **scope,
                        entryId="gold", operation="set", value=46)
                return scope

            scope = stage("failed")
            assert slot.read_bytes() == ORIGINAL
            failure_gate.touch()
            reply = session.send({"id": "reject", "command": "save_editor_apply", "params": scope})
            assert not reply["ok"] and reply["error"]["code"] == "restore_failed", reply
            assert slot.read_bytes() == ORIGINAL
            failure_gate.unlink()
            scope = stage("retry")
            applied = request(session, "apply", "save_editor_apply", **scope)
            assert applied["applied"] and applied["hot"] and applied["verified"] and not applied["runtimeReloaded"]
            assert slot.read_bytes() == UPDATED
            opened = request(session, "backup", "save_editor_open", snapshotId=applied["previousSnapshotId"],
                             source={"rootId": "main", "relativePath": slot.name})
            assert opened["sourceSHA256"] == sha256(ORIGINAL).hexdigest()

            # Refusing a malformed wire value must not reconfigure retention
            # or alter a valid live slot / its pre-apply checkpoint.
            limit = (1 << 53) - 1
            policy = {"maxCount": 3, "maxBytes": limit}
            configured = request(session, "configure", "core.save.set_retention", **policy)
            assert configured["operation"] == policy
            policy_path, = home.rglob("automatic-backup-policy.json")
            policy_bytes = policy_path.read_bytes()
            snapshot = applied["previousSnapshotId"]
            refusal = ("invalid_request", "host.save.error.failed")
            for index, bad in enumerate((True, 3.0, None)):
                request(session, f"bad-count-{index}", "core.save.set_retention",
                        maxCount=bad, maxBytes=limit, refusal=refusal)
            request(session, "too-many-bytes", "core.save.set_retention", maxCount=3, maxBytes=limit + 1,
                    refusal=refusal)
            for index, bad in enumerate((1, 1.0, None)):
                request(session, f"bad-preserve-{index}", "core.save.restore", snapshotId=snapshot,
                        preserveCurrent=bad, refusal=refusal)
            state = request(session, "unchanged", "core.save.list")
            assert state["pendingRestore"] is None and state["snapshots"] == configured["snapshots"]
            assert policy_path.read_bytes() == policy_bytes and slot.read_bytes() == UPDATED
            assert (policy_path.parent / "snapshots" / snapshot / "files/main" / slot.name).read_bytes() == ORIGINAL


if __name__ == "__main__":
    main()
    print("reference_module_save_editor_ok")
