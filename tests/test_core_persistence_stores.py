"""Contract and behavior tests for Core VersionedDocumentStore, ProfileStore, and Hades I D4 shortcuts."""

from base64 import b64decode
import fcntl
import io
import json
import logging
import os
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError, GameAdapterContext
from core.persistence import ProfileStore, VersionedDocumentStore, normalize_shortcut_map
from core.protocol import JsonlRequestRouter
from games.hades.adapter import HadesAdapter
from games.hades.preferences import HadesPreferenceStore
from games.hades.schema import DEFAULT_FEATURES, DEFAULT_PREFERENCES, PREFERENCE_SCHEMA_VERSION


class _FakeHadesRuntime:
    def __init__(self):
        self.connected = False
        self.calls = []
        self.speed = 1.0
        self.features = dict(DEFAULT_FEATURES)

    def status(self):
        return {
            "connected": self.connected,
            "pid": 42 if self.connected else None,
            "heroReady": self.connected,
            "target": {"heroId": "run:hero:1"} if self.connected else None,
            "features": dict(self.features),
            "health": 50,
            "money": 25,
        }

    def command(self, command, params):
        self.calls.append((command, params))
        self.features = dict(params["features"])
        return self.status()

    def current_game_speed(self):
        return self.speed

    def set_game_speed(self, value):
        self.speed = value
        return value


def _chord(code: int, label: str, modifiers: int = 6144) -> dict:
    return {"keyCode": code, "modifiers": modifiers, "keyLabel": label}


# Empty/invalid shortcut patches remain empty and current schema accepts chord
# objects only. Legacy integer digit layouts are deliberately not Profile-compatible.
assert normalize_shortcut_map(None) == {}
assert normalize_shortcut_map({}) == {}
assert normalize_shortcut_map({'knownAction': 1, 'toggleAction': 0}) == {}
future = {'futureFeature': _chord(18, '1')}
assert normalize_shortcut_map(future) == future
future_collision = {
    'aaaFutureFeature': _chord(18, '1'),
    'knownAction': _chord(18, '1'),
}
assert normalize_shortcut_map(future_collision) == future_collision, (
    'backend preserves forward-compatible IDs and leaves shortcut ordering to the Swift action registry'
)
many_future = {
    f'futureFeature{i}': _chord(100 + i, f'K{i}')
    for i in range(70)
}
assert normalize_shortcut_map(many_future) == many_future, (
    'normalization must not silently truncate forward-compatible action IDs'
)
assert normalize_shortcut_map({'bad action': _chord(18, '1')}) == {}
assert normalize_shortcut_map({'../escape': _chord(18, '1')}) == {}

valid = {
    'knownAction': _chord(18, '1'),
    'otherAction': _chord(19, '2'),
    'thirdAction': _chord(5, 'G'),
}
assert normalize_shortcut_map(valid) == valid
versioned = {"_layoutVersion": 1, **valid}
assert normalize_shortcut_map(versioned) == versioned
future_layout_version = {"_layoutVersion": 2, **valid}
assert normalize_shortcut_map(future_layout_version) == future_layout_version, (
    "preserve a future shortcut-layout marker so the frontend can report that it left shortcuts unchanged"
)
assert normalize_shortcut_map({"_layoutVersion": True, **valid}) == valid


# Backend preserves duplicate assignments instead of making UI-order decisions.
# The current Swift shortcut store owns conflict resolution for action IDs it knows;
# this also prevents an unknown future action from deleting a current assignment.
duplicated = {
    'knownAction': _chord(18, '1'),
    'otherAction': _chord(18, '1'),
    'toggleAction': _chord(29, '0'),
}
assert normalize_shortcut_map(duplicated) == duplicated

# Chord envelope is deliberately strict. Legacy integers, unknown modifier
# bits, booleans masquerading as ints, control characters and out-of-range
# values are not persisted.
invalid = {
    'knownAction': {'keyCode': True, 'modifiers': 6144, 'keyLabel': '1'},
    'otherAction': {'keyCode': 19, 'modifiers': -1, 'keyLabel': '2'},
    'invalidModifiers': {'keyCode': 8, 'modifiers': 1, 'keyLabel': 'C'},
    'invalidLabel': {'keyCode': 20, 'modifiers': 6144, 'keyLabel': '\n'},
    'invalidCode': {'keyCode': 70000, 'modifiers': 6144, 'keyLabel': '4'},
    'extraKey': {'keyCode': 23, 'modifiers': 6144, 'keyLabel': '5', 'extra': 1},
}
assert normalize_shortcut_map(invalid) == {}

with tempfile.TemporaryDirectory(prefix="mgt-core-stores-") as temporary:
    root = Path(temporary)

    # 1. Core VersionedDocumentStore: fallback mode quarantines corrupt JSON,
    # refuses newer schema without overwriting, and uses caller error keys.
    doc_path = root / "doc.json"

    class CustomSchemaError(RuntimeError):
        def __init__(self, found, supported):
            super().__init__(f"custom.error.schema.{found}.{supported}")
            self.found = found
            self.supported = supported

    store = VersionedDocumentStore(
        doc_path,
        schema_version=2,
        compatibility_floor=1,
        defaults=lambda: {"flag": False},
        normalize=lambda raw, version: {"flag": bool(raw.get("flag", False))},
        quarantine_corrupt=True,
        fallback_on_error=True,
        newer_schema_error=CustomSchemaError,
    )
    doc_path.write_text("{broken", encoding="utf-8")
    logging.disable(logging.CRITICAL)
    try:
        loaded, initialized = store.load()
    finally:
        logging.disable(logging.NOTSET)
    assert loaded == {"flag": False} and initialized is False
    assert not doc_path.exists()
    assert len(list(root.glob("doc.json.corrupt-*"))) == 1

    future_bytes = json.dumps({"schemaVersion": 3, "flag": True}).encode("utf-8")
    doc_path.write_bytes(future_bytes)
    safe, initialized = store.load()
    assert safe == {"flag": False} and initialized is False
    assert store.unsupported_schema_version == 3
    try:
        store.save({"flag": True})
    except CustomSchemaError as error:
        assert (error.found, error.supported) == (3, 2)
    else:
        raise AssertionError("VersionedDocumentStore overwrote newer schema")
    assert doc_path.read_bytes() == future_bytes

    # Strict mode raises caller-supplied read errors on missing schema version (< floor).
    strict_path = root / "strict.json"
    strict_path.write_text(json.dumps({"flag": True}), encoding="utf-8")
    strict_store = VersionedDocumentStore(
        strict_path,
        schema_version=2,
        compatibility_floor=1,
        defaults=lambda: {"flag": False},
        normalize=lambda raw, version: {"flag": bool(raw["flag"])},
        quarantine_corrupt=False,
        fallback_on_error=False,
        newer_schema_error=CustomSchemaError,
        older_schema_error=lambda found, supported: KeyError(f"old:{found}"),
    )
    try:
        strict_store.load()
    except KeyError as error:
        assert "old:0" in str(error)
    else:
        raise AssertionError("missing schemaVersion below floor succeeded in strict mode")

    # 2. Core ProfileStore: name sanitization, envelope guards, shortcuts normalization.
    profiles = ProfileStore(
        root / "profiles",
        schema_version=2,
        compatibility_floor=1,
        payload_key="settings",
        normalize_payload=lambda payload, version: {"x": int(payload["x"])},
        prepare_save_payload=lambda payload: {"x": int(payload["x"])},
        game_id="samplegame",
        slug_length=16,
        retired_shortcut_actions=("retiredAction",),
        invalid_name_error=lambda reason: ValueError(f"name.{reason}"),
        not_found_error=lambda name: FileNotFoundError(name),
        newer_schema_error=CustomSchemaError,
    )
    for bad_name, expected in ((123, "name.non_string"), ("../bad", "name.separator"), ("", "name.length")):
        try:
            profiles.sanitize_name(bad_name)
        except ValueError as error:
            assert str(error) == expected
        else:
            raise AssertionError((bad_name, expected))

    rows = profiles.save(
        "  Run Build  ",
        {"x": 42},
        {"_layoutVersion": 1, "invincibility": _chord(18, "1"), "retiredAction": _chord(19, "2")},
    )
    assert [row["name"] for row in rows] == ["Run Build"]
    loaded_profile = profiles.load("Run Build")
    assert loaded_profile["settings"] == {"x": 42}
    assert loaded_profile["shortcuts"] == {"_layoutVersion": 1, "invincibility": _chord(18, "1")}

    # Future profiles remain opaque, safe to display, and protected by the same writer lock.
    invalid_display_path = profiles.path("future-display")
    invalid_display_bytes = json.dumps({
        "schemaVersion": profiles.schema_version + 1,
        "name": chr(0xD800),
        "updatedAt": chr(0xDC00),
        "settings": {"future": True},
    }).encode("utf-8")
    invalid_display_path.write_bytes(invalid_display_bytes)
    wire_rows = profiles.list()
    untrusted_row = next(row for row in wire_rows if row["id"] == invalid_display_path.stem)
    assert untrusted_row["name"] == invalid_display_path.stem and untrusted_row["updatedAt"] == ""
    JsonlRequestRouter.encode_reply({"profiles": wire_rows})
    exported = profiles.manage_newer("export", invalid_display_path.stem)
    assert b64decode(exported["profileBytes"]) == invalid_display_bytes

    original_replace = os.replace
    original_link = os.link
    mutations = []


    def check_lock(func, kind):
        def write(source, target):
            with (profiles.root / ".profiles.lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    mutations.append(kind)
                else:
                    raise AssertionError(f"{kind} published outside the common profile writer lock")
            return func(source, target)
        return write


    with patch("core.persistence.os.replace", side_effect=check_lock(original_replace, "save")), patch(
        "core.persistence.os.link", side_effect=check_lock(original_link, "copy"),
    ):
        profiles.save("locked-publication", {"x": 1})
        profiles.manage_newer("copy", invalid_display_path.stem, "opaque-publication")
    assert mutations == ["save", "copy"]
    copied_path = profiles.path("opaque-publication")
    copied_bytes = copied_path.read_bytes()
    try:
        profiles.save("opaque-publication", {"x": 1})
    except CustomSchemaError:
        assert copied_path.read_bytes() == copied_bytes
    else:
        raise AssertionError("ordinary save overwrote a published future copy")

    # Runtime faults in a module normalizer say nothing about the file's data.
    # Preserve the original path and surface that fault without quarantining it.
    valid_profile_path = profiles.path("Run Build")
    valid_profile_bytes = valid_profile_path.read_bytes()
    with patch.object(profiles, "_normalize_payload", side_effect=RuntimeError("normalizer unavailable")):
        try:
            profiles.load("Run Build")
        except RuntimeError as error:
            assert str(error) == "normalizer unavailable"
        else:
            raise AssertionError("unexpected normalizer failure was hidden")
    assert valid_profile_path.read_bytes() == valid_profile_bytes
    assert not list(profiles.root.glob(valid_profile_path.name + ".corrupt-*"))

    # Wrong gameID fails validation and quarantines corrupt envelope.
    wrong_game = profiles.path("wrong-game")
    wrong_game.write_text(
        json.dumps(
            {
                "schemaVersion": 2,
                "gameID": "othergame",
                "name": "wrong-game",
                "updatedAt": "2026-11-23T00:00:00+00:00",
                "settings": {"x": 1},
            }
        ),
        encoding="utf-8",
    )
    logging.disable(logging.CRITICAL)
    try:
        try:
            profiles.load("wrong-game")
        except ValueError:
            pass
        else:
            raise AssertionError("ProfileStore loaded mismatched gameID")
    finally:
        logging.disable(logging.NOTSET)
    assert not wrong_game.exists()
    assert len(list((root / "profiles").glob(wrong_game.name + ".corrupt-*"))) == 1

    # Default error factories (ValueError) must still quarantine corrupt envelopes instead of matching schema errors.
    default_profiles = ProfileStore(
        root / "default-profiles",
        schema_version=2,
        compatibility_floor=1,
        payload_key="settings",
        normalize_payload=lambda payload, version: {"x": int(payload["x"])},
        prepare_save_payload=lambda payload: {"x": int(payload["x"])},
        corrupt_error=lambda reason, exc: RuntimeError(f"corrupt.{reason}:{exc}"),
    )
    bad_default = default_profiles.path("bad-default")
    bad_default.parent.mkdir(parents=True, exist_ok=True)
    bad_default.write_text(
        json.dumps(
            {
                "schemaVersion": 2,
                "name": "bad-default",
                "updatedAt": "2026-11-23T00:00:00+00:00",
                "settings": "not-a-dict",
            }
        ),
        encoding="utf-8",
    )
    logging.disable(logging.CRITICAL)
    try:
        try:
            default_profiles.load("bad-default")
        except RuntimeError as error:
            assert str(error).startswith("corrupt.invalid_envelope:")
        else:
            raise AssertionError("default ProfileStore did not wrap corrupt envelope as corrupt error")
    finally:
        logging.disable(logging.NOTSET)
    assert not bad_default.exists()
    assert len(list((root / "default-profiles").glob(bad_default.name + ".corrupt-*"))) == 1

    # 3. D4 parity in Hades I adapter: profiles store and replay optional shortcuts,
    # while legacy Hades I profiles without shortcuts return an empty map.
    hades_data = root / "hades-data"
    hades_context = GameAdapterContext("hades", "Hades", 2, ROOT / "Modules/hades", {})
    hades_runtime = _FakeHadesRuntime()
    hades_adapter = HadesAdapter(
        hades_context,
        runtime=hades_runtime,
        preferences=HadesPreferenceStore(hades_data / "preferences.json"),
        locate_process=lambda: (42, "/tmp/Hades/Game.macOS"),
    )
    shortcut_patch = {
        "_layoutVersion": 1,
        "invincibility": _chord(99, "F3", modifiers=1 << 8 | 1 << 12),
    }
    hades_adapter.dispatch("set_feature", {"feature": "invincibility", "value": True}, "feat-on")
    saved_profiles = hades_adapter.dispatch(
        "save_profile", {"name": "With Shortcuts", "shortcuts": shortcut_patch}, "save-shortcuts"
    )["profiles"]
    assert [row["name"] for row in saved_profiles] == ["With Shortcuts"]
    loaded_hades = hades_adapter.dispatch("load_profile", {"name": "With Shortcuts"}, "load-shortcuts")
    assert loaded_hades["shortcuts"] == shortcut_patch

    # Non-dict shortcuts input is rejected instead of being ignored.
    try:
        hades_adapter.dispatch("save_profile", {"name": "Bad Shortcuts", "shortcuts": ["not-a-dict"]}, "bad-shortcuts")
    except AdapterError as error:
        assert error.code == "invalid_value"
    else:
        raise AssertionError("invalid Hades I shortcuts payload was accepted")

    # Legacy Hades I profile without shortcuts key returns empty shortcuts (D4).
    legacy_path = hades_adapter.profiles.path("Legacy No Shortcuts")
    legacy_path.write_text(
        json.dumps(
            {
                "schemaVersion": PREFERENCE_SCHEMA_VERSION,
                "gameID": "hades",
                "name": "Legacy No Shortcuts",
                "updatedAt": "2026-11-22T00:00:00+00:00",
                "features": dict(DEFAULT_PREFERENCES),
            }
        ),
        encoding="utf-8",
    )
    loaded_legacy = hades_adapter.dispatch("load_profile", {"name": "Legacy No Shortcuts"}, "load-legacy")
    assert loaded_legacy["shortcuts"] == {}
    assert normalize_shortcut_map({"bad key": _chord(18, "1")}) == {}

    # HadesProfileStore logs corrupt envelopes as corrupt (not unsupported schema) and keeps profile_write_failed on missing delete.
    bad_hades = hades_adapter.profiles.path("Corrupt Hades")
    bad_hades.write_text(
        json.dumps(
            {
                "schemaVersion": PREFERENCE_SCHEMA_VERSION,
                "gameID": "hades",
                "name": "Corrupt Hades",
                "updatedAt": "2026-11-22T00:00:00+00:00",
                "features": "not-a-dict",
            }
        ),
        encoding="utf-8",
    )
    captured_log = io.StringIO()
    handler = logging.StreamHandler(captured_log)
    logging.getLogger().addHandler(handler)
    try:
        listed = hades_adapter.profiles.list()
    finally:
        logging.getLogger().removeHandler(handler)
    assert [row["name"] for row in listed] == ["Legacy No Shortcuts", "With Shortcuts"]
    assert "Ignoring corrupt profile" in captured_log.getvalue()
    assert "Ignoring unsupported Profile schema" not in captured_log.getvalue()
    invalid_features = json.loads(bad_hades.read_text(encoding="utf-8"))
    invalid_features["features"] = dict(DEFAULT_PREFERENCES, damageMultiplier="invalid")
    bad_hades.write_text(json.dumps(invalid_features), encoding="utf-8")
    try:
        hades_adapter.profiles.load("Corrupt Hades")
    except AdapterError as error:
        assert error.code == "profile_read_failed"
    else:
        raise AssertionError("invalid Profile preferences bypassed the module read-error mapping")
    bad_hades.unlink()

    try:
        hades_adapter.dispatch("delete_profile", {"name": "Missing Profile"}, "del-missing")
    except AdapterError as error:
        assert error.code == "profile_write_failed"
    else:
        raise AssertionError("missing profile delete did not report profile_write_failed")

print("core_persistence_stores_ok")
