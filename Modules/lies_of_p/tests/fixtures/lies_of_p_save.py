"""Independent synthetic GVAS tag writer for the Lies of P Save contract.

No player save or product encoder is read. Physical rotation identifiers and
tag shapes match the publicly scoped observed native-format evidence.
"""
from pathlib import Path
import struct


def i32(value):
    return struct.pack("<i", value)


def fstr(value):
    raw = value.encode("utf-8") + b"\0"
    return i32(len(raw)) + raw


def tag(name, kind, data=b"", *, detail=None, flag=None):
    out = fstr(name) + fstr(kind) + i32(len(data)) + i32(0)
    if kind == "StructProperty":
        out += fstr(detail) + bytes(16)
    elif kind in {"ArrayProperty", "EnumProperty", "ByteProperty"}:
        out += fstr(detail)
    elif kind == "BoolProperty":
        assert flag in (True, False) and data == b""
        out += bytes([int(flag)])
    return out + b"\0" + data


def record(*fields):
    return b"".join(fields) + fstr("None")


def struct_tag(name, kind, *fields):
    return tag(name, "StructProperty", record(*fields), detail=kind)


def records(name, kind, rows):
    inner = tag(name, "StructProperty", b"".join(rows), detail=kind)
    return tag(name, "ArrayProperty", i32(len(rows)) + inner, detail="StructProperty")


def item(code, uid, complex_uid, count, weapon=False, *, secondary="None", handle=0, blade=0, omit=(), append=None):
    fields = {
        "UniqueId": tag("UniqueId", "Int64Property", struct.pack("<q", uid)),
        "UniqueId_ComplexUnit": tag("UniqueId_ComplexUnit", "Int64Property", struct.pack("<q", complex_uid)),
        "FirstCodeName": tag("FirstCodeName", "NameProperty", fstr(code)),
        "SecondCodeName": tag("SecondCodeName", "NameProperty", fstr(secondary)),
        "bIsWeapon": tag("bIsWeapon", "BoolProperty", flag=weapon),
        "Count": tag("Count", "IntProperty", i32(count)),
        "ReinforceLevel": tag("ReinforceLevel", "IntProperty", i32(handle)),
        "SecondReinforceLevel": tag("SecondReinforceLevel", "IntProperty", i32(blade)),
        "UnrelatedFloat": tag("UnrelatedFloat", "FloatProperty", struct.pack("<I", 0x80000000)),
        "UnrelatedNaN": tag("UnrelatedNaN", "FloatProperty", struct.pack("<I", 0x7FC33221)),
        "OpaqueItemArray": tag("OpaqueItemArray", "ArrayProperty", i32(5) + b"\x01\x02\x80\xfe\xff", detail="ByteProperty"),
    }
    return record(*(v for k, v in fields.items() if k not in omit), *(
        tag(k, "IntProperty", i32(v)) for k, v in (append or {}).items()))


def character(account="10001", slot=1, copy=1, count=12, *, version=16_974_080, investments=None,
              level=10, cost=720, humanity=None, humanity_level=None, class_code="Base", blade=2,
              handle=0, default_items=False, missing_id=False, sentinel_id=None, first_code="Consume_Throw_Gear"):
    investments = investments or {}
    stats = [
        record(tag("StatType", "EnumProperty", fstr("ELFirstStat::E_" + name), detail="ELFirstStat"),
               tag("StatData", "IntProperty", i32(investments.get(name, 0))))
        for name in ("VITALITY", "VIGOR", "TENACITY", "CAPACITY", "MOTIVITY", "TECHNIQUE", "ADVANCE")
    ]
    # Deliberate identical native IDs and code names: occurrence matters.
    items = [
        item(first_code, -1 if sentinel_id == "unique" else 0, -1 if sentinel_id == "complex" else 0, count,
             omit=("Count", "bIsWeapon") + (("UniqueId",) if missing_id else ()) if default_items else (),
             append={"Count": count} if default_items and count != 1 else None),
        item("Consume_Throw_Gear", 0, 0, 5),
        item("WP_PC_HND_DragonGlaive", 3, 91, 1, True, secondary="WP_PC_BLD_DragonGlaive", handle=handle, blade=blade,
             omit=("ReinforceLevel", "SecondReinforceLevel") if default_items else (),
             append={"SecondReinforceLevel": blade} if default_items and blade != 0 else None),
        item("Consume_Monard_Lamp", 4, 92, 1),
        item("FixtureUnknownStack", 6, 94, 4),
        item("None", 5, 93, 3),  # FName sentinel must not authorize a count edit
    ]
    humanities = []
    if humanity is not None:
        humanities.append(tag("AcquisitionHumanity", "IntProperty", i32(humanity)))
    if humanity_level is not None:
        humanities.append(tag("HumanityLevel", "IntProperty", i32(humanity_level)))
    body = record(
        struct_tag("CharacterSaveData", "LCharacterSaveData",
                   tag("CharacterName", "StrProperty", fstr(f"SaveData-{slot}")),
                   tag("DefaultStatCodeName", "NameProperty", fstr(class_code)),
                   tag("PlayerLevel", "IntProperty", i32(level)),
                   tag("NextLevelUpRequireSoul", "IntProperty", i32(cost)),
                   records("FirstStatSimpleList", "LFirstStatSimpleData", stats),
                   struct_tag("CharacterItem", "LCharacterItemSaveData",
                              records("PlayerItems", "LItemSaveData", items),
                              tag("OpaqueSibling", "StrProperty", fstr("unchanged"))),
                   *humanities),
        tag("UnknownRoot", "StructProperty", b"\0\x12\xff\x00", detail="UnknownAlreadySized"),
        tag("SlotName", "StrProperty", fstr(f"FixtureRoot/{account}/SaveData-{slot}_Character_{copy}")),
        tag("Savedata_Version", "UInt32Property", struct.pack("<I", version)),
    )
    header = b"GVAS" + i32(2) + i32(0x20A) + struct.pack("<HHHI", 4, 27, 2, 0)
    return header + fstr("Fixture") + i32(3) + i32(0) + fstr("/Script/ProjectP.LCharacterSaveGame") + body + i32(0)


def prepare(base: Path):
    home = base / "home"
    saves = home / "saves" / "10001"
    saves.mkdir(parents=True)
    original = character()
    candidate = character(count=21)
    members = {
        "SaveData-1_Character_1.sav": original,
        "SaveData-1_Character_2.sav": character(copy=2, count=8),
        "Account_1.sav": b"synthetic account one, not an editable character",
        "Account_2.sav": b"synthetic account two, not an editable character",
        "OptionSlot.sav": b"synthetic options, not an editable character",
        "SaveData-2_Character_1.sav": character(slot=1, copy=1),  # wrong embedded identity
        "SaveData-3_Character_1.sav": character(slot=3, version=16_974_081),  # future version
        "SaveData-4_Character_1.sav": character(slot=4)[:-18],  # truncated tag/trailer
        "SaveData-6_Character_1.sav": character(slot=6, account="10002"),
        "SaveData-7_Character_1.sav": character(slot=7, copy=2),
        "SaveData-8_Character_1.sav": character(slot=8).replace(
            fstr("ELFirstStat::E_CAPACITY"), fstr("ELFirstStat::E_VITALITY")),
    }
    for name, data in members.items():
        (saves / name).write_bytes(data)
    # Sparse oversized source is observed as an issue, not decoded or backed
    # up in the test's ordinary transaction. The harness removes only this
    # synthetic negative after testing inventory/explicit-open refusal.
    with (saves / "SaveData-5_Character_1.sav").open("wb") as large:
        large.write(b"GVAS")
        large.truncate(64 * 1024 * 1024 + 1)
    (base / "original.sav").write_bytes(original)
    (base / "candidate.sav").write_bytes(candidate)
    (base / "minimum.sav").write_bytes(character(count=1))
    (base / "raised.sav").write_bytes(character(count=2))
    (base / "progression.sav").write_bytes(character(investments={"VITALITY": 3, "CAPACITY": 2},
        level=15, cost=902, humanity=243, humanity_level=3, blade=4))
    (base / "bad-progression.sav").write_bytes(character(cost=721))
    (base / "bad-class.sav").write_bytes(character(class_code="FutureClass"))
    (base / "bad-weapon.sav").write_bytes(character(handle=1))
    (base / "catalog-entry.sav").write_bytes(character(first_code="Overselling_Klaus1"))
    (base / "catalog-alias.sav").write_bytes(character(first_code="Overselling_\u212Alaus1"))
    (base / "default-values.sav").write_bytes(character(count=1, blade=0, default_items=True))
    (base / "default-values-candidate.sav").write_bytes(character(count=2, blade=3, default_items=True))
    (base / "default-missing-id.sav").write_bytes(character(count=1, blade=0, default_items=True, missing_id=True))
    (base / "default-sentinel-unique.sav").write_bytes(character(count=1, blade=0, default_items=True, sentinel_id="unique"))
    (base / "default-sentinel-complex.sav").write_bytes(character(count=1, blade=0, default_items=True, sentinel_id="complex"))
    return saves, members
