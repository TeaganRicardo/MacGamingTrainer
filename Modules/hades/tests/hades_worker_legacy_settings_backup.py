"""Replay Hades's legacy backup at the first profile or preference write."""

from hashlib import sha256
import json


LEGACY = {
    "invincibility": False, "moneyNoDecrease": True, "rerollsNoDecrease": False, "fullGodGauge": False,
    "fullHealth": False, "infiniteAmmo": False, "forceRerolls": False, "boonRarityEnabled": False,
    "damageMultiplier": 1, "incomingDamageMultiplier": 1, "moveSpeedMultiplier": 1,
    "attackSpeedMultiplier": 1, "dashBonus": 0, "gameSpeed": 2.5,
}
DATA = "Library/Application Support/MacGamingTrainer/hades"
PREF = "preferences.json"
GAME_SAVE = "Library/Application Support/Supergiant Games/Hades/Profile1.sav"
PROFILE = "profiles/" + sha256(b"Classic").hexdigest() + ".json"
JOURNAL = b'{"schemaVersion":2,"pid":4242,"identity":"disposable","method":"set_feature","outcome":"unknown","receipt":null}'
WITNESSES = {"runtime-request.json": JOURNAL, "saves/snapshots/fixture/member.sav": b"not included"}


def settings(home, preference=True, profile=True):
    data = home / DATA
    home.mkdir()
    old = {}
    if preference:
        old[PREF] = (" " + json.dumps({"schemaVersion": 1, "features": LEGACY}) + "\n").encode()
    if profile:
        old[PROFILE] = (json.dumps(dict(schemaVersion=1, name="Classic", gameID="hades",
                                        updatedAt="2026-01-01", features=LEGACY)) + "\n").encode()
        old["profiles/support/raw.bin"] = b"\xfe\0raw"
        (data / "profiles/empty").mkdir(parents=True)
    for path, content in {**old, **WITNESSES}.items():
        leaf = data / path
        leaf.parent.mkdir(parents=True, exist_ok=True)
        leaf.write_bytes(content)
    save = home / GAME_SAVE
    save.parent.mkdir(parents=True)
    save.write_bytes(b"game save not included")
    return data, old


def check_legacy_settings_backup(root, host, invoke):
    def send(home, command, **params):
        reply, = invoke(home, host, [{"id": command, "command": command, "params": params}])["replies"]
        return reply

    def verify(home, data, expected, empty_profiles=False):
        backup = data / "legacy-settings/v0.5.1"
        manifest = json.loads((backup / "manifest.json").read_bytes())
        assert manifest["release"] == "v0.5.1"
        assert manifest["preferencesSHA256"] == (sha256(expected[PREF]).hexdigest() if PREF in expected else None)
        entries = None
        if PROFILE in expected:
            entries = [{"path": "empty"}, {"path": "support"}]
            entries += [{"path": path.removeprefix("profiles/"), "sha256": sha256(content).hexdigest()}
                        for path, content in expected.items() if path.startswith("profiles/")]
            entries.sort(key=lambda row: row["path"].encode())
            assert (backup / "profiles/empty").is_dir()
        elif empty_profiles:
            entries = []
        assert manifest["profileEntries"] == entries, manifest
        actual = {p.relative_to(backup).as_posix(): p.read_bytes()
                  for p in backup.rglob("*") if p.is_file() and p.name != "manifest.json"}
        assert actual == expected, actual
        for path, content in WITNESSES.items():
            assert (data / path).read_bytes() == content
        assert (home / GAME_SAVE).read_bytes() == b"game save not included"
        return backup

    for index, first in enumerate(("save_profile", "load_profile")):
        home = root / f"legacy-settings-pair-{index}"
        data, original = settings(home)
        assert send(home, "list_profiles")["ok"] and not (data / "legacy-settings").exists()
        if first == "save_profile":
            assert send(home, first, name="Candidate")["ok"]
        else:
            assert send(home, first, name="Classic")["ok"]
            assert json.loads((data / PREF).read_bytes())["schemaVersion"] > 1
        archive = verify(home, data, original)
        manifest = (archive / "manifest.json").read_bytes()
        assert send(home, "save_profile", name="Other")["ok"]
        assert verify(home, data, original) == archive
        assert (archive / "manifest.json").read_bytes() == manifest

    # A failed commit must not advance either active document. A staging
    # directory with only one copied file simulates termination before publish.
    home = root / "legacy-settings-interrupted"
    data, original = settings(home)
    base = data / "legacy-settings"
    base.write_bytes(b"blocks directory on disk")
    for command, name in (("load_profile", "Classic"), ("save_profile", "Candidate")):
        reply = send(home, command, name=name)
        assert not reply["ok"] and reply["error"]["presentation"] == "hades.error.legacySettingsBackupFailed", reply
        assert all((data / file).read_bytes() == content for file, content in original.items())
        assert list((data / "profiles").glob("*.json")) == [data / PROFILE]
    base.unlink()
    stage = base / ".v0.5.1-interrupted"
    stage.mkdir(parents=True)
    (stage / PREF).write_bytes(b"partial staging bytes")
    # An incomplete final copy must never be used or silently replaced either.
    published = base / "v0.5.1"
    published.mkdir()
    reply = send(home, "load_profile", name="Classic")
    assert not reply["ok"] and reply["error"]["presentation"] == "hades.error.legacySettingsBackupFailed"
    assert all((data / file).read_bytes() == content for file, content in original.items())
    assert list(published.iterdir()) == []
    published.rmdir()
    assert send(home, "load_profile", name="Classic")["ok"]
    verify(home, data, original)
    assert (stage / PREF).read_bytes() == b"partial staging bytes"

    # A symlink must never be treated as a regular snapshot member. An
    # interrupted/invalid archive is not overwritten, even on retry.
    home = root / "legacy-settings-symbolic-member"
    data, original = settings(home)
    outside = home / "unrelated.bin"
    outside.write_bytes(b"must never enter archive")
    link = data / "profiles/support/redirect.bin"
    link.symlink_to(outside)
    reply = send(home, "save_profile", name="Candidate")
    assert not reply["ok"] and reply["error"]["presentation"] == "hades.error.legacySettingsBackupFailed", reply
    assert not (data / "legacy-settings/v0.5.1").exists()
    assert all((data / path).read_bytes() == content for path, content in original.items())
    assert outside.read_bytes() == b"must never enter archive"
    link.unlink()
    assert send(home, "save_profile", name="Candidate")["ok"]
    verify(home, data, original)

    # Absence is distinct from a directory created by the active profile write.
    for preference, profile, empty in (
        (True, False, False), (True, False, True), (False, True, False),
        (False, False, False), (False, False, True),
    ):
        home = root / f"legacy-settings-missing-{preference}-{profile}-{empty}"
        data, original = settings(home, preference, profile)
        if empty:
            (data / "profiles").mkdir()
        assert send(home, "save_profile", name="Candidate")["ok"]
        if original:
            verify(home, data, original, empty_profiles=empty)
        else:
            assert not (data / "legacy-settings").exists()
