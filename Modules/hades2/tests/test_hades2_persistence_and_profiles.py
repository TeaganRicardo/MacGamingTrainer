"""Hades II preference/profile durability, schema guards, Unicode stores, and Swift UI adapter."""

from base64 import b64decode
import errno
import json
import logging
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from games.hades2.persistence import PersistenceError, UnsupportedSchemaVersionError  # noqa: E402
from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION, Hades2PreferenceStore  # noqa: E402
from games.hades2.profile_service import PROFILE_SCHEMA_VERSION, Hades2ProfileService  # noqa: E402
from persistence_test_helpers import assert_store_durability, assert_store_inspection_safety  # noqa: E402

with tempfile.TemporaryDirectory(prefix="mgt-hades2-persistence-") as directory:
    root = Path(directory)
    prefs = Hades2PreferenceStore(root / "hades2/desired-state.json")
    profiles = Hades2ProfileService(root / "hades2/profiles")
    desired = {**prefs.defaults(), "invincibility": True}
    desired_off = {**desired, "invincibility": False}

    previous_logging = logging.root.manager.disable
    logging.disable(logging.CRITICAL)
    try:
        assert_store_durability(
            (
                (
                    prefs.path,
                    prefs.save,
                    lambda: prefs.load()[0],
                    desired,
                    desired_off,
                    PersistenceError,
                    "persistence_failed",
                ),
                (
                    profiles.path("战斗"),
                    lambda value: profiles.save("战斗", value),
                    lambda: profiles.load("战斗")["desired"],
                    desired,
                    desired_off,
                    PersistenceError,
                    "persistence_failed",
                ),
            )
        )

        # Preserve pretty-printed UTF-8 JSON serializer formatting with trailing newline.
        for path in (prefs.path, profiles.path("战斗")):
            doc = json.loads(path.read_text(encoding="utf-8"))
            assert (
                path.read_bytes()
                == (json.dumps(doc, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + "\n").encode("utf-8")
            )

        assert_store_inspection_safety(
            (
                (
                    prefs.path,
                    prefs.save,
                    desired,
                    PersistenceError,
                    "persistence_failed",
                    "hades2.error.preferenceWriteBlocked",
                    UnsupportedSchemaVersionError,
                    (),
                ),
                (
                    profiles.path("战斗"),
                    lambda value: profiles.save("战斗", value),
                    desired,
                    PersistenceError,
                    "persistence_failed",
                    "hades2.error.profileReadFailed",
                    UnsupportedSchemaVersionError,
                    (
                        lambda baseline: json.dumps(
                            {**json.loads(baseline), "desiredSchemaVersion": 99999}
                        ).encode("utf-8"),
                    ),
                ),
            )
        )

        # Unreadable Profile stays intact and surfaces a read failure.
        path = profiles.path("战斗")
        before = path.read_bytes()
        failure = PermissionError("temporary read denial")
        real_read_text = Path.read_text

        def deny_profile_read(selected, *args, **kwargs):
            if selected == path:
                raise failure
            return real_read_text(selected, *args, **kwargs)

        with patch.object(Path, "read_text", deny_profile_read):
            try:
                profiles.load("战斗")
            except PersistenceError as error:
                assert error.presentation == "hades2.error.profileReadFailed"
                assert error.__cause__ is failure
            else:
                raise AssertionError("unreadable Hades II Profile was loaded")
            with patch("core.persistence.logging.exception") as diagnostics:
                assert profiles.list() == []
            assert len(diagnostics.call_args_list) == 1
            assert diagnostics.call_args.args[0] == "Could not read profile %s; preserving file"
        assert path.read_bytes() == before
        assert not list(path.parent.glob(path.name + ".corrupt-*"))

        # Indeterminate startup desired-state read blocks later save instead of overwriting.
        pref_path = prefs.path
        pref_before = pref_path.read_bytes()
        pref_failure = OSError(errno.EIO, "desired-state inspection unavailable")

        def deny_desired_read(selected, *args, **kwargs):
            if selected == pref_path:
                raise pref_failure
            return real_read_text(selected, *args, **kwargs)

        with patch.object(Path, "is_file", return_value=False), patch.object(Path, "read_text", deny_desired_read):
            loaded, initialized = prefs.load()
        assert initialized is False and loaded == prefs.defaults()
        assert isinstance(prefs.write_blocked_error, PersistenceError)
        try:
            prefs.save(desired)
        except PersistenceError as error:
            assert error.presentation == "hades2.error.preferenceWriteBlocked"
        else:
            raise AssertionError("indeterminate startup inspection permitted an overwrite")
        assert pref_path.read_bytes() == pref_before
        assert not list(pref_path.parent.glob(pref_path.name + ".corrupt-*"))
        assert prefs.load()[1] is True
        assert prefs.write_blocked_error is None
    finally:
        logging.disable(previous_logging)

    # Canonically equivalent Unicode names + newer-schema management on Hades2ProfileService.
    unicode_store = Hades2ProfileService(root / "unicode-profiles")
    names = ["Caf\u00e9", "Cafe\u0301"]
    for index, name in enumerate(names):
        unicode_store.save(name, {**Hades2PreferenceStore.defaults(), "invincibility": bool(index)})
    originals = {name: unicode_store.path(name).read_bytes() for name in names}
    rows = unicode_store.list()
    assert {row["name"] for row in rows} == set(names) and len({row["id"] for row in rows}) == 2
    assert Hades2ProfileService(unicode_store.root).list() == rows
    for index, name in enumerate(names):
        assert unicode_store.load(name)["desired"]["invincibility"] is bool(index)
    unicode_store.delete(names[0])
    remaining = unicode_store.list()
    assert len(remaining) == 1 and unicode_store.path(names[1]).read_bytes() == originals[names[1]]
    assert not unicode_store.path(names[0]).exists()
    unicode_store.delete(names[1])
    assert unicode_store.list() == []

    version = PROFILE_SCHEMA_VERSION + 1
    assert DESIRED_STATE_SCHEMA_VERSION >= 1
    original = (
        '{\r\n  "schemaVersion": '
        + str(version)
        + ', "name": "Original", "future": {"precise": 4.1234567890123456789, "name":"Nested"}\r\n}\r\n'
    ).encode()
    source = unicode_store.path("Original")
    source.write_bytes(original)
    (row,) = unicode_store.list()
    assert row["newerSchemaVersion"] == str(version) and row["name"] == "Original"
    assert b64decode(unicode_store.manage_newer("export", row["id"])["profileBytes"]) == original
    copied = unicode_store.manage_newer("copy", row["id"], "Other")["profiles"]
    assert source.read_bytes() == original
    copy_path = unicode_store.path("Other")
    assert copy_path.read_bytes() == original.replace(b'"Original"', b'"Other"')
    assert next(item for item in copied if item["name"] == "Other")["id"] == copy_path.stem
    try:
        unicode_store.load("Original")
    except UnsupportedSchemaVersionError:
        pass
    else:
        raise AssertionError("newer Hades II Profile format was loaded")
    unicode_store.manage_newer("delete", row["id"])
    assert not source.exists()

# Hades2ManagementViews Profile manager binds TrainerProfileManagerView and shortcut warnings.
hades2 = (ROOT / "Modules/hades2/frontend/Views/Hades2ManagementViews.swift").read_text(encoding="utf-8")
adapter_slice = hades2[hades2.index("struct Hades2ProfileManagerView") : hades2.index("struct Hades2DiagnosticsView")]
assert "TrainerProfileManagerView(" in adapter_slice
assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile"):
    assert command in adapter_slice
assert "ManagementError(model, localization: localization)" in adapter_slice
assert "model.profileShortcutWarning.map" in hades2
assert ".onDisappear { model.clearProfileShortcutWarning() }" in hades2

print("hades2_persistence_and_profiles_ok")
