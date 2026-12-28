"""Verify Hades II installed-source authority using only synthetic Save and Lua data."""

import hashlib
import json
from pathlib import Path
import shutil
import struct
import sys
import tempfile

TESTS = Path(__file__).resolve().parent
MODULE = TESTS.parent
ROOT = MODULE.parents[1]
sys.path[:0] = [str(TESTS), str(ROOT / "Tools"), str(ROOT / "tests")]

from hades2_raw_corpus import _lua_table, _lua_text, container, literal_lz4
from fixtures.hades2_journey_setup import probe_environment
from headless_worker import stage_worker_localizations
from macos_fixture_policy import launch_fixture
from supported_build import supported_reference_directory
from swiftpm_offline_fixture import build_offline_fixture

SNAPSHOT = supported_reference_directory("hades2") / "installed_source_hashes.json"
SOURCE = "StoryResetData.lua"
OWNERS = ("QuestLogLogic.lua", "ResourceData.lua", "ResourceLogic.lua")
SCRIPTS = {
    "QuestData.lua": 'QuestData = {\n  QuestCatchFish = { RewardResourceName = "MetaCurrency", RewardResourceAmount = 7 },\n}\n',
    "ResourceData.lua": "ResourceData = {\n  MetaCurrency = { IgnoreAsLastResourceGained = true },\n}\n",
    "ResourceLogic.lua": "-- reward mutation owner fixture\n",
    "QuestLogLogic.lua": "-- claim owner fixture\n",
    SOURCE: "StoryResetData = { TextLines = {} }",
}


def fixture_save():
    def table(*entries):
        return _lua_table(0, [(_lua_text(key), value) for key, value in entries])

    def number(value):
        return b"N" + struct.pack("<d", value)

    card = table(("Unlocked", b"1"), ("Level", number(2)), ("Equipped", b"0"))
    state = table(
        ("Resources", table(("MetaCurrency", number(12)))),
        ("QuestStatus", table(("QuestCatchFish", _lua_text("Unlocked")))),
        ("MetaUpgradeState", table(("ChanneledCast", card))),
        ("TextLinesRecord", table()),
    )
    lua = b"\x01" + table(("GameState", state), ("CurrentRun", table()))
    return container(18, literal_lz4(lua))


def exercise(binary):
    source = json.loads(SNAPSHOT.read_bytes())["owners"]
    assert set(source["storyReset"]["files"]) == {SOURCE}
    assert set(OWNERS) <= source["questRewardOwners"]["files"].keys()
    generated = (MODULE / "data/save_native_ids.json").read_text()
    assert source["storyReset"]["files"][SOURCE] not in generated
    assert "QUEST_REWARD_OWNER_SHA256" not in generated
    pinned = {digest for owner in source.values() for digest in owner["files"].values()}
    for relative in ("worker/Hades2SaveSources.swift", "worker/Hades2SaveReward.swift"):
        consumer = (MODULE / relative).read_text()
        assert not any(digest in consumer for digest in pinned), relative

    with tempfile.TemporaryDirectory(prefix="mgt-hades2-source-evidence-") as directory:
        root = Path(directory).resolve()
        module = root / "Fixture.app/Contents/Resources/Modules/hades2"
        module.mkdir(parents=True)
        manifest = module / "module.json"
        shutil.copyfile(MODULE / "module.json", manifest)
        stage_worker_localizations(MODULE / "module.json", module)
        resources = json.loads(manifest.read_bytes())["appResources"]
        (declaration,) = (row for row in resources if row["source"] == "@supportedBuild/" + SNAPSHOT.name)
        shutil.copyfile(SNAPSHOT, module / declaration["destination"])

        for name in ("game", "no-reset"):
            scripts = root / name / "sources/Scripts"
            scripts.mkdir(parents=True)
            (scripts.parent / "Text").mkdir()
            for file, text in SCRIPTS.items():
                if name == "game" or file != SOURCE:
                    (scripts / file).write_text(text, encoding="utf-8")
        (root / "source.sav").write_bytes(fixture_save())
        digests = {file: hashlib.sha256(text.encode()).hexdigest() for file, text in SCRIPTS.items()}

        def write(name, *, story=None, rewards=None):
            payload = {
                "owners": {"storyReset": {"files": {SOURCE: digests[SOURCE]} if story is None else story}}
            }
            if rewards is not None:
                payload["owners"]["questRewardOwners"] = {"files": rewards}
            (root / f"{name}.json").write_text(json.dumps(payload), encoding="utf-8")

        owners = {file: digests[file] for file in OWNERS}
        write("verified", rewards=owners)
        write("missing-reward")
        write("wrong-reward", rewards={**owners, "ResourceLogic.lua": "0" * 64})
        for owner in OWNERS:
            write("omitted-" + owner, rewards={file: digest for file, digest in owners.items() if file != owner})
        (root / "malformed.json").write_text("{not json")
        (root / "no-owners.json").write_text('{"owners": {}}')
        (root / "absent-owner.json").write_text('{"owners": {"other": {"files": {"Other.lua": "0"}}}}')
        write("empty-files", story={}, rewards={})
        write("bad-digest", story={SOURCE: "F" * 64}, rewards={"ResourceLogic.lua": "0" * 63})
        write("wrong-story-owner", story={"Other.lua": "0" * 64})
        write("path-in-file-name", story={"../" + SOURCE: "0" * 64})

        launch_fixture(
            [binary, manifest, root, source["storyReset"]["files"][SOURCE]],
            env=probe_environment(manifest), journey="hades2.installed_source_hashes", provisional=True, check=True,
        )


def native_sources(full):
    worker = MODULE / "worker"
    backend = ROOT / "Sources/Backend"
    sources = [TESTS / "fixtures/InstalledSourceHashesProbe.swift"]
    if full:
        core = ROOT / "Sources/Core/Runtime"
        sources += [
            core / "BackendWire.swift", core / "TrainerJSON.swift",
            backend / "WorkerAdapter.swift", backend / "State/BackendFiles.swift", backend / "State/AtomicFilePublication.swift",
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            *sorted((backend / "Save").glob("*.swift")),
            *(file for file in sorted(worker.glob("Hades2Save*.swift")) if file.name not in ("Hades2SaveEditor.swift", "Hades2SaveContract.swift")),
            worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
        ]
    else:
        sources += [
            backend / "Save/SaveFiles.swift", worker / "Hades2SaveSources.swift",
            worker / "Hades2SaveResources.generated.swift",
        ]
    if sys.platform == "linux":
        sources.append(backend / "State/LinuxSHA256.swift")
    return sources


def main():
    # The existing Apple codec replay runs the projection checks. This portable
    # entrypoint exercises the authority reader without requiring Compression.
    flags = ["-I", ROOT / "Native/LinuxWorker"] if sys.platform == "linux" else []
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-evidence-build-") as directory:
        root = Path(directory)
        harness, binary = root / "main.swift", root / "evidence"
        harness.write_text("try installedSourceHashes()\n")
        build_offline_fixture("hades2_installed_source_hashes", modules=[], flags=flags, output=binary, harness_sources=[*native_sources(False), harness])
        exercise(binary)


if __name__ == "__main__":
    main()
