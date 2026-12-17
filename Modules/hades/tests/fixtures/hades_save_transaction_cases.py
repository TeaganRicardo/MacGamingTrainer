"""Legacy Hades adoption and verified transaction recovery cases."""

import hashlib
import json
from pathlib import Path
import stat
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

from core.adapter import GameAdapterContext
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.protocol import JsonlRequestRouter
from core.save_editor import CoreSaveWorkspace
from core.save_restore import SaveRestoreTransaction, SaveRestoreError, SaveRollbackError
import core.structured_save_edit as sse
from core.structured_save_edit import StructuredSaveEditWorkspaceLimitError
from games.hades import save_values
from games.hades.adapter import HadesAdapter
from games.hades.preferences import HadesPreferenceStore
from games.hades.save_document import HadesSaveDocument
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import build_save
from hades_save_comparison import environment
from save_transaction_fixture import intercept_save_mutations

ROOT = Path(__file__).resolve().parents[4]


def check_adoption():
    """Hades I Save Editor adoption of CoreSaveWorkspace, registry eviction/clearing, and direct hot-apply."""
    assert issubclass(HadesSaveWorkspace, CoreSaveWorkspace)


    class _DummyWorkspace:
        def __init__(self, source):
            self._source = source
            self.closed = False

        def close(self):
            self.closed = True


    class _NoRuntime:
        def close(self):
            pass

        def __getattr__(self, name):
            raise AssertionError("Hot Save fixture touched runtime: " + name)


    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-adoption-") as td:
        root = Path(td)

        # 1. Hades I adoption through CoreSaveWorkspace + JsonlRequestRouter.
        h1_saves, h1_seed_service = environment(root / "adoption/env")
        h1_ctx = GameAdapterContext(
            game_id="hades",
            display_name="Hades",
            module_protocol_version=3,
            module_dir=ROOT / "Modules/hades",
            public_metadata={"protocolVersion": 3},
            save_management=h1_seed_service.spec,
            home=root / "adoption/home",
        )
        h1_adapter = HadesAdapter(
            h1_ctx,
            runtime=SimpleNamespace(close=lambda: None),
            preferences=HadesPreferenceStore(root / "adoption/prefs.json"),
        )
        h1_router = JsonlRequestRouter(h1_adapter, save_data_root=root / "adoption/data", target_running_probe=lambda: False)
        try:
            h1_open = h1_router.handle(
                {
                    "id": "h1-open",
                    "command": "save_editor_open",
                    "params": {
                        "source": {"rootId": "main", "relativePath": "Profile1.sav"},
                        "target": {"rootId": "main", "relativePath": "Profile2.sav"},
                    },
                }
            )["result"]
            h1_ws, h1_gen = h1_open["workspaceId"], h1_open["baselineGeneration"]
            h1_stage = h1_router.handle(
                {
                    "id": "h1-stage",
                    "command": "save_editor_stage",
                    "params": {
                        "workspaceId": h1_ws,
                        "baselineGeneration": h1_gen,
                        "entryId": "resource:MetaPoints",
                        "operation": "set",
                        "value": {"luaType": "number", "value": 432},
                    },
                }
            )
            assert h1_stage["ok"] is True
            h1_apply = h1_router.handle(
                {"id": "h1-apply", "command": "save_editor_apply", "params": {"workspaceId": h1_ws, "baselineGeneration": h1_gen}}
            )
            assert h1_apply["ok"] is True and h1_apply["result"]["verified"] is True
            assert HadesSaveDocument.load(h1_saves / "Profile2.sav").lua_state["GameState"]["Resources"]["MetaPoints"] == 432
        finally:
            h1_router.close()

        # 2. Dirty HadesSaveWorkspace eviction protection + HadesAdapter registry rebind/close clearing.
        _, hades_service = environment(root / "real-ws")
        hades_reg = sse.SaveEditorWorkspaceRegistry(
            lambda: hades_service,
            inventory=HadesSaveWorkspace.inventory,
            open_workspace=lambda svc, **kw: HadesSaveWorkspace.open(svc, **kw),
            max_open=1,
        )
        hades_summary = hades_reg.open({"source": {"rootId": "main", "relativePath": "Profile1.sav"}})
        hades_ws = hades_reg[hades_summary["workspaceId"]]
        hades_ws.stage(
            "resource:MetaPoints",
            "set",
            {"luaType": "number", "value": 25},
            "en",
            baseline_generation=hades_ws.baseline_generation,
        )
        try:
            hades_reg.open({"source": {"rootId": "main", "relativePath": "Profile2.sav"}})
        except StructuredSaveEditWorkspaceLimitError as error:
            assert error.code == "workspace_limit"
            assert error.presentation == "host.save.error.workspaceLimit"
        else:
            raise AssertionError("dirty HadesSaveWorkspace was evicted")
        assert list(hades_reg._workspaces) == [hades_summary["workspaceId"]]
        hades_reg.clear()

        hades_context = GameAdapterContext(
            game_id="hades",
            display_name="Hades",
            module_protocol_version=3,
            module_dir=ROOT / "Modules/hades",
            public_metadata={"protocolVersion": 3},
            home=root / "reg-home",
        )
        reg_adapter = HadesAdapter(
            hades_context,
            runtime=SimpleNamespace(close=lambda: None),
            preferences=HadesPreferenceStore(root / "reg-prefs.json"),
        )
        assert isinstance(reg_adapter.save_workspaces, sse.SaveEditorWorkspaceRegistry)
        assert len(reg_adapter.save_workspaces) == 0
        reg_adapter.bind_save_service(hades_service)
        reg_adapter.save_workspaces._workspaces["synthetic"] = _DummyWorkspace("synthetic")
        assert len(reg_adapter.save_workspaces) == 1
        reg_adapter.bind_save_service(hades_service)
        assert len(reg_adapter.save_workspaces) == 0
        reg_adapter.save_workspaces._workspaces["synthetic"] = _DummyWorkspace("synthetic")
        reg_adapter.close()
        assert len(reg_adapter.save_workspaces) == 0

        # 3. Direct hot-apply and stopped/racing transaction guarantees for Hades I.
        hot_base = root / "hot"
        saves = hot_base / "saves"
        saves.mkdir(parents=True)
        source_bytes = build_save(12, "source")
        target_bytes = build_save(90, "target")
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
        version = json.loads((ROOT / "Modules/hades/module.json").read_text(encoding="utf-8"))["protocolVersion"]
        hot_ctx = GameAdapterContext("hades", "hades", version, ROOT / "Modules/hades", {}, save_management=spec, home=hot_base / "home")
        hot_adapter = HadesAdapter(hot_ctx, runtime=_NoRuntime(), preferences=HadesPreferenceStore(hot_base / "prefs.json"))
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
            reply = request("stage", **owner, entryId="resource:MetaPoints", operation="set", value=save_values.typed(amount), language="en")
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
        assert HadesSaveDocument.load(target_file).lua_state["GameState"]["Resources"]["MetaPoints"] == 32
        assert hashlib.sha256(source_file.read_bytes()).digest() == hashlib.sha256(source_bytes).digest()
        hot_adapter.close()

    print("hades_save_editor_adoption_ok")


def check_recovery():
    """Selected-file races, verified rollback and outcome-unknown non-replay."""
    def stage(workspace, *args):
        return workspace.stage(*args, baseline_generation=workspace.baseline_generation)


    def apply(workspace):
        return workspace.apply(baseline_generation=workspace.baseline_generation)


    def rejects(kind, action):
        try: action()
        except kind as error: return error
        raise AssertionError('Unverified transaction reported success')


    def opened(base):
        saves, service = environment(base)
        workspace = HadesSaveWorkspace.open(service, source={'rootId': 'main', 'relativePath': 'Profile1.sav'},
            target={'rootId': 'main', 'relativePath': 'Profile2.sav'})
        stage(workspace, 'resource:MetaPoints', 'set', {'luaType': 'number', 'value': 55})
        return saves, service, workspace


    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-recovery-') as temporary:
        base = Path(temporary)
        saves, service, workspace = opened(base / 'post-verify')
        captured_generation = workspace.baseline_generation
        target = saves / 'Profile2.sav'
        target.chmod(0o600)
        original = target.read_bytes()
        original_load = HadesSaveDocument.load
        unrelated = saves / 'Profile1.sjson'
        concurrent = build_save(777, 'concurrent-target-writer')

        def racing_load(cls, path):
            decoded = original_load(path)
            Path(path).write_bytes(concurrent)
            unrelated.write_bytes(b'concurrent-unrelated-settings')
            return decoded

        with patch.object(HadesSaveDocument, 'load', classmethod(racing_load)):
            rejects(SaveRestoreError, lambda: apply(workspace))
        assert target.read_bytes() == concurrent
        assert stat.S_IMODE(target.stat().st_mode) == 0o600
        assert unrelated.read_bytes() == b'concurrent-unrelated-settings'
        assert workspace.review()['count'] == 1
        assert workspace.baseline_generation == captured_generation
        assert workspace.session.recovery_path is None
        assert service.list_state()['recoveryPaths'] == []
        (snapshot,) = service.list_state()['snapshots']
        previous = service.store.load_verified_snapshot(snapshot['id'])
        assert (previous['root'] / 'files/main/Profile2.sav').read_bytes() == original

        # Target writes during baseline capture are races, even in pinned mode.
        saves, service, workspace = opened(base / 'capture-race')
        target = saves / 'Profile2.sav'
        original_capture = SaveRestoreTransaction._capture_rollback
        foreign = build_save(888, 'after-baseline')

        def racing_capture(self, *args, **kwargs):
            result = original_capture(self, *args, **kwargs)
            target.write_bytes(foreign)
            return result

        with patch.object(SaveRestoreTransaction, '_capture_rollback', racing_capture):
            rejects(SaveRestoreError, lambda: apply(workspace))
        assert target.read_bytes() == foreign
        assert workspace.review()['count'] == 1

        # The replacement happened, acknowledgement failed, then rollback failed.
        # Retained contained recovery evidence prohibits replay in this workspace.
        saves, service, workspace = opened(base / 'unknown')
        captured_generation = workspace.baseline_generation
        target = saves / 'Profile2.sav'
        original = target.read_bytes()
        calls = []

        def lost_ack_and_rollback(destination, perform):
            if Path(destination) == target.resolve():
                calls.append(destination)
                if len(calls) == 1:
                    perform()
                    raise OSError('synthetic lost write acknowledgement')
                raise OSError('synthetic failed rollback')
            return perform()

        with intercept_save_mutations(lost_ack_and_rollback):
            failure = rejects(SaveRollbackError, lambda: apply(workspace))
            assert workspace.session.recovery_path == failure.recovery_path
            assert workspace.summary()["recoveryPath"] == failure.recovery_path
            assert workspace.summary()["recoveryUnresolved"] is True
            assert workspace.summary()["recoveryPaths"] == [failure.recovery_path]
            blocked = rejects(ValueError, lambda: apply(workspace))
            assert blocked.code == "rollback_failed"
            assert blocked.recovery_path == failure.recovery_path
            assert len(calls) == 2, 'Uncertain Apply was replayed'
        recovery = Path(failure.recovery_path)
        assert recovery.is_dir() and (recovery / 'files/main/Profile2.sav').read_bytes() == original
        assert str(recovery.resolve()) in service.list_state()['recoveryPaths']
        assert workspace.review()['count'] == 1
        assert workspace.baseline_generation == captured_generation
        # A later Core service discovers evidence without restoring or deleting it.
        from core.save_service import CoreSaveService
        reloaded = CoreSaveService('hades', service.spec, base / 'unknown/data', lambda: False)
        assert str(recovery.resolve()) in reloaded.list_state()['recoveryPaths']
        assert recovery.is_dir()

    print('hades_save_editor_races_rollback_and_non_replay_ok')
