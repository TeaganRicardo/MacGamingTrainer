"""Each real Save Editor Apply owns its running-game permission."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests/fixtures"))
sys.path.insert(0, str(ROOT / "tests/fixtures/hades2"))

from core.adapter import GameAdapterContext
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.protocol import JsonlRequestRouter
from core.save_restore import SaveRestoreTransaction
from games.hades.adapter import HadesAdapter
from games.hades.preferences import HadesPreferenceStore
from games.hades.save_document import HadesSaveDocument
from games.hades import save_values
from games.hades2.save_document import Hades2SaveDocument
from hades_save import build_save
from save_editor_player_journey import SaveOnlyAdapter, document


class NoRuntime:
    def close(self):
        pass

    def __getattr__(self, name):
        raise AssertionError("Save consent fixture touched runtime: " + name)


def exercise(game):
    with tempfile.TemporaryDirectory(prefix="mgt-save-consent-" + game + "-") as temporary:
        base = Path(temporary)
        saves = base / "saves"
        saves.mkdir()
        make_bytes = build_save if game == "hades" else document
        source_bytes = make_bytes(12, "source")
        target_bytes = make_bytes(90, "target")
        source_file = saves / "Profile1.sav"
        target_file = saves / "Profile2.sav"
        source_file.write_bytes(source_bytes)
        target_file.write_bytes(target_bytes)
        spec = SaveManagementSpec(
            roots=(SaveRootSpec("main", str(saves), ("Profile*.sav",)),),
            provider=None, hot_backup=True, restore_policy="stoppedOnly", staged_restore=True,
        )
        module = ROOT / "Backend/games" / game
        version = json.loads((module / "module.json").read_text())["protocolVersion"]
        context = GameAdapterContext(game, game, version, module, {}, save_management=spec, home=base / "home")
        adapter = (HadesAdapter(context, runtime=NoRuntime(),
                               preferences=HadesPreferenceStore(base / "preferences.json"))
                   if game == "hades" else SaveOnlyAdapter(context))
        running = {"value": True}
        router = JsonlRequestRouter(adapter, save_data_root=base / "data",
                                    target_running_probe=lambda: running["value"])
        sequence = 0

        def request(command, **params):
            nonlocal sequence
            sequence += 1
            with patch("logging.exception"):
                return json.loads(router.handle_encoded({
                    "id": str(sequence), "command": "save_editor_" + command, "params": params,
                }))

        source = {"rootId": "main", "relativePath": source_file.name}
        target = {"rootId": "main", "relativePath": target_file.name}
        opened = request("open", source=source, target=target)
        assert opened["ok"], opened
        owner = {"workspaceId": opened["result"]["workspaceId"],
                 "baselineGeneration": opened["result"]["baselineGeneration"]}
        entry = "resource:" + ("MetaPoints" if game == "hades" else "MetaCurrency")

        def stage(amount):
            value = save_values.typed(amount) if game == "hades" else amount
            reply = request("stage", **owner, entryId=entry, operation="set", value=value, language="en")
            assert reply["ok"], reply

        def applied(reply, *, hot):
            assert reply["ok"], reply
            result = reply["result"]
            assert result["applied"] and result["hot"] is hot and not result["runtimeReloaded"]
            assert result["baselineGeneration"] != owner["baselineGeneration"]
            owner["baselineGeneration"] = result["baselineGeneration"]
            assert source_file.read_bytes() == source_bytes
            return result

        def refused(reply, expected_bytes):
            assert not reply["ok"], "unconsented running Apply wrote the selected save"
            assert reply["error"]["code"] == "save_target_running", reply
            assert target_file.read_bytes() == expected_bytes
            review = request("review", **owner, language="en")
            assert review["ok"] and review["result"]["count"] == 1, review
            assert review["result"]["baselineGeneration"] == owner["baselineGeneration"]

        stage(30)
        refused(request("apply", **owner), target_bytes)
        refused(request("apply", **owner, allowRunning=False), target_bytes)
        for invalid in (None, 1, "true", [], {}):
            reply = request("apply", **owner, allowRunning=invalid)
            assert not reply["ok"] and target_file.read_bytes() == target_bytes, reply

        # Declining the choice leaves the pending batch and disk unchanged;
        # an explicit later request carries permission for this one Apply.
        receipt = applied(request("apply", **owner, allowRunning=True), hot=True)
        previous = adapter.save_service.store.load_verified_snapshot(receipt["previousSnapshotId"])
        assert (previous["root"] / "files/main/Profile2.sav").read_bytes() == target_bytes
        installed = target_file.read_bytes()
        stage(31)
        refused(request("apply", **owner), installed)

        # A later stopped Apply defaults back to the cold transaction.
        running["value"] = False
        applied(request("apply", **owner), hot=False)
        installed = target_file.read_bytes()
        stage(32)

        # The game can start after the early running probe and after staging.
        # Core must refuse before replacing the selected file.
        real_stage = SaveRestoreTransaction._stage_file

        def launch_after_stage(transaction, *args, **kwargs):
            staged = real_stage(transaction, *args, **kwargs)
            running["value"] = True
            return staged

        with patch.object(SaveRestoreTransaction, "_stage_file", launch_after_stage):
            refused(request("apply", **owner), installed)
        applied(request("apply", **owner, allowRunning=True), hot=True)
        loaded = (HadesSaveDocument if game == "hades" else Hades2SaveDocument).load(target_file)
        resource = "MetaPoints" if game == "hades" else "MetaCurrency"
        assert loaded.lua_state["GameState"]["Resources"][resource] == 32
        assert hashlib.sha256(source_file.read_bytes()).digest() == hashlib.sha256(source_bytes).digest()
        adapter.close()


for selected_game in ("hades", "hades2"):
    exercise(selected_game)
print("save_editor_per_apply_hot_write_consent_ok")
