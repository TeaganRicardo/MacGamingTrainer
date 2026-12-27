"""Stage isolated real Hades II save data for the Core-only mounted pack."""
import json
import plistlib
from pathlib import Path
import shutil
import sys

ROOMS = [
    {"kind": "roomCategory", "id": "combat", "acceptsReward": True},
    {"kind": "roomCategory", "id": "miniboss", "acceptsReward": True, "warning": "biome_depth_too_low"},
    {"kind": "roomCategory", "id": "story"},
    {"kind": "roomCategory", "id": "shop", "enabled": False, "reason": "no_room_route"},
    {"kind": "reward", "id": "MaxHealthDrop"},
    {"kind": "reward", "id": "HeraUpgrade"},
]


def scene(run: str) -> dict:
    """What the scripted game reports. Of everything, the first is what the page picks by itself."""
    def exit(ordinal, reward):
        return dict(doorToken=f"{run}-d{ordinal}", ordinal=ordinal, roomName=f"F_Combat0{ordinal}", roomKind="combat",
                    reward=reward, targets=ROOMS)

    def effect(instance, name):
        return dict(generationId=run, runId=run, instanceId=f"{run}-{instance}", name=name, family="temporary", level=2,
                    sameNameCount=1, rarity="Rare", levelCapability="increaseOne", rarityCapability="setExact",
                    availableRarities=["Common", "Rare", "Epic"])

    def reward(identity, trait, mode, **fields):
        return dict(id=identity, trait=trait, name=identity, englishName=identity, group="exact", acquisitionMode=mode, **fields)

    return dict(
        generation=run,
        state=dict(status="ready", scene="run", version="1", worldActions=dict(exits=[exit(1, "MaxHealthDrop"), exit(2, "HeraUpgrade")]),
                   currentRunTraits=[effect(1, "FirstEffect"), effect(2, "SecondEffect")],
                   capabilities=dict.fromkeys(("setFeature", "worldActions", "traitMutation", "acquireExactReward", "acquireChaosPair"), True)),
        catalog=dict(boons=[], occurrenceTargets=[], nativeRarityOrder=["Common", "Rare", "Epic", "Heroic"], rewards=[
            reward("Boon1", "BoonNative1", "ordinaryNative", rarities=["Common", "Rare"], supportsLevel=True, sourceId="God"),
            reward("Boon2", "BoonNative2", "ordinaryNative", rarities=["Common", "Rare", "Epic"], supportsLevel=True, sourceId="God"),
            reward("Keepsake1", "KeepsakeNative1", "keepsake", rarities=["Common", "Rare", "Epic"], supportsLevel=False),
            reward("Blessing1", "BlessingNative1", "chaosBlessing", rarities=["Common"], supportsLevel=False),
            reward("Blessing2", "BlessingNative2", "chaosBlessing", rarities=["Common", "Epic"], supportsLevel=False),
            reward("Curse1", "CurseNative1", "chaosCurse"), reward("Curse2", "CurseNative2", "chaosCurse")]))


def scripted_worker(module: Path, output: Path) -> None:
    """The real Worker sources, with a scripted game in place of the production entry."""
    sys.path.insert(0, str(module.parents[1] / "Tools"))
    try:
        from build_swift_worker import build_worker
        entry = (module / "tests/pack_parity/worker/ScriptedHades2Game.swift").read_text(encoding="utf-8")
        build_worker("hades2", output, optimize=False, source_overrides={"Hades2WorkerEntry.swift": entry})
    finally:
        sys.path.pop(0)


def prepare_live(home: Path, module: Path) -> None:
    # The scenarios of one parity run, each with its own home beside the others, share the built Worker.
    worker = home.parents[1] / "scripted-hades2-worker"
    if not worker.is_file():
        scripted_worker(module, worker)
    live = home / "Hades2PackFixtures/live"
    live.mkdir(parents=True)
    shutil.copy2(worker, live / "hades2-worker")
    # What the Worker inspects of an installed game. The executable only needs to be a Mach-O file; nothing starts it.
    contents = live / "Library/Application Support/Steam/steamapps/common/Hades II/Hades II.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "MacOS/Hades II").hardlink_to(live / "hades2-worker")
    target = json.loads((module / "module.json").read_text(encoding="utf-8"))["targetApplication"]
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleExecutable=target["processName"], CFBundleIdentifier=target["bundleIdentifier"], CFBundleVersion="1")))
    (live / "game.json").write_text(json.dumps(scene("A")), encoding="utf-8")
    (live / "next.json").write_text(json.dumps(scene("B")), encoding="utf-8")


def prepare(home: Path, module: Path, pack: Path) -> None:
    prepare_live(home, module)
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades2_save import document
        root = home / "Library/Application Support/Supergiant Games/Hades II"
        root.mkdir(parents=True, exist_ok=True)
        (root / "Profile1.sav").write_bytes(document(12, "mounted-source"))
        (root / "Profile2.sav").write_bytes(document(49, "mounted-target"))
        # The game's own marker. Without it no save opens by itself.
        (root / "activeProfile").write_bytes(b"SGB1\x08\0\0\0Profile1")
    finally:
        sys.path.pop(0)


def verify(home: Path, module: Path, pack: Path) -> None:
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades2_save import document
        from hades2_journey_reader import read_save
        root = home / "Library/Application Support/Supergiant Games/Hades II"
        assert (root / "Profile1.sav").read_bytes() == document(12, "mounted-source")
        target = read_save(root / "Profile2.sav").roots[0]
        game = target["GameState"]
        assert game["Resources"]["MetaCurrency"] == 123
        assert game["UnknownFutureField"]["Marker"] == "mounted-source"
        members = game["AdvancedFixture"]["Members"]
        assert members[True] == "boolean key"
        assert members[1.0] == "numeric key"
        assert members["1"] == "string key"
        assert members["\udcff"] == "binary key"
        assert members["mounted-append"] == 7
    finally:
        sys.path.pop(0)
