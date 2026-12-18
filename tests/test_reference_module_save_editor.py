"""The reference module exercises the public Core Save contract on temporary files."""

import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

from reference_module_project import MODULE_ID, create_project, stage_project

ORIGINAL = b' { "formatVersion":1, "unknown" : { "gold":12, "raw":"\\u00e9", "n":1.20 }, "gold" : 12 }\n'
UPDATED = ORIGINAL.replace(b'"gold" : 12', b'"gold" : 46')


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-reference-save-") as temp:
        base = Path(temp)
        checkout = base / "checkout"
        module = create_project(checkout)
        home = base / "home"
        saves = home / "ReferenceFixture/Saves"
        saves.mkdir(parents=True)
        slot = saves / "Slot1.json"
        slot.write_bytes(ORIGINAL)
        manifest_path = module / "module.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["saveManagement"]["roots"][0]["path"] = str(saves.resolve())
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        resources = base / "Reference.app/Contents/Resources"
        backend = stage_project(checkout, resources)
        sys.path.insert(0, str(backend))
        from core.protocol import JsonlRequestRouter
        from core.registry import create_adapter
        from core.save_restore import SaveRestoreTransaction
        from games.reference_fixture.save_editor import FixtureSaveCodec

        codec = FixtureSaveCodec()
        assert codec.encode(codec.decode(ORIGINAL)) == ORIGINAL
        for invalid in (
            ORIGINAL.replace(b'"formatVersion":1', b'"formatVersion":2'),
            ORIGINAL.replace(b'"formatVersion":1', b'"formatVersion":true'),
            ORIGINAL.replace(b'"gold" : 12', b'"gold":1,"gold":12'),
        ):
            try:
                codec.decode(invalid)
            except ValueError:
                pass
            else:
                raise AssertionError(f"Accepted invalid fixture save: {invalid!r}")

        adapter = create_adapter(MODULE_ID, home=home)
        resource = adapter.context.module_resource_path("reference_fixture.en.json")
        assert resource.is_file() and resource.parent == resources.resolve() / "Modules" / MODULE_ID
        router = JsonlRequestRouter(adapter, target_running_probe=lambda: True)
        request_id = 0

        def request(command, **params):
            nonlocal request_id
            request_id += 1
            return router.handle({"id": str(request_id), "command": command, "params": params})

        def ok(command, **params):
            reply = request(command, **params)
            assert reply["ok"], reply
            return reply["result"]

        try:
            opened = ok("save_editor_open", language="zh-CN")
            workspace = {"workspaceId": opened["workspaceId"], "baselineGeneration": opened["baselineGeneration"]}
            assert opened["target"]["relativePath"] == "Slot1.json", opened
            rows = ok("save_editor_query", workspaceId=opened["workspaceId"], domain="inventory", language="zh-CN")["rows"]
            assert [(row["id"], row["name"], row["value"]) for row in rows] == [("gold", "金币", 12)]
            stage = {"entryId": "gold", "operation": "set", **workspace}
            review = ok("save_editor_stage", **stage, value=-1)
            assert review["validationError"]["presentation"] == "referenceFixture.saveEditor.negativeGold", review
            denied = request("save_editor_apply", **workspace)
            assert not denied["ok"] and denied["error"]["presentation"] == "referenceFixture.saveEditor.negativeGold", denied
            assert slot.read_bytes() == ORIGINAL

            ok("save_editor_stage", **stage, value=46)
            verify_state = SaveRestoreTransaction._verify_state

            def reject_installed_candidate(transaction, expected_hashes, owned_keys=None):
                if slot.read_bytes() == UPDATED:
                    return False
                return verify_state(transaction, expected_hashes, owned_keys)

            with patch.object(SaveRestoreTransaction, "_verify_state", reject_installed_candidate):
                rejected = request("save_editor_apply", **workspace)
            assert not rejected["ok"] and rejected["error"]["code"] == "restore_failed", rejected
            assert slot.read_bytes() == ORIGINAL

            opened = ok("save_editor_open")
            workspace = {"workspaceId": opened["workspaceId"], "baselineGeneration": opened["baselineGeneration"]}
            ok("save_editor_stage", entryId="gold", operation="set", value=46, **workspace)
            applied = ok("save_editor_apply", **workspace)
            assert applied["applied"] and applied["hot"], applied
            assert slot.read_bytes() == UPDATED
            _, backup = router.save_service.read_source_file("main", "Slot1.json", applied["previousSnapshotId"])
            assert backup == ORIGINAL
        finally:
            router.close()


if __name__ == "__main__":
    main()
    print("reference_module_save_editor_ok")
