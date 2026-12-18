"""Save-only JSONL bootstrap for the native player-journey fixture.

All Save dispatch, workspaces, codec and transactions are production owners.
The fixture replaces only runtime startup and the physical roots/probe, so it
cannot construct a game transport or inspect a real process/save installation.
"""
import argparse
import hashlib
import json
import os
import struct
import sys
import time
from pathlib import Path

from core.adapter import GameAdapter, GameAdapterContext
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
from games.hades2.command_contract import Hades2CommandContract
from games.hades2.config import MODULE_MANIFEST

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from fixtures.hades2_save import document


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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--game", required=True)
    args = parser.parse_args()
    base = Path(os.environ["MGT_SAVE_JOURNEY_FIXTURE"]).resolve()
    if not (base / ".fixture-owned").is_file():
        raise RuntimeError("native Save fixture requires its disposable root marker")
    saves = base / "saves"
    saves.mkdir()
    variants = dict(records=os.environ.get("MGT_SAVE_JOURNEY_RECORDS") == "1",
                    container=os.environ.get("MGT_SAVE_CONTAINER_FIXTURE") == "1")
    original = document(10, "fixed-source", **variants)
    target = document(900, "initial-target", **variants)
    (saves / "Profile1.sav").write_bytes(original)
    (saves / "Profile2.sav").write_bytes(target)
    (base / "source-original.sav").write_bytes(original)
    (base / "target-newer.sav").write_bytes(document(999, "external-newer-target", **variants))
    profile = b"Profile1"
    (saves / "activeProfile").write_bytes(b"SGB1" + struct.pack("<I", len(profile)) + profile)
    (base / "initial.json").write_text(json.dumps({
        "sourceSHA256": hashlib.sha256(original).hexdigest(),
        "targetSHA256": hashlib.sha256(target).hexdigest(),
    }))
    # Authored localization fixtures exercise the production installed-text
    # reader. They are not evidence of text in a user's installed game build.
    text_root = base / "native-game/Contents/Resources/Content/Game/Text"
    text_root.mkdir(parents=True)
    for language, names in {
        "en": {"MetaCurrency": "Ashes", "GiftPoints": "Nectar",
               "ChanneledCast": "Sorceress", "NPC_Hecate_01": "Hecate",
               "HoundFamiliar": "Hecuba"},
        "zh-CN": {"MetaCurrency": "灰烬", "GiftPoints": "花蜜",
                  "ChanneledCast": "女巫", "NPC_Hecate_01": "赫卡忒",
                  "HoundFamiliar": "赫卡柏"},
    }.items():
        (text_root / f"Journey.{language}.sjson").write_text("\n".join(
            "{ Id = " + json.dumps(identifier) + " DisplayName = "
            + json.dumps(name, ensure_ascii=False) + " }"
            for identifier, name in names.items()
        ))
    if os.environ.get("MGT_SAVE_JOURNEY_RECORDS") == "1":
        scripts = base / "native-game/Contents/Resources/Content/Scripts"
        scripts.mkdir(parents=True)
        (scripts / "NPCData_Hecate.lua").write_text('''UnitSetData = {
 NPC_Hecate_01 = {
  InteractTextLineSets = {
   HecatePostTrueEnding01 = {
    { Cue = "/VO/Hecate_9999", Text = "A resettable scene" },
   },
   UnverifiedScene = {
    { Cue = "/VO/Unknown_0001", Text = "Integer speech fixture" },
   },
   HecateJourney01 = {
  { Cue = "/VO/Unknown_0001", Text = "Integer speech fixture" },
  { Cue = "/VO/Legacy_0001", Text = "Boolean speech fixture" },
   }
  }
 }
}''')
        reset = b'StoryResetData = { TextLines = { "HecateJourney01", "HecatePostTrueEnding01" } }'
        (scripts / "StoryResetData.lua").write_bytes(reset)
        (scripts / "QuestData.lua").write_text('''QuestData = {
 QuestUnlockMoros = { RewardResourceName = "GiftPoints", RewardResourceAmount = 3 },
}''')
        (scripts / "ResourceData.lua").write_text('''ResourceData = {
 GiftPoints = { OnAddedFunctionName = "OnGiftPointsAdded" },
}''')
        (scripts / "ResourceLogic.lua").write_text("-- authored reward mutation owner fixture\n")
        (scripts / "QuestLogLogic.lua").write_text("-- authored claim mutation owner fixture\n")
        # The authored text corpus has its own exact fixture digest. Keep the
        # production source scanner/parser; this proves contextual controls,
        # not compatibility with an installed supported game's source set.
        from games.hades2 import save_workspace
        investigation_type = save_workspace.NativeDialogueInvestigation
        checksum = hashlib.sha256(reset).hexdigest()
        def fixture_investigation(path):
            finding = investigation_type(path, expected_hash=checksum)
            finding.reward_owner_hashes = {name: hashlib.sha256((scripts / name).read_bytes()).hexdigest()
                for name in ("ResourceLogic.lua", "QuestLogLogic.lua", "ResourceData.lua")}
            return finding
        save_workspace.NativeDialogueInvestigation = fixture_investigation
        for language in ("en", "zh-CN"):
            directory = text_root / language
            directory.mkdir()
            (directory / f"Journey.{language}.sjson").write_text('''{ Texts = [
 { Id = "Unknown_0001" DisplayName = "Integer speech fixture" Event = "HecateJourney01" }
 { Id = "Hecate_9999" DisplayName = "A resettable scene" Event = "HecatePostTrueEnding01" }
 { Id = "Legacy_0001" DisplayName = "Boolean speech fixture" Event = "HecateJourney01" }
] }''')
    module = MODULE_MANIFEST.source_path.parent
    protocol = MODULE_MANIFEST.module_protocol_version
    spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(saves), ("Profile*.sav", "activeProfile")),),
        provider="games.hades2.save_provider:Hades2SaveProvider",
        hot_backup=True, restore_policy="hotPreferred", staged_restore=True,
    )
    adapter = SaveOnlyAdapter(GameAdapterContext(
        game_id=args.game, display_name="Hades II", module_protocol_version=protocol,
        module_dir=module, public_metadata={"protocolVersion": protocol},
        save_management=spec,
    ), game_path=base / "native-game")
    router = JsonlRequestRouter(adapter, save_data_root=base / "data",
                                target_running_probe=lambda: False)
    for raw in sys.stdin:
        request = json.loads(raw)
        with (base / "commands.jsonl").open("a") as log:
            log.write(json.dumps(request) + "\n")
        gate = base / (".hold-" + request["command"])
        deadline = time.monotonic() + 5
        while gate.exists():
            if time.monotonic() >= deadline:
                raise RuntimeError(f"native fixture did not release {request['command']}")
            time.sleep(0.005)
        print(router.handle_encoded(request), flush=True)
    adapter.close()


if __name__ == "__main__":
    main()
