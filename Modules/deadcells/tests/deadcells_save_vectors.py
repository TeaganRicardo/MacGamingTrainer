"""Independent Dead Cells slot and settings vectors, not serialized by either codec.

Every input and every expected outcome is written here from the file format,
without the Python backend. Replay on macOS with only the prebuilt codec probe
from test_deadcells_worker_save_provider.py:

    python3 -I -S deadcells_save_vectors.py /path/to/codec enum_layouts.json settings_fields.json
"""

import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib

OPTIONS, CUSTOM = "dc_options.json", "customGameData_3_customPreset_12.json"
RUNES = ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey", "HomKey", "CustomKey", "ScoringKey",
         "ExploKey", "BackPackKey")
BOSS_RUNES = ("BossRune1", "BossRune2", "BossRune3")


def _int(number):
    return bytes((number,)) if 0 <= number < 128 else b"\x80" + struct.pack("<i", number)


def _string(value):
    encoded = value.encode()
    return _int(len(encoded) + 1) + encoded


def _hxs(schemas, data):
    names = bytearray()
    descriptions = bytearray()
    for index, (name, fields) in enumerate(schemas, 1):
        names += _string(name) + struct.pack(">H", index) + bytes(4)
        descriptions += _int(index) * 2
        descriptions += _int(len(fields) + 1)
        descriptions += b"".join(_string(key) for key, _ in fields)
        descriptions += _int(len(fields) + 1)
        descriptions += b"".join(kind for _, kind in fields)
    return b"\x04HXS\x01" + names + b"\0" + _int(len(descriptions)) + descriptions + data


def _payload(chunks):
    return b"".join(struct.pack("<I", len(chunk)) + chunk for _, chunk in sorted(chunks.items()))


def envelope(chunks):
    """Sign a format-1 envelope around the given chunk map."""
    flags = sum(chunks) | 64
    header = b"\xde\xad\xce\x11\x01" + bytes(40) + b"2026-01-01" + struct.pack("<I", flags)
    raw = header + zlib.compress(_payload(chunks), level=1)
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


def class_hash(name):
    # hxbit's runtime class identifier for an interface written inline.
    value = 1
    for char in name:
        value = (value * 223 + ord(char)) & 0x3FFFFFFF
    return 1 + value % 65423


def _same(region, actual, expected):
    if actual != expected:
        common = min(len(actual), len(expected))
        first = next((i for i in range(common) if actual[i] != expected[i]), common)
        raise AssertionError(f"{region}: mismatch at byte {first}; got {len(actual)} bytes, expected {len(expected)}")


def check_slot(encoded, original, chunks):
    # Recompression and the signature can change. The physical header fields and
    # every decompressed byte, including length prefixes and opaque chunks, cannot.
    _same("stable header", encoded[:5] + encoded[25:59], original[:5] + original[25:59])
    _same("slot chunks", zlib.decompress(encoded[59:]), _payload(chunks))
    assert encoded[5:25] == hashlib.sha1(encoded[:5] + bytes(20) + encoded[25:]).digest(), "slot signature"


def scalar_chunks(cells):
    profile = _hxs((("User", [("deathCells", b"\x01")]),), _int(1) + _int(cells))
    return {1: profile, 2: b"opaque checkpoint", 8: b"\x00other", 128: b"future\xff"}


def scalar_slot(cells):
    return envelope(scalar_chunks(cells))


def check_scalar_edit(encoded):
    check_slot(encoded, scalar_slot(300), scalar_chunks(300))


def _game_values(life, max_life, money, cells):
    values = _int(4) + _int(life) + _int(max_life) + _int(money) + _int(cells) + struct.pack("<f", 120.0) + b"\0"
    return values + _int(5) + _int(2) + _int(6) + _int(9) + b"\x01" + _string("FixtureSword") + _int(3) + _int(12)


def _scene_values(life, max_life, money, cells):
    values = _int(4) + _int(life) + _int(max_life) + _int(money) + _int(cells) + struct.pack("<f", 150.0) + b"\0"
    values += _int(5) + _int(3) + _int(6) + _int(-1) + b"\x01" + _string("StartSword") + _int(3) + _int(12)
    values += _int(7) + _int(-1) + b"\x01" + _string("StartBow") + _int(2) + _int(8)
    return values + b"\0fixture scene entity data\xff"


def slot_chunks(*, checkpoint=True, opaque_game=False, active_scene=False, forge=(), money=450, cells=15, boss=0,
                unlocked=True, invested=-2, permanent=("TeleportKey",), run=(50, 100, 500, 9),
                scene=(70, 100, 875, 11)):
    """A format-1 slot. ``run`` is the entered-run copy; ``scene`` the active game copy."""
    item = (
        "tool.ItemProgress",
        [("itemId", b"\x04"), ("investedCells", b"\x01"), ("isNew", b"\x03"), ("unlocked", b"\x03")],
    )
    meta = (
        "tool.ItemMetaManager",
        [("itemProgress", b"\x09\x06" + _string(item[0])), ("permanentItems", b"\x09\x04")],
    )
    user = (
        "User",
        [("deathMoney", b"\x01"), ("deathCells", b"\x01"), ("bossRuneActivated", b"\x01"),
         ("itemMeta", b"\x06" + _string(meta[0]))],
    )
    if forge:
        meta[1].append(("forgeInvestedCells", b"\x08\x01\x01"))
    user_data = _int(1) + _int(money) + _int(cells) + _int(boss) + _int(2)
    user_data += _int(2) + _int(3) + _string("FixtureSword") + _int(invested) + b"\0" + bytes((unlocked,))
    user_data += _int(len(permanent) + 1) + b"".join(_string(name) for name in permanent)
    if forge:
        user_data += _int(len(forge) + 1) + b"".join(_int(tier) + _int(amount) for tier, amount in forge)
    chunks = {1: _hxs((user, meta, item), user_data), 8: struct.pack("<d", 126.0)}
    if checkpoint:
        blade = (
            "tool.InventItem",
            [("permanentId", b"\x01"), ("kind", b"\x07" + _string("tool.InventItemKind")),
             ("_itemLevel", b"\x01"), ("ammo", b"\x01")],
        )
        inventory = ("tool.Inventory", [("items", b"\x09\x06" + _string(blade[0]))])
        game_data = (
            "tool.GameData",
            [("life", b"\x01"), ("maxLife", b"\x01"), ("money", b"\x01"), ("cells", b"\x01"),
             ("gameTimeS", b"\x02"), ("stopGameTime", b"\x03"), ("inventory", b"\x06" + _string(inventory[0]))],
        )
        chunks[4] = _hxs((user, meta, item, game_data, inventory, blade), user_data + _game_values(*run))
        game_fields = [("data", b"\x06" + _string(game_data[0]))]
        values = _game_values(*run)
        if active_scene:
            game_fields.append(("scene", b"\x12"))
            values = _scene_values(*scene)
        game = ("pr.Game", game_fields)
        chunks[2] = (
            b"unrecognized checkpoint graph"
            if opaque_game
            else _hxs((game, game_data, inventory, blade), _int(8) + values)
        )
    return chunks


def slot(**options):
    return envelope(slot_chunks(**options))


def signed(flags, compressed):
    raw = b"\xde\xad\xce\x11\x01" + bytes(40) + b"2026-01-01" + struct.pack("<I", flags) + compressed
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


def blueprint_chunks(same_record, first="SameID", second="SameID", unlocked=True):
    item = ("tool.ItemProgress", [("itemId", b"\x04"), ("unlocked", b"\x03")])
    meta = ("tool.ItemMetaManager", [("itemProgress", b"\x09\x06" + _string(item[0]))])
    user = ("User", [("deathMoney", b"\x01"), ("itemMeta", b"\x06" + _string(meta[0]))])
    row = _string(first) + bytes((unlocked,))
    tail = _int(3) if same_record else _int(4) + _string(second) + b"\x01"
    return {1: _hxs((user, meta, item), b"\x01\x32\x02\x03\x03" + row + tail)}


def opaque_chunks(money=2**53 + 1, cells=50):
    # An unrelated vector, string map, nullable, self-reference and no-save
    # descriptor precede the two editable scalar leaves.
    user = ("User", [
        ("list", b"\x0c\x01"), ("map", b"\x08\x04\x01"), ("option", b"\x0d\x01"),
        ("self", b"\x06" + _string("User")), ("ignored", b"\x16\x01"),
        ("deathMoney", b"\x10"), ("deathCells", b"\x0b\x01"),
    ])
    data = b"\x01\x02\x2a\x02" + _string("Key") + b"\x01\x01\x09\x01" + struct.pack("<q", money) + _int(cells)
    return {1: _hxs((user,), data), 128: b"\0unchanged\xff"}


def inline_chunks(cells=0):
    # The interface is first defined with its big-endian runtime class hash.
    # An inline value carries both nullable and mandatory properties.
    child = ("TestChild", [("flag", b"\x11\x01")])
    interface = b"\x13" + _string("TestInterface")
    inline = b"\x0a\x03\x04" + _string("title") + b"\x00\x04\x03\x00\x01"
    user = ("User", [
        ("child", interface), ("again", interface), ("inline", inline),
        ("raw", b"\x05"), ("deathCells", b"\x15\x01"),
    ])
    data = _int(1) + _int(2) + struct.pack(">H", class_hash(child[0])) + _int(3) + _int(2)
    data += _int(2) + _string("中文") + _int(-3) + b"\x04abc" + _int(cells)
    return {1: _hxs((user, child), data)}


def scalar_field(descriptor, value):
    return {1: _hxs((("User", [("deathCells", descriptor)]),), _int(1) + value)}


def slot_entries(*, money=450, cells=15, unlocked=True, invested=-2, forge=(), permanent=("TeleportKey",),
                 boss=0, checkpoint=(50, 100, 500, 9)):
    """Expected catalog order: profile, blueprints, unique forge tiers, runes, Boss Cells, checkpoint."""
    rows = [["progression.deathMoney", money, ""], ["progression.deathCells", cells, ""],
            ["progression.blueprint.0.unlocked", unlocked, "FixtureSword"],
            ["progression.blueprint.0.investedCells", invested, "FixtureSword"]]
    rows += [[f"progression.forge.{tier}", value, label] for tier, value, label in forge]
    rows += [[f"progression.rune.{rune}", rune in permanent, ""] for rune in RUNES]
    rows += [["progression.unlockedBossCells", sum(rune in permanent for rune in BOSS_RUNES), ""],
             ["progression.bossRuneActivated", boss, ""]]
    if checkpoint:
        rows += [[f"checkpoint.{name}", value, ""] for name, value in zip(("life", "maxLife", "money", "cells"),
                                                                       checkpoint)]
    return rows


def _unknown_slot(key):
    return f"Unknown Dead Cells binary slot field: {key}."


def container_vectors():
    """Envelope inputs: chunk maps that must round-trip, or the exact refusal."""
    header = struct.pack("<I", 3)
    data = zlib.compress(header + b"abc")
    wide = {1: bytes(range(256)) * 513, 2: b"opaque", 4: b"", 8: b"more", 128: b"future", 256: b"tail"}
    vectors = [(envelope(chunks), chunks) for chunks in (
        slot_chunks(), slot_chunks(opaque_game=True), slot_chunks(checkpoint=False),
        slot_chunks(active_scene=True), wide,
    )]
    return vectors + [
        (b"", "Expected a PC Dead Cells save (format 1)."),
        (slot()[:-1], "Dead Cells save checksum does not match."),
        (signed(0, data), "Unsupported Dead Cells save flags."),
        (signed(0x201, data), "Unsupported Dead Cells save flags."),
        (signed(1, data[:-1]), "Invalid Dead Cells compressed payload length."),
        (signed(1, data + data), "Invalid Dead Cells compressed payload length."),
        (signed(1, b"xyz"), "Invalid Dead Cells save compression."),
        (signed(1, zlib.compress(b"")), "Truncated Dead Cells chunk size."),
        (signed(1, zlib.compress(header)), "Truncated Dead Cells chunk."),
        (signed(1, zlib.compress(header + b"abcd")), "Unrecognized bytes follow the Dead Cells chunks."),
        (signed(1, zlib.compress(struct.pack("<I", 2**32 - 1))), "Truncated Dead Cells chunk."),
    ]


def slot_vectors():
    """(input chunks, ordered edits, outcome). An accepted outcome is (entries, edited chunks)."""
    progression = {
        "progression.rune.TeleportKey": False, "progression.rune.LadderKey": True,
        "progression.unlockedBossCells": 3, "progression.bossRuneActivated": 3,
        "progression.blueprint.0.unlocked": False, "progression.blueprint.0.investedCells": 24,
        "progression.deathMoney": 127, "progression.deathCells": 128,
    }
    # Removing TeleportKey, then adding LadderKey and three Boss Cells, rewrites
    # only the profile chunk. 128 widens to a five-byte integer.
    profile = dict(money=127, cells=128, unlocked=False, invested=24, boss=3,
                   permanent=("LadderKey", *BOSS_RUNES))
    checkpoint = {"checkpoint.money": 4321, "checkpoint.cells": 22, "checkpoint.life": 120, "checkpoint.maxLife": 200}
    entered = (120, 200, 4321, 22)
    four_tiers = ((0, 17), (1, 125), (2, 41), (3, 53))

    def edited(values, **changes):
        # Progression edits rewrite only the profile; both checkpoint copies keep the old one.
        return {**slot_chunks(**values), 1: slot_chunks(**{**values, **changes})[1]}

    opaque_game, no_checkpoint = dict(opaque_game=True), dict(checkpoint=False)
    forged, duplicate_tier = dict(forge=four_tiers), dict(forge=((1, 1), (1, 2), (3, 3)))
    return [
        (scalar_chunks(17), {"progression.deathCells": 300},
         ([["progression.deathCells", 300, ""]], scalar_chunks(300))),
        (inline_chunks(), {"progression.deathCells": 99999},
         ([["progression.deathCells", 99999, ""]], inline_chunks(99999))),
        # Zero padding after the root is accepted and kept; anything else is not.
        (scalar_field(b"\x01", _int(2) + bytes(8)), {"progression.deathCells": 3},
         ([["progression.deathCells", 3, ""]], scalar_field(b"\x01", _int(3) + bytes(8)))),
        (scalar_field(b"\x01", _int(2) + b"\x99"), {}, "Unrecognized bytes follow the HXS root."),
        (scalar_field(b"\x0b" * 97 + b"\x01", b"\x00"), {}, "HXS property nesting is too deep."),
        (scalar_field(b"\x09\x01", _int(200_001)), {}, "Invalid HXS collection length."),
        (scalar_field(b"\x10", bytes(3)), {}, "Truncated HXS field."),
        (scalar_field(b"\x06" + _string("Unknown"), _int(2)), {}, "Unknown HXS object class Unknown."),
        (scalar_field(b"\x07" + _string("Unknown"), _int(1)), {}, "Unknown HXS enum constructor Unknown[0]."),
        (scalar_field(b"\xff", _int(1)), {}, "Unsupported HXS property tag 255."),
        (slot_chunks(), {}, (slot_entries(), None)),
        # A checkpoint edit writes the active scene and the entered-run copy;
        # the opaque scene suffix stays after the active copy.
        (slot_chunks(active_scene=True), checkpoint,
         (slot_entries(checkpoint=entered), slot_chunks(active_scene=True, run=entered, scene=entered))),
        (slot_chunks(), checkpoint, (slot_entries(checkpoint=entered), slot_chunks(run=entered))),
        (slot_chunks(**opaque_game), progression,
         (slot_entries(**profile, checkpoint=()), edited(opaque_game, **profile))),
        (slot_chunks(**no_checkpoint), progression,
         (slot_entries(**profile, checkpoint=()), edited(no_checkpoint, **profile))),
        # Tier 0 is not a forge level. Untouched tiers keep their values.
        (slot_chunks(**forged), {**progression, "progression.forge.1": 333},
         (slot_entries(**profile, forge=((1, 333, "+"), (2, 41, "++"), (3, 53, "S"))),
          edited(forged, **profile, forge=((0, 17), (1, 333), (2, 41), (3, 53))))),
        # A duplicated tier is hidden; another tier remains editable.
        (slot_chunks(**duplicate_tier), {"progression.forge.3": 0},
         (slot_entries(forge=((3, 0, "S"),)), edited(duplicate_tier, forge=((1, 1), (1, 2), (3, 0))))),
        (slot_chunks(forge=((1, 1), (1, 2))), {"progression.forge.1": 4}, _unknown_slot("progression.forge.1")),
        (opaque_chunks(), {"progression.deathMoney": 54321, "progression.deathCells": 255},
         ([["progression.deathMoney", 54321, ""], ["progression.deathCells", 255, ""]], opaque_chunks(54321, 255))),
        # Distinct native strings may render identically. Only a true duplicate is ambiguous.
        (blueprint_chunks(False, "Caf\u00e9", "Cafe\u0301"), {},
         ([["progression.deathMoney", 50, ""], ["progression.blueprint.0.unlocked", True, "Caf\u00e9"],
           ["progression.blueprint.1.unlocked", True, "Cafe\u0301"]], None)),
        (blueprint_chunks(True), {"progression.blueprint.0.unlocked": False},
         ([["progression.deathMoney", 50, ""], ["progression.blueprint.0.unlocked", False, "SameID"]],
          blueprint_chunks(True, unlocked=False))),
        (blueprint_chunks(False), {}, ([["progression.deathMoney", 50, ""]], None)),
        (blueprint_chunks(False), {"progression.blueprint.0.unlocked": False},
         _unknown_slot("progression.blueprint.0.unlocked")),
        (slot_chunks(), {"checkpoint.life": 101}, "Current health cannot exceed maximum."),
        (slot_chunks(), {"progression.bossRuneActivated": 1}, "Active Boss Stem Cells cannot exceed absorbed."),
        (slot_chunks(), {"progression.deathMoney": True}, "deathMoney requires a integer."),
        (slot_chunks(), {"progression.rune.Unknown": True}, _unknown_slot("progression.rune.Unknown")),
        (slot_chunks(), {"progression.blueprint.0.unlocked": 0}, "unlocked requires a boolean."),
        (slot_chunks(), {"progression.deathCells": 100_000}, "deathCells must be between 0 and 99999."),
        (slot_chunks(forge=((1, 4),)), {"progression.forge.1": -1}, "forgeCells must be between 0 and 99999."),
        (slot_chunks(), {"checkpoint.life": 0}, "life must be between 1 and 99999999."),
        (slot_chunks(opaque_game=True), checkpoint, _unknown_slot("checkpoint.money")),
        (slot_chunks(forge=four_tiers), {"progression.forge.0": 1}, _unknown_slot("progression.forge.0")),
        (slot_chunks(), {"progression.blueprint.3.unlocked": True}, _unknown_slot("progression.blueprint.3.unlocked")),
        ({1: b"invalid"}, {}, "Truncated HXS field."),
        ({1: b"\x04HXS\x01"}, {}, "Truncated HXS field."),
    ]


# Spacing, number spelling, escapes and unknown values survive an edit byte-for-byte.
OPAQUE_SETTINGS = rb'{"unknown":[{},1.2300,-0.0,9007199254740993,"\u4e2d,:\""], "showModsUI" : false}'
# Owned settings fields: name, kind, minimum, maximum.
ASSIST = (
    ("enabled", "boolean", 0, 1), ("continueEnabled", "boolean", 0, 1), ("gameContinue", "integer", 0, 6),
    ("easyParry", "boolean", 0, 1), ("easyTrap", "boolean", 0, 1), ("revealMap", "boolean", 0, 1),
    ("trapDamage", "number", 0.2, 1), ("enemyHealth", "number", 0.2, 1), ("enemyDamage", "number", 0.2, 1),
    ("lockMimicSpawn", "boolean", 0, 1), ("modeAuto", "boolean", 0, 1), ("autoBreakDoors", "boolean", 0, 1),
    ("slowerMobs", "boolean", 0, 1),
)
SHOW_MODS = ("showModsUI", "boolean", 0, 1)
PRESET = (
    ("numMaxPotions", "integer", 0, 20), ("cursedChestNumCurse", "integer", 0, 99),
    ("numBossCells", "integer", 0, 5), ("startingMoney", "integer", 0, 9999999),
    ("mutationLimit", "integer", 0, 20),
    *((name, "boolean", 0, 1) for name in (
        "colorless", "legendary", "unlimitedAmmo", "legendariesDisabled", "forgeUndergroundDisabled",
        "perkDisabled", "chargedObjectDisabled", "freeObjectDisabled", "affixesDisabled", "authorizeDoublons",
        "unlockFountain", "oldShopCategories", "curseHitOnePercent", "hasInfection", "randomSkin",
        "randomSkinEveryLevel", "randomHead", "randomHeadEveryLevel",
    )),
    ("fixedSeed", "integer", -1, 2147483647),
)


def _lowest(fields):
    return {name: False if kind == "boolean" else minimum for name, kind, minimum, _ in fields}


def option_entries(document):
    """Saved assist fields, then current assist fields, then options, in schema order."""
    rows = []
    for domain, key in (("assist", "savedAssistMode"), ("assistCurrent", "assistMode")):
        rows += [[f"{domain}.{name}", [key, name], kind, document[key][name]]
                 for name, kind, _, _ in ASSIST if name in document.get(key, {})]
    name, kind, _, _ = SHOW_MODS
    return rows + ([[f"options.{name}", [name], kind, document[name]]] if name in document else [])


def preset_entries(document):
    return [[f"custom.{name}", [name], kind, document[name]] for name, kind, _, _ in PRESET if name in document]


def _set(document, path, value):
    copy = json.loads(json.dumps(document))
    parent = copy
    for key in path[:-1]:
        parent = parent[key]
    parent[path[-1]] = value
    return copy


def _options(document, exact=None):
    return option_entries(document), document, exact


def _preset(document, exact=None):
    return preset_entries(document), document, exact


def settings_vectors():
    """(file name, bytes, ordered edits, outcome). An accepted outcome is (entries, document, exact bytes)."""
    assist = _lowest(ASSIST)
    options = {"assistMode": assist, "savedAssistMode": dict(reversed(list(assist.items()))),
               "showModsUI": False, "startingMoney": 123}
    preset = {"showModsUI": True, **_lowest(PRESET)}
    option_data, preset_data = json.dumps(options).encode(), json.dumps(preset).encode()
    opaque = OPAQUE_SETTINGS
    split = b'{"savedAssistMode":{"revealMap":false,"enemyHealth":1},"assistMode":{"revealMap":true},"extra":["dc",2]}'
    split_after = {"savedAssistMode": {"revealMap": True, "enemyHealth": 0.25},
                   "assistMode": {"revealMap": False}, "extra": ["dc", 2]}
    unowned = b'{"unlimitedAmmo":false,"startingMoney":5,"unknown":{"future":[1,true]}}'
    unowned_after = {"unlimitedAmmo": True, "startingMoney": 4321, "unknown": {"future": [1, True]}}
    vectors = [
        (OPTIONS, option_data, {}, _options(options)),
        (CUSTOM, preset_data, {}, _preset(preset)),
        (OPTIONS, opaque, {"options.showModsUI": True},
         _options(json.loads(opaque.replace(b"false", b"true")), opaque.replace(b"false", b"true"))),
        (OPTIONS, option_data, {"assist.revealMap": True, "assistCurrent.enemyHealth": 0.75},
         _options(_set(_set(options, ("savedAssistMode", "revealMap"), True),
                       ("assistMode", "enemyHealth"), 0.75))),
        # Saved and current assist modes are separate fields with separate paths.
        (OPTIONS, split, {"assist.revealMap": True, "assist.enemyHealth": 0.25, "assistCurrent.revealMap": False},
         _options(split_after)),
        (CUSTOM, unowned, {"custom.unlimitedAmmo": True, "custom.startingMoney": 4321}, _preset(unowned_after)),
        (OPTIONS, option_data, {"assist.gameContinue": 1.0}, "gameContinue requires a integer."),
        (OPTIONS, option_data, {"assist.enemyHealth": False}, "enemyHealth requires a number."),
        (OPTIONS, option_data, {"assist.enemyHealth": 0.19}, "enemyHealth must be between 0.2 and 1."),
        (OPTIONS, option_data, {"assist.gameContinue": 7}, "gameContinue must be between 0 and 6."),
        (CUSTOM, preset_data, {"custom.fixedSeed": 2**31}, "fixedSeed must be between -1 and 2147483647."),
        (CUSTOM, preset_data, {"custom.fixedSeed": True}, "fixedSeed requires a integer."),
        (CUSTOM, preset_data, {"custom.randomHead": 1}, "randomHead requires a boolean."),
        (CUSTOM, preset_data, {"options.showModsUI": False}, "Unknown Dead Cells settings field: options.showModsUI."),
        (CUSTOM, unowned, {"custom.unlimitedAmmo": 1}, "unlimitedAmmo requires a boolean."),
        (CUSTOM, unowned, {"custom.startingMoney": True}, "startingMoney requires a integer."),
        (CUSTOM, unowned, {"custom.startingMoney": -1}, "startingMoney must be between 0 and 9999999."),
        (CUSTOM, unowned, {"custom.unknown": 1}, "Unknown Dead Cells settings field: custom.unknown."),
        # Fields of the wrong JSON type are not owned, so nothing is editable.
        *((OPTIONS, raw, {}, "No recognized fields in this Dead Cells settings document.") for raw in (
            b'{"assistMode": null, "enabled": true}', b'{"savedAssistMode":{"enabled":1},"showModsUI":0}',
            b'{"savedAssistMode":{"revealMap":1}}',
        )),
        *((OPTIONS, duplicate, {}, "Dead Cells settings contain duplicate fields.") for duplicate in (
            b'{"showModsUI":true,"extra": [{"a":1,"\\u0061":2}]}', b'{"showModsUI":false,"showModsUI":true}',
        )),
        (OPTIONS, b'[]', {}, "Dead Cells settings must contain an object."),
        *((OPTIONS, malformed, {}, "Invalid Dead Cells settings JSON.") for malformed in (
            b'{', b'{"showModsUI":true,}', b'{"showModsUI":true,"other": [1, ]}', b'{"showModsUI":true,"x":01}',
        )),
        *((OPTIONS, malformed, {}, "Dead Cells settings contain a non-finite number.") for malformed in (
            b'{"showModsUI":true,"x":1e999}', b'{"showModsUI":true,"x":NaN}', b'{"showModsUI":true,"x":-Infinity}',
        )),
    ]
    # Every owned field accepts its upper bound at its own path.
    for domain, key, fields in (("assist", "savedAssistMode", ASSIST), ("assistCurrent", "assistMode", ASSIST),
                                ("options", None, (SHOW_MODS,))):
        for name, kind, _, maximum in fields:
            value = True if kind == "boolean" else maximum
            path = (key, name) if key else (name,)
            vectors.append((OPTIONS, option_data, {f"{domain}.{name}": value}, _options(_set(options, path, value))))
    for name, kind, _, maximum in PRESET:
        value = True if kind == "boolean" else maximum
        vectors.append((CUSTOM, preset_data, {f"custom.{name}": value}, _preset(_set(preset, (name,), value))))
    return vectors


def replay(codec, layouts, fields):
    """Run the prebuilt probe on these inputs and check its answers without any other oracle."""
    containers, slots, settings = container_vectors(), slot_vectors(), settings_vectors()
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-vectors-") as temporary:
        directory = Path(temporary)
        for i, (raw, _) in enumerate(containers):
            (directory / f"in-{i}").write_bytes(raw)
        for i, (chunks, _, _) in enumerate(slots):
            (directory / f"slot-{i}").write_bytes(envelope(chunks))
        (directory / "edits").write_text(json.dumps([list(edits.items()) for _, edits, _ in slots]))
        for i, (_, raw, _, _) in enumerate(settings):
            (directory / f"settings-{i}").write_bytes(raw)
        (directory / "changes").write_text(json.dumps([[name == OPTIONS, list(edits.items())]
                                                       for name, _, edits, _ in settings]))
        reply = subprocess.run([codec, directory, str(len(containers)), layouts, fields], cwd=directory,
                               capture_output=True, check=True, timeout=60)
        observed, reports, documents = json.loads(reply.stdout)

        assert len(observed) == len(containers), observed
        for i, (raw, outcome) in enumerate(containers):
            if isinstance(outcome, str):
                assert observed[i] == outcome, (i, observed[i], outcome)
                assert not (directory / f"out-{i}").exists(), i
                continue
            assert observed[i] == "ok", (i, observed[i])
            check_slot((directory / f"out-{i}").read_bytes(), raw, {**outcome, 1: outcome[1] + b"\0\xde\xad"})

        assert len(reports) == len(slots), reports
        for i, (chunks, _, outcome) in enumerate(slots):
            output = directory / f"edited-{i}"
            if isinstance(outcome, str):
                assert reports[i] == {"error": outcome}, (i, reports[i], outcome)
                assert not output.exists(), i
                continue
            entries, expected = outcome
            assert reports[i] == {"entries": entries}, (i, reports[i], entries)
            if expected is None:
                assert output.read_bytes() == envelope(chunks), i
            else:
                check_slot(output.read_bytes(), envelope(chunks), expected)

        assert len(documents) == len(settings), documents
        for i, (_, _, _, outcome) in enumerate(settings):
            output = directory / f"result-{i}"
            if isinstance(outcome, str):
                assert documents[i] == {"error": outcome}, (i, documents[i], outcome)
                assert not output.exists(), i
                continue
            entries, document, exact = outcome
            assert documents[i] == {"entries": entries}, (i, documents[i], entries)
            assert json.loads(output.read_bytes()) == document, i
            if exact is not None:
                assert output.read_bytes() == exact, i
    return len(containers), len(slots), len(settings)


if __name__ == "__main__":
    import sys

    counts = replay(*sys.argv[1:4])
    print("Dead Cells independent codec vectors: %d container, %d HXS slot and %d settings answers" % counts)
