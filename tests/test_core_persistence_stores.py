"""Contract and behavior tests for Core VersionedDocumentStore, ProfileStore, and shortcut normalization."""

from base64 import b64decode
import fcntl
import json
import logging
import os
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.persistence import ProfileStore, VersionedDocumentStore, atomic_write_text, normalize_shortcut_map  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402


def _chord(code: int, label: str, modifiers: int = 6144) -> dict:
    return {"keyCode": code, "modifiers": modifiers, "keyLabel": label}


assert normalize_shortcut_map(None) == {}
assert normalize_shortcut_map({}) == {}
assert normalize_shortcut_map({"knownAction": 1, "toggleAction": 0}) == {}
future = {"futureFeature": _chord(18, "1")}
assert normalize_shortcut_map(future) == future
future_collision = {
    "aaaFutureFeature": _chord(18, "1"),
    "knownAction": _chord(18, "1"),
}
assert normalize_shortcut_map(future_collision) == future_collision
many_future = {f"futureFeature{i}": _chord(100 + i, f"K{i}") for i in range(70)}
assert normalize_shortcut_map(many_future) == many_future
assert normalize_shortcut_map({"bad action": _chord(18, "1")}) == {}
assert normalize_shortcut_map({"../escape": _chord(18, "1")}) == {}

valid = {
    "knownAction": _chord(18, "1"),
    "otherAction": _chord(19, "2"),
    "thirdAction": _chord(5, "G"),
}
assert normalize_shortcut_map(valid) == valid
versioned = {"_layoutVersion": 1, **valid}
assert normalize_shortcut_map(versioned) == versioned
future_layout_version = {"_layoutVersion": 2, **valid}
assert normalize_shortcut_map(future_layout_version) == future_layout_version
assert normalize_shortcut_map({"_layoutVersion": True, **valid}) == {"_layoutVersion": None}

duplicated = {
    "knownAction": _chord(18, "1"),
    "otherAction": _chord(18, "1"),
    "toggleAction": _chord(29, "0"),
}
assert normalize_shortcut_map(duplicated) == duplicated

invalid = {
    "knownAction": {"keyCode": True, "modifiers": 6144, "keyLabel": "1"},
    "otherAction": {"keyCode": 19, "modifiers": -1, "keyLabel": "2"},
    "invalidModifiers": {"keyCode": 8, "modifiers": 1, "keyLabel": "C"},
    "invalidLabel": {"keyCode": 20, "modifiers": 6144, "keyLabel": "\n"},
    "invalidCode": {"keyCode": 70000, "modifiers": 6144, "keyLabel": "4"},
    "extraKey": {"keyCode": 23, "modifiers": 6144, "keyLabel": "5", "extra": 1},
}
assert normalize_shortcut_map(invalid) == {}

with tempfile.TemporaryDirectory(prefix="mgt-core-stores-") as temporary:
    root = Path(temporary)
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

    # The feature profile remains readable and savable independently of an
    # unreadable or newer shortcut layout. Keep the original shortcut subtree,
    # including fields that this build does not understand.
    preserved_path = profiles.path("independent shortcut layout")
    profiles.save("independent shortcut layout", {"x": 42}, versioned)
    preserved_doc = json.loads(preserved_path.read_text(encoding="utf-8"))
    for marker, expected in [(True, None), ("1", None), (1.5, None), (0, None), (None, None), (2, 2)]:
        shortcuts = {"_layoutVersion": marker, "knownAction": _chord(18, "1"), "futureRow": {"future": 4}}
        preserved_doc["shortcuts"] = shortcuts
        preserved_path.write_text(json.dumps(preserved_doc), encoding="utf-8")
        loaded = profiles.load("independent shortcut layout")
        assert loaded["settings"] == {"x": 42}
        assert loaded["shortcuts"]["_layoutVersion"] == expected
        profiles.save("independent shortcut layout", {"x": 43}, versioned)
        updated = json.loads(preserved_path.read_text(encoding="utf-8"))
        assert updated["settings"] == {"x": 43}
        assert updated["shortcuts"] == shortcuts
    preserved_doc["shortcuts"] = {"knownAction": _chord(18, "1")}
    preserved_path.write_text(json.dumps(preserved_doc), encoding="utf-8")
    assert profiles.load("independent shortcut layout")["shortcuts"] == preserved_doc["shortcuts"]
    profiles.save("independent shortcut layout", {"x": 43}, versioned)
    assert profiles.load("independent shortcut layout")["shortcuts"] == versioned
    # An external editor can migrate the protected shortcut subsection
    # while our replacement is being staged. Do not put its old format back.
    preserved_doc["shortcuts"] = future_layout_version
    preserved_path.write_text(json.dumps(preserved_doc), encoding="utf-8")
    external_doc = {**preserved_doc, "shortcuts": versioned, "settings": {"x": 44}}

    def external_migration(path, text, **kwargs):
        path.write_text(json.dumps(external_doc), encoding="utf-8")
        atomic_write_text(path, text, **kwargs)

    with patch("core.persistence.atomic_write_text", side_effect=external_migration):
        try:
            profiles.save("independent shortcut layout", {"x": 45}, versioned)
        except ValueError as error:
            assert str(error) == "shortcuts"
        else:
            raise AssertionError("Profile Save replaced an externally migrated shortcut layout")
    assert json.loads(preserved_path.read_text(encoding="utf-8")) == external_doc
    profiles.delete("independent shortcut layout")

    invalid_display_path = profiles.path("future-display")
    invalid_display_bytes = json.dumps(
        {
            "schemaVersion": profiles.schema_version + 1,
            "name": chr(0xD800),
            "updatedAt": chr(0xDC00),
            "settings": {"future": True},
        }
    ).encode("utf-8")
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
        "core.persistence.os.link", side_effect=check_lock(original_link, "copy")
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

print("core_persistence_stores_ok")
