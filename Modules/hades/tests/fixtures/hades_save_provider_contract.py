"""Independent expected bytes and provider rows for a prebuilt Hades Save probe."""

import json
from pathlib import Path
import struct
import sys
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hades_save import Entries, RawNumber, build_save, check_edited_save, container, root_state, roots, sized

NAMES = ["Profile1.sav", "Profile23_Temp.sav", "Profile1.v.sav", "Profile1.v2.sav", "Profile4__.sav",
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


def snapshot(slot):
    if slot is None:
        return {"defaultName": None, "nameDetails": []}
    zh, en = f"存档 {slot}", f"Save Slot {slot}"
    return {"defaultName": f"2026-12-13 03:45 · {en}", "nameDetails": [en],
            "localizedPresentation": {
                "zh-CN": {"name": f"2026-12-13 03:45 · {zh}", "details": [zh]},
                "en": {"name": f"2026-12-13 03:45 · {en}", "details": [en]},
            }}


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
            ("Profile1.sav", "Profile1", ""), ("Profile23_Temp.sav", "Profile23", "_Temp"),
            ("Profile1.v2.sav", "Profile1", ".v2"), ("Profile4__.sav", "Profile4", "__"),
        ]
    ]
    assert output["markers"] == [
        {"editor": expected_editor, "members": NAMES, "snapshot": snapshot(slot)} for slot in SLOTS
    ], output
    check_backup(root, output["backup"])
    print(f"Hades independent Save provider: {len(SLOTS)} markers and verified hot backup/restore")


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
