"""Independent expected bytes and provider rows for a prebuilt Hades Save probe."""

import json
from pathlib import Path
import struct
import sys
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hades_save import Entries, RawNumber, build_save, check_edited_save, container, root_state, roots, sized

NAMES = ["Profile1.sav", "Profile1_Temp.sav", "Profile23_Temp.sav", "Profile1.v.sav", "Profile1.v2.sav", "Profile4__.sav",
         "Profile1.sjson", "Profile1.ctrls", "Profile1_.sav", "Profile2.old.bak.sav", "Profile６.sav", "activeProfile"]
CREATED = "2026-12-13T03:45:12Z"
MARKER_NAMES = [b"Profile23", b"Profile007", b"Profile", b"Profile2.v", b"Xprofile1", b"Profile\x00", b"Profile" + b"4" * 58]
MARKERS = [b"SGB1" + sized(value) + b"trailer" for value in MARKER_NAMES]
MARKERS += [b"", b"SGB1\x09\0\0\0Profile", b"bad!", None]
SLOTS = ["23", "007", None, None, None, None, None, None, None, None, None]
SAVE_PATH = Path("home/Library/Application Support/Supergiant Games/Hades")
BACKUP_FILES = {
    "Profile1.sav": b"native-current-profile",
    "Profile1_Temp.sav": b"native-current-temp",
    "Profile1.v.sav": b"native-current-validation",
    "Profile1.sjson": b"native-profile-settings",
    "Profile1.ctrls": b"native-controller-settings",
    "activeProfile": b"SGB1" + sized(b"Profile1"),
}
UNOWNED_FILES = {"Hades.log": b"unowned-native-log"}

PHYSICAL = Entries([
    ("duplicate", 1), ("duplicate", 2), (True, b"\xff\x00"), (1, "numeric"),
    (1.0, "alias"), (Entries([("opaque", b"\xfe")]), RawNumber("010000000000f07f")),
    ("negative zero", RawNumber("0000000000000080")), ("array", [1, None, 2]),
], array=1)
EXTRA_ROOTS = (b"\x81\x00", False, None)
APPENDED = b"\xff\x81\x00"
PHYSICAL_SAVE = build_save(state=PHYSICAL, extra=EXTRA_ROOTS)


def lz4_length(extra):
    return b"\xff" * (extra // 255) + bytes([extra % 255])


def cases():
    deep = None
    for _ in range(250):
        deep = Entries([("deeper", deep)])
    ordinary = root_state()
    long = {**ordinary, "Another": "a" * 5000}
    expanded = roots(long)
    prefix, repeat, tail = expanded[:-4999], 4994, b"aaaaa"
    # One legal overlapping match at offset 1, followed by the final five literals.
    compressed = (b"\xff" + lz4_length(len(prefix) - 15) + prefix + b"\x01\0"
                  + lz4_length(repeat - 19) + b"\x50" + tail)
    assert prefix + b"a" * repeat + tail == expanded
    empty = roots({})
    # A full destination buffer may not be accepted as a shorter document.
    oversized = b"\x1fa\x01\x00" + lz4_length(0x8f4000 - 1 - 4 - 15 - 5) + b"\x50aaaaa"
    raw = build_save()
    return [
        (raw, roots(ordinary, APPENDED)),
        (container(expanded, compressed=compressed), roots(long, APPENDED)),
        (container(empty), roots({}, APPENDED)),
        (PHYSICAL_SAVE, roots(PHYSICAL, *EXTRA_ROOTS, APPENDED)),
        (container(roots(deep)), roots(deep, APPENDED)),
        (container(roots({"tooDeep": deep})), "invalidFormat"),
        (container(roots(Entries([(None, 1)]))), "invalidFormat"),
        (container(roots(Entries([(RawNumber("010000000000f07f"), 1)]))), "invalidFormat"),
        (container(b"\x01T" + struct.pack("<Ii", 0, -1)), "invalidFormat"),
        (container(b"\x01T" + struct.pack("<Ii", 0xffffffff, 0)), "invalidFormat"),
        (container(empty + b"-"), "invalidFormat"),
        (container(empty, version=17), "unsupportedVersion"),
        (container(empty, compressed=b"\x00\x00\x00"), "invalidFormat"),
        (container(empty, compressed=oversized), "invalidFormat"),
        (container(empty, location=b"x" * 16384), "invalidFormat"),
        (container(b"\x01N"), "invalidFormat"),
        (container(b"\x00"), "invalidFormat"),
        (container(b"\x01-"), "invalidFormat"),
        (b"", "invalidFormat"),
        (b"SGB1", "invalidFormat"),
        (raw[:-1], "checksumMismatch"),
        (raw + b"\0", "checksumMismatch"),
    ]


def snapshot(slot, region=None):
    if slot is None:
        return {"defaultName": None, "nameDetails": []}

    def label(save, escapes, heat, place):
        title, details = (f"{escapes} · {place}", [escapes, place, heat, save]) if place else (save, [save])
        return {"name": f"2026-12-13 03:45 · {title}", "details": details}

    en_region, zh_region = region or (None, None)
    en = label(f"Save Slot {slot}", "Escapes Attempted: 2", "Heat 3", en_region)
    zh = label(f"存档 {slot}", "逃脱行动次数：2", "热度 3", zh_region)
    return {"defaultName": en["name"], "nameDetails": en["details"],
            "localizedPresentation": {"zh-CN": zh, "en": en}}


def provider_cases():
    """Files, the validation marker's time after the main save, and the expected backup name."""
    for marker, slot in zip(MARKERS, SLOTS, strict=True):
        yield {} if marker is None else {"activeProfile": marker}, 0, snapshot(slot)

    def save(location, *rooms, **fields):
        # Names read the header only, so this compressed block need not decode.
        return container(b"", location=location, rooms=rooms, compressed=b"opaque", **fields)

    def case(main, region=None, temp=None, delta=-1):
        files = {"activeProfile": b"SGB1" + sized(b"Profile1"), "Profile1.v.sav": b""}
        files.update({name: data for name, data in (("Profile1.sav", main), ("Profile1_Temp.sav", temp)) if data is not None})
        return files, delta, snapshot("1", region)

    house, asphodel = ("House of Hades", "冥王圣殿"), ("Asphodel", "水仙花平原")
    home = save(b"Location_Home", "DeathArea", "")
    run = save(b"Location_Asphodel", "A_PostBoss01", "B_Intro")
    yield case(home, house)
    yield case(home, asphodel, temp=run, delta=1)
    # The copy of a finished run stays on disk, but the game no longer resumes it.
    yield case(home, house, temp=run, delta=0)
    # Without a known location, both rooms have to lie in one region.
    yield case(save(b"", "C_Combat01", "C_PreBoss01"), ("Elysium", "至福乐土"))
    yield case(save(b"", "RoomPreRun", ""), house)
    yield case(save(b"Location_Unknown", "RoomPreRun", "RoomOpening"))
    yield case(save(b"", "D_Hub", "D_Boss01"))
    yield case(save(b"", "", ""))
    # A save that cannot be read keeps the slot; an unreadable checkpoint never borrows the main save.
    yield case(save(b"Location_Home", "DeathArea", "", version=17))
    yield case(home[:4] + bytes([home[4] ^ 1]) + home[5:])
    yield case(home[:40])
    # Larger than any Hades save, although its header and checksum are sound.
    yield case(container(b"", location=b"Location_Home", rooms=("DeathArea", ""), compressed=bytes(0x300000)))
    yield case(None)
    yield case(home, temp=run[:-1], delta=1)


def seed_backup(root, manifest):
    metadata = json.loads(manifest.read_bytes())
    assert metadata["protocolVersion"] == 10
    spec = metadata["saveManagement"]
    assert spec.get("provider") is None
    assert spec["restorePolicy"] == "hotPreferred" and spec["stagedRestore"]
    saves = root / SAVE_PATH
    saves.mkdir(parents=True)
    for name, raw in (BACKUP_FILES | UNOWNED_FILES).items():
        (saves / name).write_bytes(raw)


def check_backup(root, output):
    assert set(output["members"]) == set(BACKUP_FILES), output
    original, = output["initial"]
    assert original["id"] == output["original"]["id"] and original["valid"]
    assert original["hot"] is False and output["live"]["hot"] is True
    restored = output["restore"]
    assert restored["restored"] is True and restored["hot"] is True and output["pending"] is None
    previous = output["previous"]
    assert previous["id"] == restored["previousSnapshotId"] not in (original["id"], output["live"]["id"])
    assert previous["valid"]

    def files(directory):
        return {path.name: path.read_bytes() for path in directory.iterdir()}

    changed = {name: b"changed:" + name.encode() if name != "activeProfile" else raw
               for name, raw in BACKUP_FILES.items()}
    assert files(root / SAVE_PATH) == BACKUP_FILES | UNOWNED_FILES
    assert files(Path(original["path"]) / "files/main") == BACKUP_FILES
    assert files(Path(previous["path"]) / "files/main") == changed


def check_provider(root, output):
    expected_editor = [
        {"rootId": "main", "relativePath": path, "profile": profile, "variant": suffix}
        for path, profile, suffix in [
            ("Profile1.sav", "Profile1", ""), ("Profile1_Temp.sav", "Profile1", "_Temp"), ("Profile23_Temp.sav", "Profile23", "_Temp"),
            ("Profile1.v2.sav", "Profile1", ".v2"), ("Profile4__.sav", "Profile4", "__"),
        ]
    ]
    assert output["markers"] == [
        {"editor": expected_editor, "members": NAMES, "snapshot": expected} for _, _, expected in provider_cases()
    ], output
    check_backup(root, output["backup"])
    print(f"Hades independent Save provider: {len(output['markers'])} backup names and verified hot backup/restore")


def check_codec(root, statuses):
    runs_offset = struct.calcsize("<IQ") + len(sized(b"RoomPreRun\xff"))
    header_end = len(container(b"", compressed=b"")) - 4
    documents = cases()
    for index, ((original, expected), status) in enumerate(zip(documents, statuses, strict=True)):
        path = root / "documents" / f"{index:02}"
        assert path.read_bytes() == original
        header, edited = path.with_suffix(".header"), path.with_suffix(".edited")
        if isinstance(expected, str):
            assert status == f"save_editor_invalid hades.saveEditor.error.{expected}", (index, status)
            assert not header.exists() and not edited.exists(), index
            continue
        assert status == "ok", (index, status)
        body = bytearray(original[8:])
        struct.pack_into("<I", body, runs_offset, 3)
        assert header.read_bytes() == b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body, index
        check_edited_save(edited, expected, header=body[:header_end - 8])
    print(f"Hades independent Save codec: {len(documents)} documents")


if __name__ == "__main__":
    mode, root = sys.argv[1], Path(sys.argv[2])
    output = json.loads((root / "results.json").read_bytes())
    if mode == "provider":
        check_provider(root, output)
    elif mode == "codec":
        check_codec(root, output)
    else:
        raise ValueError(mode)
