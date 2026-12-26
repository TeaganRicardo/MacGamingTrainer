"""Independent mixed Hades II Save transaction through a prebuilt Swift Host."""

from hades2_test_resources import localization_files
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hades2_raw_corpus import header, original


def text(data):
    return b"S" + struct.pack("<i", len(data)) + data


def table(*entries):
    return b"T" + struct.pack("<ii", 0, len(entries)) + b"".join(text(key) + value for key, value in entries)


def payload(seconds, added=False):
    game = table((b"GameplayTime", b"N" + struct.pack("<d", seconds)),
                 (b"TotalTime", b"N" + struct.pack("<d", 91.0)),
                 (b"Opaque", text(b"\xff\0")))
    current_run = table((b"Unrelated", text(b"\xfdkeep")), (b"Sentinel", text(b"edited" if added else b"managed")))
    batch = table((b"First", text(b"leaf-final" if added else b"leaf-first")),
                  (b"Keep", text(b"preserved")), (b"Other", text(b"other-final" if added else b"other-first")),
                  (b"Repeated", text(b"duplicate-a")), (b"Repeated", text(b"duplicate-b")))
    entries = [(b"GameState", game), (b"CurrentRun", current_run), (b"Future", text(b"\xfe")), (b"Batch", batch)]
    if added:
        entries.append((b"Added", b"-"))  # Present nil, not deletion.
    return b"\x03" + table(*entries) + bytes.fromhex("4e0000000000000080") + bytes.fromhex("4e121234560000f87f")


def source():
    lua = payload(7.25)
    # Encode a single LZ4 literal run, not with either Save implementation.
    runs, remainder = divmod(len(lua) - 15, 255)
    block = b"\xf0" + bytes([255]) * runs + bytes([remainder]) + lua
    body = header(17) + struct.pack("<I", len(block)) + block
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


def check_installed(encoded):
    fixed = header(18)
    assert encoded[:8] == b"SGB1" + struct.pack("<I", zlib.adler32(encoded[8:]))
    assert encoded[8:8 + len(fixed)] == fixed, "format change modified unrelated header bytes"
    block = encoded[12 + len(fixed):]
    assert struct.unpack_from("<I", encoded, 8 + len(fixed))[0] == len(block)
    decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
                       ctypes.c_void_p, ctypes.c_int]
    decode.restype = ctypes.c_size_t
    buffer = ctypes.create_string_buffer(1024)
    size = decode(buffer, len(buffer), block, len(block), None, 0x101)  # COMPRESSION_LZ4_RAW
    assert buffer.raw[:size] == payload(1.25, added=True), "edited value, membership or opaque Lua bytes differ"


def prepare(root, manifest_path):
    shutil.copyfile(manifest_path, root / "module.json")
    for table in localization_files(manifest_path.parent):
        shutil.copyfile(table, root / table.name)
    target = json.loads(manifest_path.read_bytes())["targetApplication"]
    name = target["processName"]
    installed = root / "Library/Application Support/Steam/steamapps/common" / name / (name + ".app")
    # The shared test-only worker probes these inert bundle labels; there is no executable code.
    for app, label in ((installed, "Ashes"), (root / "Running.app", "Running copy")):
        executable = app / "Contents/MacOS" / name
        executable.parent.mkdir(parents=True)
        executable.touch()
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": name, "CFBundleIdentifier": target["bundleIdentifier"],
        }))
        loc = app / "Contents/Resources/Content/Game/Text/en/HelpText.sjson"
        loc.parent.mkdir(parents=True)
        loc.write_text(f'{{ Id = "MetaCurrency" DisplayName = "{label}" }}')
    (root / "newer.sav").write_bytes(original(18))
    (root / "saves").mkdir()
    siblings = {"Profile2.sav": original(18), "Profile16.v.sav": b"retained marker",
                "Profile16_Temp.sav": original(17), "activeProfile": b"SGB1\x09\0\0\0Profile16"}
    for name, data in {**siblings, "Profile16.sav": source()}.items():
        (root / "saves" / name).write_bytes(data)
    return siblings


def replay(host, worker, manifest):
    with tempfile.TemporaryDirectory(prefix="mgt-h2-save-transaction-") as directory:
        root = Path(directory).resolve()
        siblings = prepare(root, manifest)
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root))
        subprocess.run([host, worker, root / "module.json", "--transaction"], cwd=root, env=env, check=True)
        receipts = json.loads((root / "answers.json").read_bytes())
        answers = {name: row["result"] if row["ok"] else row["error"] for name, row in receipts.items()}
        workspace = answers["open"]
        review = answers["review"]
        generation = workspace["baselineGeneration"]
        assert review["baselineGeneration"] == generation
        assert (review["actionCount"], review["effectCount"], review["physicalChangeCount"]) == (4, 1, 5)
        assert answers["main-undo"]["actionCount"] == 3 and answers["unwound"] == answers["prefill"]
        assert answers["main-revise"] == answers["main-redo"] == review
        for key in ("overlap", "duplicate", "rekey", "collision"):
            assert answers[key]["code"] == "invalid_request"
        batch, = [row for row in review["actions"] if row["entryId"] == 'save-container:["main"]:2']
        assert batch["typedAfter"] == answers["proposed-root"]["typedValue"] == answers["installed-root"]["typedValue"]
        membership, = [row for row in review["actions"] if row["entryId"] == 'advanced:["Added"]:new']
        assert membership["beforePresent"] is False and membership["afterPresent"] is True
        assert membership["typedAfter"] == {"luaType": "nil", "value": None}
        assert answers["after-stage"]["value"] == 7.25
        assert answers["after-stage"]["typedValue"] == {"luaType": "number", "value": 1.25}
        assert review == answers["retained"] and answers["after-stage"] == answers["after-rollback"]
        assert answers["interrupted"]["code"] == "restore_failed"
        assert answers["stale"]["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
        assert (root / "before-apply.sav").read_bytes() == (root / "rolled-back.sav").read_bytes() == source()
        applied = answers["retry"]
        assert applied["hot"] and applied["verified"] and not applied["runtimeReloaded"] and applied["changeCount"] == 4
        assert applied["baselineGeneration"] != generation and applied["relativePath"] == "Profile16.sav"
        assert applied["continuousDraftEntryIds"] == ["playerStat:TotalTime", 'advanced:["Batch","Keep"]:1']
        assert answers["clean"]["count"] == 0 and answers["reopened"]["typedValue"] == {"luaType": "number", "value": 1.25}
        files = {path.name: path.read_bytes() for path in (root / "saves").iterdir()}
        candidate = files.pop("Profile16.sav")
        assert files == siblings, "an unrelated save or companion changed"
        assert candidate == (root / "interrupted-layout-18.sav").read_bytes()  # Same staged candidate on retry.
        assert applied["installedSHA256"] == hashlib.sha256(candidate).hexdigest()
        check_installed(candidate)
        saved = (root / "Library/Application Support/MacGamingTrainer/hades2/saves/snapshots"
                 / applied["previousSnapshotId"] / "files/main/Profile16.sav")
        assert saved.read_bytes() == source(), "retry checkpoint lost the original slot bytes"
        print(f"Hades II independent mixed Save transaction: {len(receipts)} Swift Host receipts and exact bytes")


if __name__ == "__main__":
    replay(*(Path(arg).resolve() for arg in sys.argv[1:]))
