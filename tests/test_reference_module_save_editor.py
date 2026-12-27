"""Preserve exact bytes, hot rollback and the staged snapshot through the real Swift worker."""

from hashlib import sha256
import json
from pathlib import Path
import tempfile
import sys

from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project, stage_project
from reference_save_conformance import request
from reference_save_data import ORIGINAL, UPDATED
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from Tools.headless_worker import WorkerSession


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-reference-save-") as temporary:
        root = Path(temporary)
        checkout = root / "project"
        module = create_swift_project(checkout, legacy_app=True)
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
        build_reference_worker(checkout, worker)
        home = root / "home"
        slot = home / "ReferenceFixture/Saves/Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
        failure_gate = home / "reject-install"

        def translated_name(language, expected, declaration=manifest):
            with WorkerSession([worker, declaration, "--game", MODULE_ID], home=home, manifest=manifest) as session:
                try:
                    opened = request(session, "label-open", "save_editor_open", language=language)
                    scope = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
                    row, = request(session, "label-query", "save_editor_query", **scope,
                                   domain="inventory", language=language)["rows"]
                except RuntimeError as error:
                    raise AssertionError(session.diagnostics.read().decode(errors="replace")) from error
                assert row["name"] == expected and row["englishName"] == "Gold", row
                assert slot.read_bytes() == ORIGINAL

        translated_name("en", "Gold")
        translated_name("zh-CN", "金币")
        chinese_table = manifest.parent / "reference_fixture.zh-CN.json"
        original_table = chinese_table.read_bytes()
        binary_hash = sha256(worker.read_bytes()).hexdigest()
        changed = json.loads(original_table)
        changed["entries"]["referenceFixture.worker.save.gold"] = "资源表标签"
        chinese_table.write_text(json.dumps(changed, ensure_ascii=False))
        try:
            translated_name("zh-CN", "资源表标签")
            assert sha256(worker.read_bytes()).hexdigest() == binary_hash
        finally:
            chinese_table.write_bytes(original_table)
        # A malformed package must never be repaired by source checkout text,
        # even if an explicit source-only fixture environment leaks into a launch.
        fixture_files = json.dumps([str(p) for p in (module / "resources/Localization").glob("*.json")])
        def launcher(declaration):
            return [sys.executable, "-I", "-S", "-c",
                    "import os,sys;os.environ['MGT_WORKER_LOCALIZATION_FILES']=sys.argv[1];os.execv(sys.argv[2],sys.argv[2:])",
                    fixture_files, str(worker), str(declaration), "--game", MODULE_ID]

        def reject_pack(expected, *, after_hello=None, declaration=manifest):
            witnessed = False
            try:
                with WorkerSession(launcher(declaration), home=home, manifest=manifest) as session:
                    # The module is initially accepted by WorkerMain. The locale
                    # resource loader still owns authority if its file vanishes.
                    if after_hello is not None:
                        request(session, "hello", "hello")
                        after_hello()
                    try:
                        opened = request(session, "missing-label-open", "save_editor_open", language="zh-CN")
                        scope = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
                        request(session, "missing-label-query", "save_editor_query", **scope,
                                domain="inventory", language="zh-CN")
                    except RuntimeError as error:
                        assert "worker closed stdout" in str(error), error
                        assert expected in session.diagnostics.read()
                        witnessed = True
                        raise
                    else:
                        raise AssertionError("Damaged packaged localization was repaired from fixture data")
            except RuntimeError as error:
                assert witnessed and "worker closed stdout" in str(error), error
            assert witnessed, expected

        missing = json.loads(original_table)
        del missing["entries"]["referenceFixture.worker.save.gold"]
        chinese_table.write_text(json.dumps(missing, ensure_ascii=False))
        try:
            reject_pack(b"Missing Worker localization: referenceFixture.worker.save.gold")
        finally:
            chinese_table.write_bytes(original_table)
        original_manifest = manifest.read_bytes()
        manifest_error = b"Missing or malformed Worker localization manifest/appResources"
        for resources in (None, "malformed"):
            invalid = json.loads(original_manifest)
            if resources is None:
                del invalid["appResources"]
            else:
                invalid["appResources"] = resources
            manifest.write_text(json.dumps(invalid))
            try:
                reject_pack(manifest_error)
            finally:
                manifest.write_bytes(original_manifest)
        try:
            reject_pack(manifest_error, after_hello=manifest.unlink)
        finally:
            manifest.write_bytes(original_manifest)
        # Exercise the independent runtime pack reader, not just the bundled
        # module manifest. Different resource labels identify the selected table.
        pack = manifest.parent / "pack.json"
        source = json.loads(original_manifest)
        pack_document = dict(id=MODULE_ID, packSchemaVersion=1,
                             moduleProtocolVersion=source["protocolVersion"],
                             targetApplication=source["targetApplication"], saveManagement=source["saveManagement"],
                             resources=["standalone.en.json", "standalone.zh-CN.json"])
        (pack.parent / "standalone.en.json").write_bytes((manifest.parent / "reference_fixture.en.json").read_bytes())
        pack_table = json.loads(original_table)
        pack_table["entries"]["referenceFixture.worker.save.gold"] = "独立包标签"
        (pack.parent / "standalone.zh-CN.json").write_text(json.dumps(pack_table, ensure_ascii=False))
        pack_bytes = json.dumps(pack_document).encode()
        pack.write_bytes(pack_bytes)
        translated_name("en", "Gold", pack)
        translated_name("zh-CN", "独立包标签", pack)
        # Corruption after hello tests the localization reader separately from
        # WorkerMain. A leaked fixture authority cannot supply a replacement.
        invalid_pack_bytes = [
            pack_bytes.replace(b'"resources":', rb'"resources": [], "resourc\u0065s":', 1),
            pack_bytes.replace(b'"packSchemaVersion": 1', b'"packSchemaVersion": 1.0', 1),
            original_manifest,  # A pack filename cannot fall back to module.json.
            b'{invalid json',
        ]
        for invalid in invalid_pack_bytes:
            pack.write_bytes(pack_bytes)
            reject_pack(b"Missing or malformed Worker localization manifest", declaration=pack,
                        after_hello=lambda data=invalid: pack.write_bytes(data))
            # The same bad bytes must be refused by WorkerMain before any hello.
            try:
                with WorkerSession(launcher(pack), home=home, manifest=manifest) as session:
                    assert session.process.wait(timeout=5) != 0
                    assert not session.process.stdout.read()
                    assert b"Worker failed:" in session.diagnostics.read()
            except RuntimeError as error:
                assert "worker exited with status" in str(error), error
            else:
                raise AssertionError("WorkerMain accepted a malformed runtime pack")
        # WorkerMain and the independent resource reader also recognize the
        # pack marker in a non-canonical source filename.
        alternate = pack.with_name("exported-module.json")
        alternate.write_bytes(pack_bytes)
        translated_name("zh-CN", "独立包标签", alternate)
        reject_pack(b"Missing or malformed Worker localization manifest", declaration=alternate,
                    after_hello=lambda: alternate.write_bytes(invalid_pack_bytes[0]))
        try:
            with WorkerSession(launcher(alternate), home=home, manifest=manifest) as session:
                assert session.process.wait(timeout=5) != 0
                assert not session.process.stdout.read()
                assert b"Worker failed:" in session.diagnostics.read()
        except RuntimeError as error:
            assert "worker exited with status" in str(error), error
        else:
            raise AssertionError("WorkerMain accepted an ambiguous non-canonical pack")
        pack.write_bytes(pack_bytes)
        no_resources = dict(pack_document)
        del no_resources["resources"]
        reject_pack(b"Missing or malformed Worker localization pack resources", declaration=pack,
                    after_hello=lambda: pack.write_text(json.dumps(no_resources)))
        pack.write_bytes(pack_bytes)
        reject_pack(b"Missing or malformed Worker localization manifest", declaration=pack, after_hello=pack.unlink)
        assert slot.read_bytes() == ORIGINAL and sha256(worker.read_bytes()).hexdigest() == binary_hash
        print("reference_worker_pack_authority_negative_ok")
        print("reference_worker_pack_localization_ok")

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
