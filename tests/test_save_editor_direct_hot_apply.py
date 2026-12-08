"""Core Save Editor requests apply safely while running and refuse cold-only/racing writes."""

import hashlib
import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapter, GameAdapterContext  # noqa: E402
from core.module_manifest import SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.save_editor import (  # noqa: E402
    CatalogSaveWorkspace,
    SaveDomainSpec,
    SaveEditorSpec,
    SaveFieldCatalog,
    SaveFieldSpec,
)
from core.save_restore import SaveRestoreTransaction  # noqa: E402
from core.structured_save_edit import StructuredSaveEligibility  # noqa: E402


class _JsonCodec:
    def decode(self, raw: bytes) -> dict:
        return json.loads(raw.decode("utf-8"))

    def encode(self, doc: dict) -> bytes:
        return json.dumps(doc, sort_keys=True).encode("utf-8")

    def load(self, path: Path) -> dict:
        return self.decode(path.read_bytes())


class SaveOnlyJsonAdapter(GameAdapter):
    def __init__(self, context: GameAdapterContext) -> None:
        super().__init__(context)
        spec = SaveEditorSpec(
            codec=_JsonCodec(),
            catalog=SaveFieldCatalog(
                domains=(SaveDomainSpec("resources", {"en": "Resources", "zh-CN": "资源"}),),
                fields=(
                    SaveFieldSpec(
                        id="resource:Gold",
                        domain="resources",
                        path=("resources", "gold"),
                        names={"en": "Gold", "zh-CN": "金币"},
                        group_id="resources",
                        group_names={"en": "Resources", "zh-CN": "资源"},
                        owner_id="owner.resources",
                        owner_names={"en": "Resources", "zh-CN": "资源"},
                        value_type="integer",
                        min_value=0,
                    ),
                ),
            ),
            eligibility=StructuredSaveEligibility(
                editor_files=lambda files: [
                    {"rootId": row.root_id, "relativePath": row.relative_path, "label": row.relative_path}
                    for row in files
                    if row.relative_path.endswith(".sav")
                ],
                is_source=lambda relative_path: relative_path.endswith(".sav"),
                default_source=lambda files: (
                    {"rootId": files[0].root_id, "relativePath": files[0].relative_path} if files else None
                ),
            ),
        )
        self.save_workspaces = CatalogSaveWorkspace.registry(lambda: self.save_service, spec)

    def dispatch(self, command: str, params: dict, request_id: str):
        if command.startswith("save_editor_"):
            return self.dispatch_save_editor(command, params)
        raise AssertionError(f"unexpected command dispatch: {command}")

    def close(self) -> None:
        if self.save_workspaces is not None:
            self.save_workspaces.clear()


def make_save(gold: int, marker: str) -> bytes:
    return json.dumps({"resources": {"gold": gold}, "marker": marker}, sort_keys=True).encode("utf-8")


with tempfile.TemporaryDirectory(prefix="mgt-hot-save-core-") as temporary:
    base = Path(temporary)
    saves = base / "saves"
    saves.mkdir()
    source_bytes = make_save(12, "source")
    target_bytes = make_save(90, "target")
    source_file = saves / "Profile1.sav"
    target_file = saves / "Profile2.sav"
    source_file.write_bytes(source_bytes)
    target_file.write_bytes(target_bytes)
    spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(saves), ("Profile*.sav",)),),
        provider=None,
        hot_backup=True,
        restore_policy="stoppedOnly",
        staged_restore=True,
    )
    context = GameAdapterContext(
        "sample_game",
        "Sample Game",
        1,
        ROOT,
        {"id": "sample_game", "displayName": "Sample Game", "protocolVersion": 1},
        save_management=spec,
        home=base / "home",
    )
    adapter = SaveOnlyJsonAdapter(context)
    running = {"value": True}
    router = JsonlRequestRouter(adapter, save_data_root=base / "data", target_running_probe=lambda: running["value"])
    sequence = [0]

    def request(command, **params):
        sequence[0] += 1
        with patch("logging.exception"):
            return json.loads(
                router.handle_encoded({"id": str(sequence[0]), "command": "save_editor_" + command, "params": params})
            )

    opened = request(
        "open",
        source={"rootId": "main", "relativePath": source_file.name},
        target={"rootId": "main", "relativePath": target_file.name},
    )
    assert opened["ok"], opened
    owner = {"workspaceId": opened["result"]["workspaceId"], "baselineGeneration": opened["result"]["baselineGeneration"]}

    def stage(amount: int):
        reply = request("stage", **owner, entryId="resource:Gold", operation="set", value=amount, language="en")
        assert reply["ok"], reply

    def applied(reply, *, hot: bool):
        assert reply["ok"], reply
        result = reply["result"]
        assert result["applied"] and result["hot"] is hot and not result["runtimeReloaded"]
        assert result["baselineGeneration"] != owner["baselineGeneration"]
        owner["baselineGeneration"] = result["baselineGeneration"]
        assert source_file.read_bytes() == source_bytes
        return result

    def refused(reply, expected_bytes: bytes):
        assert not reply["ok"], "explicit cold-only Apply wrote the selected save"
        assert reply["error"]["code"] == "save_target_running", reply
        assert target_file.read_bytes() == expected_bytes
        review = request("review", **owner, language="en")
        assert review["ok"] and review["result"]["count"] == 1, review
        assert review["result"]["baselineGeneration"] == owner["baselineGeneration"]

    stage(30)
    refused(request("apply", **owner, allowRunning=False), target_bytes)
    for invalid in (None, 1, "true", [], {}):
        reply = request("apply", **owner, allowRunning=invalid)
        assert not reply["ok"] and target_file.read_bytes() == target_bytes, reply

    receipt = applied(request("apply", **owner), hot=True)
    previous = adapter.save_service.store.load_verified_snapshot(receipt["previousSnapshotId"])
    assert (previous["root"] / "files/main/Profile2.sav").read_bytes() == target_bytes
    stage(31)
    applied(request("apply", **owner), hot=True)

    running["value"] = False
    stage(29)
    applied(request("apply", **owner), hot=False)
    installed = target_file.read_bytes()
    stage(32)

    real_stage = SaveRestoreTransaction._stage_file

    def launch_after_stage(transaction, *args, **kwargs):
        staged = real_stage(transaction, *args, **kwargs)
        running["value"] = True
        return staged

    with patch.object(SaveRestoreTransaction, "_stage_file", launch_after_stage):
        refused(request("apply", **owner), installed)
    applied(request("apply", **owner), hot=True)
    assert json.loads(target_file.read_text(encoding="utf-8"))["resources"]["gold"] == 32
    assert hashlib.sha256(source_file.read_bytes()).digest() == hashlib.sha256(source_bytes).digest()
    adapter.close()

print("save_editor_direct_hot_apply_ok")
