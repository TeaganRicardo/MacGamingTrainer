"""Verify old-format data is preserved before Hades II startup moves it."""

from hashlib import sha256
import json


DATA = "Library/Application Support/MacGamingTrainer"
PREFS = "desired-state.json"
PROFILE = "profiles/" + sha256(b"Classic").hexdigest()[:24] + ".json"
JOURNAL = "hades2/runtime-recovery.json"
GAME = "Library/Application Support/Supergiant Games/Hades II/Profile1.sav"
BACKUP = "legacy-hades2-settings/v0.5.1"
WARNING = "hades2.warning.legacySettingsBackupFailed"
ERROR = "hades2.error.legacySettingsBackupFailed"
CHORD = {"invincibility": {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}}
WITNESSES = {
    JOURNAL: b'{"schemaVersion":1,"pid":4242,"identity":"disposable","requests":[]}',
    "hades2/saves/snapshots/fixture/member.sav": b"snapshot remains",
}


def settings(home, *, pref=True, profiles=True, empty=False):
    home.mkdir()
    root = home / DATA
    contents = {}
    if pref:
        contents[PREFS] = b'{"schemaVersion": 11, "invincibility": true}\r\n'
    if profiles:
        contents[PROFILE] = (json.dumps(dict(name="Classic", schemaVersion=6, desiredSchemaVersion=11,
            updatedAt="2026-12-15T01:00:00Z", desired={"invincibility": True}, shortcuts=CHORD)) + "\n").encode()
        contents["profiles/support/raw.bin"] = b"\0\xffprofile companion"
        (root / "profiles/empty").mkdir(parents=True)
    elif empty:
        (root / "profiles").mkdir(parents=True)
    for name, data in {**contents, **WITNESSES}.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    game = home / GAME
    game.parent.mkdir(parents=True)
    game.write_bytes(b"save remains")
    return root, contents


def check_legacy_settings_backup(root, run):
    def setup(name, **options):
        home = root / ("legacy-settings-" + name)
        data, originals = settings(home, **options)
        for file in ("host", "worker", "module.json"):
            (home / file).symlink_to(root / file)
        return home, data, originals

    def send(home, *requests):
        requests = [{"id": str(idx), "command": command, "params": params}
                    for idx, (command, params) in enumerate(requests)]
        (home / "requests.json").write_text(json.dumps(requests))
        return run(home, "swift", journey="hades2.worker.profiles")

    def verify(home, data, originals, *, empty=False):
        backup = data / BACKUP
        manifest = json.loads((backup / "manifest.json").read_bytes())
        entries = manifest["profileEntries"]
        expected_profiles = (
            [{"path": "empty"},
             {"path": "support"},
             {"path": "support/raw.bin", "sha256": sha256(originals["profiles/support/raw.bin"]).hexdigest()},
             {"path": PROFILE.removeprefix("profiles/"), "sha256": sha256(originals[PROFILE]).hexdigest()}]
            if PROFILE in originals else [] if empty else None)
        if expected_profiles:
            expected_profiles.sort(key=lambda row: row["path"].encode())
        assert manifest == {
            "release": "v0.5.1",
            "preferencesSHA256": sha256(originals[PREFS]).hexdigest() if PREFS in originals else None,
            "profileEntries": expected_profiles,
        }, manifest
        assert {p.relative_to(backup).as_posix(): p.read_bytes() for p in backup.rglob("*")
                if p.is_file() and p != backup / "manifest.json"} == originals
        if PROFILE in originals:
            assert (backup / "profiles/empty").is_dir()
        assert (backup / "profiles").exists() == (entries is not None)
        for path, data_bytes in WITNESSES.items():
            assert (data / path).read_bytes() == data_bytes
        assert (home / GAME).read_bytes() == b"save remains"
        return (backup / "manifest.json").read_bytes()

    home, data, original = setup("pair")
    reloaded, loaded = send(home, ("reload_preferences", {}), ("load_profile", {"name": "Classic"}))
    assert reloaded["ok"] and reloaded["result"]["invincibility"]
    assert loaded["ok"] and loaded["result"]["shortcuts"] == CHORD
    assert json.loads((data / PREFS).read_bytes())["relocatedTo"] == "hades2/desired-state.json"
    manifest = verify(home, data, original)
    saved, = send(home, ("save_profile", {"name": "New"}))
    assert saved["ok"] and verify(home, data, original) == manifest

    home, data, original = setup("interrupted")
    backup = data / BACKUP
    stage = backup.parent / ".v0.5.1-interrupted"
    stage.mkdir(parents=True)
    (stage / PREFS).write_bytes(b"left by a crash")
    backup.mkdir()
    # A manifest claiming both inputs were absent cannot be a committed backup.
    blank = backup / "manifest.json"
    blank.write_text(json.dumps(dict(release="v0.5.1", preferencesSHA256=None, profileEntries=None)))
    state, desired, profile = send(home, ("reload_preferences", {}),
        ("set_desired", {"feature": "invincibility", "value": False}), ("save_profile", {"name": "New"}))
    assert state["ok"] and WARNING in state["result"]["warnings"]
    for reply in (desired, profile):
        assert not reply["ok"] and reply["error"]["presentation"] == ERROR, reply
    assert not (data / "hades2" / PREFS).exists()
    assert not list((data / "hades2/profiles").glob("*.json"))
    assert {name: (data / name).read_bytes() for name in original} == original
    assert json.loads(blank.read_bytes()) == dict(release="v0.5.1", preferencesSHA256=None, profileEntries=None)
    blank.unlink()
    backup.rmdir()
    reply, = send(home, ("reload_preferences", {}))
    assert reply["ok"] and WARNING not in reply["result"].get("warnings", [])
    assert (stage / PREFS).read_bytes() == b"left by a crash"
    manifest = verify(home, data, original)
    # Simulate a restart after the backup is committed but before the marker.
    (data / PREFS).write_bytes(original[PREFS].replace(b"true", b"false"))
    assert send(home, ("reload_preferences", {}))[0]["ok"]
    assert verify(home, data, original) == manifest

    for name, pref, profiles, empty in (
        ("pref-only", True, False, False), ("profile-only", False, True, False),
        ("empty-directory", True, False, True), ("fresh", False, False, False),
    ):
        home, data, originals = setup(name, pref=pref, profiles=profiles, empty=empty)
        assert send(home, ("reload_preferences", {}))[0]["ok"]
        if originals:
            verify(home, data, originals, empty=empty)
        else:
            assert not (data / BACKUP).exists()
    for newer_member in (PREFS, PROFILE):
        home, data, originals = setup("mixed-" + newer_member.rsplit("/", 1)[-1])
        archive = data / BACKUP
        mixed = archive.parent / "unverified-mixed-source"
        newer = dict(originals)
        if newer_member == PREFS:
            newer[PREFS] = newer[PREFS].replace(b"11", b"14")
        else:
            profile = json.loads(newer[PROFILE])
            profile.update(schemaVersion=7, desiredSchemaVersion=14)
            newer[PROFILE] = json.dumps(profile).encode()

        def seed(items):
            (data / "profiles/empty").mkdir(parents=True, exist_ok=True)
            for name, content in items.items():
                target = data / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(content)

        def files(folder):
            return {p.relative_to(folder).as_posix(): p.read_bytes() for p in folder.rglob("*") if p.is_file()}

        def complete_migration():
            # The wire emits a delta; the second write must change the value.
            state, enabled, written = send(home, ("reload_preferences", {}),
                ("set_desired", {"feature": "invincibility", "value": True}),
                ("set_desired", {"feature": "invincibility", "value": False}))
            assert state["ok"] and not state["result"].get("warnings"), state
            marker = json.loads((data / PREFS).read_bytes())
            assert marker["relocatedTo"] == "hades2/desired-state.json" and marker["sourceWasPresent"] is True
            assert enabled["ok"] and written["ok"] and written["result"]["invincibility"] is False, (enabled, written)
            assert json.loads((data / "hades2" / PREFS).read_bytes())["invincibility"] is False

        seed(newer)
        complete_migration()
        assert not archive.exists(), "mixed data must not be represented as a verified v0.5.1 restore"
        first = files(mixed)
        partial = json.loads(first["manifest.json"])
        assert partial["release"] is None and partial["preferencesSHA256"] == sha256(newer[PREFS]).hexdigest()
        assert {k: v for k, v in first.items() if k != "manifest.json"} == newer

        # A later legitimate old root can still produce the first verified pair.
        seed(originals)
        complete_migration()
        manifest = verify(home, data, originals)
        assert files(mixed) == first

        # A later mixed retry cannot replace either previously published copy.
        seed(newer)
        complete_migration()
        assert verify(home, data, originals) == manifest and files(mixed) == first

    print("Hades II legacy rollback: preservation, retry, missing inputs and mixed formats verified")
