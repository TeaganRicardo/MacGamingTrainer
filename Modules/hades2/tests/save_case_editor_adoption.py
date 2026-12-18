"""Hades II Save Editor adoption of CoreSaveWorkspace, registry eviction/clearing, and direct hot-apply."""

import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(Path(__file__).resolve().parent / "fixtures")]

from core.adapter import GameAdapter, GameAdapterContext  # noqa: E402
from core.module_manifest import GameModuleManifest, SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.save_editor import CoreSaveWorkspace  # noqa: E402
from core.save_resolution import SaveProviderContext  # noqa: E402
from core.save_restore import SaveRestoreTransaction  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
import core.structured_save_edit as sse  # noqa: E402
from core.structured_save_edit import StructuredSaveEditWorkspaceLimitError  # noqa: E402
from games.hades2.adapter import Hades2Adapter
from games.hades2.command_contract import Hades2CommandContract  # noqa: E402
from games.hades2.save_document import Hades2SaveDocument, Hades2SaveHeader, LuaTable  # noqa: E402
from games.hades2.save_provider import Hades2SaveProvider  # noqa: E402
from games.hades2.save_workspace import Hades2SaveWorkspace  # noqa: E402
from hades2_adapter_fixture import hades2_adapter_context  # noqa: E402
from hades2_save import document  # noqa: E402

assert issubclass(Hades2SaveWorkspace, CoreSaveWorkspace)


class SaveOnlyAdapter(Hades2Adapter):
    def __init__(self, context, game_path=None):
        # Deliberately skip Hades runtime/debugger initialization. Inherited
        # Save methods still use the real command/workspace/service owners.
        GameAdapter.__init__(self, context)
        self._explicit_game_path = Path(game_path) if game_path is not None else None
        self._game_path = self._explicit_game_path
        self.command_contract = Hades2CommandContract(self)
        self.save_workspaces = self._create_save_workspaces()

    def dispatch(self, command, params, request_id):
        if not command.startswith("save_editor_"):
            raise AssertionError("native Save fixture attempted a non-Save command")
        return self.command_contract.dispatch(command, params, request_id)

    def metadata(self):
        return GameAdapter.metadata(self)

    def state_for_error(self):
        # This fixture has no target runtime state to project on a Save error.
        return None

    def reply_replayed(self):
        pass

    def close(self):
        self.save_workspaces.clear()


class _DummyWorkspace:
    def __init__(self, source):
        self._source = source
        self.closed = False

    def close(self):
        self.closed = True


def _sample_save_bytes(currency: float = 15.0) -> bytes:
    root_table = LuaTable(
        0,
        2,
        [
            ("GameState", LuaTable(0, 3, [("Resources", LuaTable(0, 1, [("MetaCurrency", currency)])), ("GameplayTime", 50.0), ("TotalTime", 80.0)])),
            ("CurrentRun", LuaTable(0, 0, [])),
        ],
    )
    header = Hades2SaveHeader(
        game_version=0x12,
        save_flags=0,
        timestamp=100,
        location="Crossroads",
        completed_runs=1,
        accumulated_meta_points=0,
        active_shrine_points=0,
        meta_upgrade_level=0,
        cosmetics_points=0,
        easy_mode=0,
        hard_mode=0,
        notable_lua_data=("GameState", "CurrentRun"),
        map_name="Hub_Main",
        next_map_name="F_Opening01",
    )
    return Hades2SaveDocument(header, [root_table]).to_bytes()


def _dummy_session():
    return SimpleNamespace(
        pid=None,
        pending_resume_pid=None,
        cleanup_pending=False,
        alive=lambda: False,
        close=lambda: None,
        invalidate_generation=lambda: None,
    )


with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-adoption-") as td:
    root = Path(td)

    # 1. Hades II adoption through CoreSaveWorkspace + JsonlRequestRouter.
    h2_home = root / "adoption/home"
    h2_saves = root / "adoption/saves"
    h2_saves.mkdir(parents=True)
    profile = b"Profile1"
    (h2_saves / "activeProfile").write_bytes(b"SGB1" + struct.pack("<I", len(profile)) + profile)
    (h2_saves / "Profile1.sav").write_bytes(_sample_save_bytes(15.0))
    h2_manifest = GameModuleManifest.load(ROOT / "Modules/hades2/module.json")
    h2_spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(h2_saves), ("Profile*.sav", "activeProfile")),),
        provider="games.hades2.save_provider:Hades2SaveProvider",
        hot_backup=True,
        restore_policy="hotPreferred",
        staged_restore=True,
    )
    h2_base = GameAdapterContext.from_manifest(h2_manifest, home=h2_home)
    h2_ctx = GameAdapterContext(
        game_id=h2_base.game_id,
        display_name=h2_base.display_name,
        module_protocol_version=h2_base.module_protocol_version,
        module_dir=h2_base.module_dir,
        public_metadata=h2_base.public_metadata,
        process_name=h2_base.process_name,
        save_management=h2_spec,
        executable_path_suffix=h2_base.executable_path_suffix,
        steam_launch_url=h2_base.steam_launch_url,
        home=h2_home,
    )
    h2_adapter = Hades2Adapter(
        context=h2_ctx,
        resident_session=_dummy_session(),
        time_warp_controller=object(),
        game_path=root / "AbsentHades2.app",
    )
    h2_router = JsonlRequestRouter(h2_adapter, save_data_root=root / "adoption/data", target_running_probe=lambda: False)
    try:
        h2_open = h2_router.handle({"id": "h2-open", "command": "save_editor_open", "params": {}})["result"]
        h2_ws, h2_gen = h2_open["workspaceId"], h2_open["baselineGeneration"]
        h2_stage = h2_router.handle(
            {
                "id": "h2-stage",
                "command": "save_editor_stage",
                "params": {
                    "workspaceId": h2_ws,
                    "baselineGeneration": h2_gen,
                    "entryId": "resource:MetaCurrency",
                    "operation": "set",
                    "value": 345,
                    "language": "en",
                },
            }
        )
        assert h2_stage["ok"] is True
        h2_apply = h2_router.handle(
            {"id": "h2-apply", "command": "save_editor_apply", "params": {"workspaceId": h2_ws, "baselineGeneration": h2_gen}}
        )
        assert h2_apply["ok"] is True and h2_apply["result"]["verified"] is True
        assert Hades2SaveDocument.load(h2_saves / "Profile1.sav").lua_state["GameState"]["Resources"]["MetaCurrency"] == 345.0
    finally:
        h2_router.close()

    # 2. Dirty Hades2SaveWorkspace eviction protection + Hades2Adapter registry rebind/close clearing.
    ws_saves = root / "real-ws/saves"
    ws_saves.mkdir(parents=True)
    (ws_saves / "activeProfile").write_bytes(b"SGB1" + struct.pack("<I", len(profile)) + profile)
    ws_bytes = _sample_save_bytes(10.0)
    (ws_saves / "Profile1.sav").write_bytes(ws_bytes)
    (ws_saves / "Profile2.sav").write_bytes(ws_bytes)
    ws_spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(ws_saves), ("Profile*.sav", "activeProfile")),),
        provider="games.hades2.save_provider:Hades2SaveProvider",
        hot_backup=True,
        restore_policy="hotPreferred",
        staged_restore=True,
    )
    h2_service = CoreSaveService(
        "hades2",
        ws_spec,
        root / "real-ws/data",
        lambda: False,
        provider_loader=lambda _target: Hades2SaveProvider(
            SaveProviderContext(ROOT / "Modules/hades2/backend", game_path=root / "AbsentGame.app")
        ),
    )
    h2_reg = sse.SaveEditorWorkspaceRegistry(
        lambda: h2_service,
        inventory=Hades2SaveWorkspace.inventory,
        open_workspace=lambda svc, **kw: Hades2SaveWorkspace.open(svc, game_path=svc.store.data_root / "AbsentGame.app", **kw),
        max_open=1,
    )
    h2_summary = h2_reg.open({"source": {"rootId": "main", "relativePath": "Profile1.sav"}})
    h2_ws_obj = h2_reg[h2_summary["workspaceId"]]
    h2_ws_obj.stage("playerStat:GameplayTime", "set", 123.0, language="en")
    try:
        h2_reg.open({"source": {"rootId": "main", "relativePath": "Profile2.sav"}})
    except StructuredSaveEditWorkspaceLimitError as error:
        assert error.code == "workspace_limit"
        assert error.presentation == "host.save.error.workspaceLimit"
    else:
        raise AssertionError("dirty Hades2SaveWorkspace was evicted")
    assert list(h2_reg._workspaces) == [h2_summary["workspaceId"]]
    h2_reg.clear()

    hades2_context = hades2_adapter_context(root / "reg-home")
    reg_adapter = Hades2Adapter(
        context=hades2_context,
        resident_session=_dummy_session(),
        time_warp_controller=object(),
        game_path=root / "AbsentHades2.app",
    )
    assert isinstance(reg_adapter.save_workspaces, sse.SaveEditorWorkspaceRegistry)
    assert reg_adapter._workspace_game_path() == root / "AbsentHades2.app"
    reg_adapter.bind_save_service(h2_service)
    reg_adapter.save_workspaces._workspaces["synthetic"] = _DummyWorkspace("synthetic")
    assert len(reg_adapter.save_workspaces) == 1
    reg_adapter.bind_save_service(h2_service)
    assert len(reg_adapter.save_workspaces) == 0
    reg_adapter.save_workspaces._workspaces["synthetic"] = _DummyWorkspace("synthetic")
    reg_adapter.close()
    assert len(reg_adapter.save_workspaces) == 0

    # 3. Direct hot-apply and stopped/racing transaction guarantees for Hades II.
    hot_base = root / "hot"
    saves = hot_base / "saves"
    saves.mkdir(parents=True)
    source_bytes = document(12, "source")
    target_bytes = document(90, "target")
    source_file = saves / "Profile1.sav"
    target_file = saves / "Profile2.sav"
    source_file.write_bytes(source_bytes)
    target_file.write_bytes(target_bytes)
    hot_spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(saves), ("Profile*.sav",)),),
        provider=None,
        hot_backup=True,
        restore_policy="stoppedOnly",
        staged_restore=True,
    )
    version = json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))["protocolVersion"]
    hot_ctx = GameAdapterContext("hades2", "hades2", version, ROOT / "Modules/hades2", {}, save_management=hot_spec, home=hot_base / "home")
    hot_adapter = SaveOnlyAdapter(hot_ctx)
    running = {"value": True}
    hot_router = JsonlRequestRouter(hot_adapter, save_data_root=hot_base / "data", target_running_probe=lambda: running["value"])
    sequence = [0]

    def request(command, **params):
        sequence[0] += 1
        with patch("logging.exception"):
            return json.loads(
                hot_router.handle_encoded({"id": str(sequence[0]), "command": "save_editor_" + command, "params": params})
            )

    opened = request(
        "open",
        source={"rootId": "main", "relativePath": source_file.name},
        target={"rootId": "main", "relativePath": target_file.name},
    )
    assert opened["ok"], opened
    owner = {"workspaceId": opened["result"]["workspaceId"], "baselineGeneration": opened["result"]["baselineGeneration"]}

    def stage(amount: int):
        reply = request("stage", **owner, entryId="resource:MetaCurrency", operation="set", value=amount, language="en")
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
    previous = hot_adapter.save_service.store.load_verified_snapshot(receipt["previousSnapshotId"])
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
    assert Hades2SaveDocument.load(target_file).lua_state["GameState"]["Resources"]["MetaCurrency"] == 32
    assert hashlib.sha256(source_file.read_bytes()).digest() == hashlib.sha256(source_bytes).digest()
    hot_adapter.close()

print("hades2_save_editor_adoption_ok")
