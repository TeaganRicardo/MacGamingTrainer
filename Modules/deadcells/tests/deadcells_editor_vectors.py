"""Independent Save provider replay: python3 -I -S deadcells_editor_vectors.py PROBE MODULE."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

# The isolated replay copies only this driver and the stdlib slot builder.
if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).parent))
from deadcells_save_vectors import check_slot, slot, slot_chunks  # noqa: E402


def prepare(home, module):
    manifest = (module / "module.json").read_bytes()
    (home / "module.json").write_bytes(manifest)
    spec = json.loads(manifest)
    app = spec["steamAppId"]
    filenames = ["user_0.dat", "user_012.dat", "user_0.dat.bak", "user_.dat", "user_３.dat", "user_bak.dat",
                 "dc_options.json", "customGameData_3.json", "customGameData_0_customPreset_09.json",
                 "customGameData_8_extra.json", "customGameData_0_customPreset_.json"]
    for root in spec["saveManagement"]["roots"]:
        paths = [""] if root["id"] == "local" else [f"{key}/{app}/remote" for key in ("12", "003", "shared", "１")]
        for relative in paths:
            folder = home / Path(root["path"]).relative_to("~") / relative
            folder.mkdir(parents=True)
            for name in filenames:
                (folder / name).write_bytes(b"fixture")
    fixture = home / "fixture"
    fixture.mkdir()
    (fixture / "user_0.dat").write_bytes(slot(active_scene=True, forge=((1, 2), (2, 3))))
    (fixture / "dc_options.json").write_text(
        '{"savedAssistMode":{"revealMap":false},"assistMode":{"enemyHealth":0.25},"showModsUI":true}'
    )
    (fixture / "customGameData_0.json").write_text('{"startingMoney":1,"legendary":true,"unknown":99}')
    (fixture / "customGameData_1_customPreset_3.json").write_text('{"startingMoney":2}')
    return fixture


def catalog(language):
    # These values are not read from the product labels, field tables or either editor.
    def name(en, zh):
        return zh if language == "zh-CN" else en

    def group(key, en, zh):
        return key, name(en, zh)

    def row(group, field, en, zh, value, bounds=None, owner=None):
        group_id, title = group
        owner_id, label = owner or (group_id, title)
        kind = {bool: "boolean", int: "integer", float: "number"}[type(value)]
        return dict(id=f"{group_id}.{field}", domain=group_id.split(".")[0], groupId=group_id, group=title,
                    ownerId=owner_id, owner=label, name=name(en, zh), englishName=en, valueType=kind, value=value,
                    displayValue=json.dumps(value), editable=True, operations=["set"], choices=[],
                    constraints=None if bounds is None else dict(min=bounds[0], max=bounds[1]),
                    warning=None, hasChildren=False)

    progress = group("progression", "Permanent Progression", "永久进度")
    blueprint = group("progression.blueprint", "Existing blueprint entries", "已有蓝图条目")
    sword = ("progression.blueprint.0", "FixtureSword")
    forge = group("progression.forge", "Legendary Forge", "传奇铸造所")
    rune = group("progression.rune", "Runes", "符文")
    checkpoint = group("checkpoint", "Run Checkpoint", "局内检查点")
    saved = group("assist", "Saved Assist Mode", "已保存的辅助模式")
    current = group("assistCurrent", "Current Assist Mode", "当前辅助模式")
    options = group("options", "Options", "选项")
    custom = group("custom", "Custom Mode", "自定义模式")
    # Core pages by owner: the two Boss Cell fields join the other permanent values.
    yield [progress, checkpoint], [
        row(progress, "deathMoney", "Carried gold", "继承金币", 450, (0, 99999999)),
        row(progress, "deathCells", "Carried cells", "继承细胞", 15, (0, 99999)),
        row(progress, "unlockedBossCells", "Absorbed Boss Stem Cells", "已吸收的起源细胞", 0, (0, 5)),
        row(progress, "bossRuneActivated", "Active Boss Stem Cells", "启用的起源细胞", 0, (0, 5)),
        row(blueprint, "0.unlocked", "Unlocked", "已解锁", True, owner=sword),
        row(blueprint, "0.investedCells", "Invested cells", "已投入细胞", -2, (-2, 99999), sword),
        row(forge, "1", "Invested cells", "已投入细胞", 2, (0, 99999), ("progression.forge.1", "+")),
        row(forge, "2", "Invested cells", "已投入细胞", 3, (0, 99999), ("progression.forge.2", "++")),
        row(rune, "LadderKey", "Vine Rune", "藤蔓符文", False),
        row(rune, "TeleportKey", "Teleportation Rune", "传送符文", True),
        row(rune, "BreakableGroundKey", "Ram Rune", "牧羊符文", False),
        row(rune, "WallJumpKey", "Spider Rune", "蜘蛛符文", False),
        row(rune, "HomKey", "Homunculus Rune", "人造人符文", False),
        row(rune, "CustomKey", "Customization Rune", "自定义符文", False),
        row(rune, "ScoringKey", "Challenger’s Rune", "挑战者符文", False),
        row(rune, "ExploKey", "Explorer’s Rune", "探索者符文", False),
        row(rune, "BackPackKey", "Backpack", "背包", False),
        row(checkpoint, "life", "Health", "生命", 70, (1, 99999999)),
        row(checkpoint, "maxLife", "Maximum health", "生命上限", 100, (1, 99999999)),
        row(checkpoint, "money", "Gold", "金币", 875, (0, 99999999)),
        row(checkpoint, "cells", "Cells", "细胞", 11, (0, 99999)),
    ]
    yield [saved, current, options], [
        row(saved, "revealMap", "Reveal the map", "显示全地图", False),
        dict(row(current, "enemyHealth", "Enemies’ health", "敌人生命", 0.25, (0.2, 1)), displayValue="25%", relativePercentBasis="enemyHealth"),
        row(options, "showModsUI", "Show the mod selection menu", "显示模组选择菜单", True),
    ]
    yield [custom], [
        row(custom, "startingMoney", "Starting gold", "初始金币", 1, (0, 9999999)),
        row(custom, "legendary", "Legendary equipment", "传奇装备", True),
    ]


def check_queries(replies):
    pages = [case for pair in zip(catalog("en"), catalog("zh-CN")) for case in pair]
    assert len(replies) == len(pages) == 6
    for result, (groups, rows) in zip(replies, pages):
        assert result.pop("workspaceId")
        generation = result.pop("baselineGeneration")
        assert generation
        actual = result.pop("rows")
        domains = [dict(id=key, title=title, icon="gearshape") for key, title in groups]
        assert result == dict(domains=domains, domain=None, offset=0, limit=len(rows), total=len(rows),
                              nextOffset=len(rows)), result
        assert len(actual) == len(rows)
        for observed, expected in zip(actual, rows):
            assert observed.pop("baselineGeneration") == generation
            assert type(observed["value"]) is type(expected["value"]) and observed == expected, (observed, expected)


def replay(probe, module, home):
    fixture = prepare(home, module)
    original = (fixture / "user_0.dat").read_bytes()
    batch_forge = ((1, 125), (3, 53))
    batch_original = slot(active_scene=True, forge=batch_forge)
    (home / "batch-original.dat").write_bytes(batch_original)
    # Preserve the previous Host fixture's opaque slot bytes and settings.
    backup_home = home / "backup-journey"
    roots = json.loads((home / "module.json").read_bytes())["saveManagement"]["roots"]
    backup_root = backup_home / Path(next(root["path"] for root in roots if root["id"] == "local")).relative_to("~")
    backup_root.mkdir(parents=True)
    original_slot = b"isolated Dead Cells slot\x00\xff"
    backed_up = {"user_0.dat": original_slot, "user_1.dat": original_slot + b"1",
                 "dc_options.json": b'{"showModsUI":false,"opaque":"keep"}'}
    for name, data in backed_up.items():
        (backup_root / name).write_bytes(data)
    output = subprocess.check_output([probe, home, module / "data/editor"])
    archives = list(backup_home.glob("**/snap-*/files/local"))
    assert len(archives) == 1, archives
    assert {file.name: file.read_bytes() for file in archives[0].iterdir()} == backed_up
    assert {file.name: file.read_bytes() for file in backup_root.iterdir()} == backed_up
    members, replies, defaults = json.loads(output)
    names = ["customGameData_0_customPreset_09.json", "customGameData_3.json", "dc_options.json",
             "user_0.dat", "user_012.dat"]
    assert members == [dict(rootId=root, relativePath=prefix + name)
                       for root, prefix in [("local", ""), ("steam", "003/588650/remote/"), ("steam", "12/588650/remote/")]
                       for name in names], members
    assert defaults == ["dc_options.json", None, "customGameData_0.json", "user_1.dat"]
    check_queries(replies)
    check_slot((fixture / "user_0.dat").read_bytes(), original,
               slot_chunks(active_scene=True, forge=((1, 2), (2, 3)), run=(50, 100, 321, 9), scene=(70, 100, 321, 11)))
    assert json.loads((fixture / "dc_options.json").read_bytes()) == {
        "savedAssistMode": {"revealMap": True}, "assistMode": {"enemyHealth": 0.25}, "showModsUI": True,
    }
    assert json.loads((fixture / "customGameData_0.json").read_bytes()) == {
        "startingMoney": 1, "legendary": True, "unknown": 99,
    }
    assert json.loads((fixture / "customGameData_1_customPreset_3.json").read_bytes()) == {
        "startingMoney": 42, "legendary": True, "unknown": 99,
    }
    # The two checkpoint copies change, but only the primary profile gets
    # the three progression edits. Verify the installed bytes independently.
    batch_expected = slot_chunks(active_scene=True, forge=batch_forge,
                                 run=(50, 100, 4321, 9), scene=(70, 100, 4321, 11))
    batch_expected[1] = slot_chunks(checkpoint=False, forge=((1, 333), (3, 53)),
                                   invested=17, permanent=("TeleportKey", "LadderKey"))[1]
    check_slot((fixture / "user_1.dat").read_bytes(), batch_original, batch_expected)
    print("Independent Dead Cells Save: 15 members, 6 localized pages, 52 rows, 5 applied files, "
          "explicit Steam reselection and four-edit hot Apply")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-provider-replay-") as directory:
        replay(sys.argv[1], Path(sys.argv[2]), Path(directory))
