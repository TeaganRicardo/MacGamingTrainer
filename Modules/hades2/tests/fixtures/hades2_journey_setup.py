"""Stage disposable saves, installed text and source attestations for the Hades II UI fixture."""
import hashlib
import json
import os
import struct
import threading
from manifest_contract import GameModuleManifest, HOST_PROTOCOL_VERSION
from headless_worker import stage_worker_localizations

from fixtures.hades2_save import document

_MANIFEST_LOCK = threading.Lock()
_MANIFEST_CACHE: dict[tuple[str, int, int], GameModuleManifest] = {}


def _cached_manifest(manifest_path):
    resolved = manifest_path.resolve()
    info = resolved.stat()
    key = (str(resolved), info.st_mtime_ns, info.st_size)
    with _MANIFEST_LOCK:
        cached = _MANIFEST_CACHE.get(key)
        if cached is not None:
            return cached
        loaded = GameModuleManifest.load(resolved)
        _MANIFEST_CACHE[key] = loaded
        return loaded


def probe_environment(manifest):
    """These bespoke executable probes use their staged module's declared locale files."""
    raw = json.loads(manifest.read_text(encoding="utf-8"))
    files = [str(manifest.parent / resource["destination"]) for resource in raw["appResources"]
             if resource["destination"].endswith((".en.json", ".zh-CN.json"))]
    return dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps(files))


def stage(base, kind, module):
    selected = _cached_manifest(module / "module.json")
    (base / "fixture-hello.json").write_text(json.dumps({
        "hostVersion": HOST_PROTOCOL_VERSION, "moduleVersion": selected.module_protocol_version,
        "gameJSON": json.dumps(selected.public_metadata()),
    }))
    manifest = json.loads((module / "module.json").read_bytes())
    manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
    (base / "module.json").write_text(json.dumps(manifest))
    stage_worker_localizations(module / "module.json", base)
    saves = base / "saves"
    saves.mkdir()
    records = kind in ("record", "core")
    variants = dict(records=records, container=kind in ("container", "core"))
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
    (hash_resource,) = (row for row in manifest["appResources"]
                        if row["source"] == "@supportedBuild/installed_source_hashes.json")
    staged_hashes = base / hash_resource["destination"]
    if not records:
        # Normal packaged Apps have the declaration even without an installed game.
        reference = module / manifest["supportedBuild"]["referenceDirectory"]
        staged_hashes.write_bytes((reference / "installed_source_hashes.json").read_bytes())
    if records:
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
        # Bind the authored scripts to the same staged source declaration as the worker.
        def digests(*files):
            return {name: hashlib.sha256((scripts / name).read_bytes()).hexdigest() for name in files}
        staged_hashes.write_text(json.dumps({"owners": {
            "storyReset": {"files": digests("StoryResetData.lua")},
            "questRewardOwners": {"files": digests("QuestLogLogic.lua", "ResourceData.lua", "ResourceLogic.lua")},
        }}))
        for language in ("en", "zh-CN"):
            directory = text_root / language
            directory.mkdir()
            (directory / f"Journey.{language}.sjson").write_text('''{ Texts = [
 { Id = "Unknown_0001" DisplayName = "Integer speech fixture" Event = "HecateJourney01" }
 { Id = "Hecate_9999" DisplayName = "A resettable scene" Event = "HecatePostTrueEnding01" }
 { Id = "Legacy_0001" DisplayName = "Boolean speech fixture" Event = "HecateJourney01" }
] }''')
