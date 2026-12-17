"""Hades II preference/profile durability, quarantine, schema contracts, Unicode stores, and Swift UI adapter."""

from __future__ import annotations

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

from core.adapter import GameAdapter, GameAdapterContext  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from games.hades2 import persistence  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from games.hades2.persistence import PersistenceError, UnsupportedSchemaVersionError  # noqa: E402
from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION, Hades2PreferenceStore  # noqa: E402
from games.hades2.profile_service import (  # noqa: E402
    PROFILE_SCHEMA_VERSION,
    Hades2ProfileService,
    _normalize_shortcuts,
)
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context  # noqa: E402
from persistence_test_helpers import assert_store_durability, assert_store_inspection_safety  # noqa: E402


def test_store_durability_inspection_and_unicode_profiles() -> None:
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
                    == (json.dumps(doc, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + "\n").encode(
                        "utf-8"
                    )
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


def test_adapter_persistence_failure_and_router_code() -> None:
    class FakeTransport:
        pid = 123
        last_duration = 0.0

        def alive(self):
            return True

        def detach(self):
            pass

        def close(self):
            pass

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    class PersistenceFailAdapter(GameAdapter):
        def __init__(self, module_dir: Path):
            super().__init__(
                GameAdapterContext(
                    game_id="fake",
                    display_name="Fake",
                    module_protocol_version=1,
                    module_dir=module_dir,
                    public_metadata={},
                )
            )
            self.state = {"connected": False}

        def dispatch(self, command, params, request_id):
            raise PersistenceError("cannot save")

        def close(self):
            pass

    with tempfile.TemporaryDirectory(prefix="mgt-persistence-integrity-") as directory:
        base = Path(directory)
        pref_path = base / "desired-state.json"
        store = Hades2PreferenceStore(pref_path)
        prefs = store.defaults()
        prefs["invincibility"] = True
        store.save(prefs)
        assert json.loads(pref_path.read_text(encoding="utf-8"))["invincibility"] is True
        assert list(base.glob(".desired-state.json.*.tmp")) == []

        previous_logging = logging.root.manager.disable
        logging.disable(logging.CRITICAL)
        try:
            def fail_replace(source, destination):
                raise OSError("simulated replace failure")

            with patch.object(persistence.os, "replace", side_effect=fail_replace):
                changed = dict(prefs)
                changed["invincibility"] = False
                try:
                    store.save(changed)
                except PersistenceError as error:
                    assert error.code == "persistence_failed"
                else:
                    raise AssertionError("desired-state write failure was swallowed")
            assert json.loads(pref_path.read_text(encoding="utf-8"))["invincibility"] is True
            assert list(base.glob(".desired-state.json.*.tmp")) == []

            profiles = Hades2ProfileService(base / "profiles")
            profiles.save("stable", prefs, {"invincibility": 1})
            profile_path = profiles.path("stable")
            profile_before = profile_path.read_bytes()
            with patch.object(persistence.os, "replace", side_effect=fail_replace):
                try:
                    profiles.save("stable", changed, {"invincibility": 1})
                except PersistenceError:
                    pass
                else:
                    raise AssertionError("profile write failure was swallowed")
            assert profile_path.read_bytes() == profile_before
            assert list((base / "profiles").glob(".*.tmp")) == []

            # Standalone preference & profile service usability without a transport adapter.
            loaded, initialized = store.load()
            assert initialized and loaded["invincibility"] is True
            profiles.save("standalone", loaded, {"invincibility": 1})
            assert profiles.load("standalone")["desired"]["invincibility"] is True
            assert profiles.delete("standalone")["deleted"] is True

            # Desired-only mutations persist before mutating memory or crossing transport.
            context = hades2_adapter_context(base / "adapter-data")
            adapter = Hades2Adapter(context=context, transport=FakeTransport())
            adapter.state["capabilities"] = dict(adapter.state.get("capabilities", {}), setFeature=True)
            transport_calls = []
            adapter.execute = lambda *args, **kwargs: transport_calls.append((args, kwargs)) or dict(adapter.state)
            old_preferences = dict(adapter.preferences)
            old_state_value = adapter.state["invincibility"]
            adapter.preference_store.save = lambda preferences: (_ for _ in ()).throw(PersistenceError("simulated"))
            try:
                adapter.set_desired("invincibility", True)
            except PersistenceError:
                pass
            else:
                raise AssertionError("set_desired hid a persistence failure")
            assert adapter.preferences == old_preferences
            assert adapter.state["invincibility"] == old_state_value
            assert transport_calls == []

            reply = JsonlRequestRouter(PersistenceFailAdapter(base)).handle(
                {"id": "p1", "command": "write", "params": {}}
            )
            assert reply["ok"] is False
            assert reply["error"]["code"] == "persistence_failed"
        finally:
            logging.disable(previous_logging)


def test_corrupt_quarantine_and_write_protection() -> None:
    class LiveTransport:
        pid = 7001
        last_duration = 0.01

        def alive(self):
            return True

        def execute(self, source):
            return json.dumps(
                {
                    "status": "ready",
                    "scene": "run",
                    "capabilities": {},
                    "desiredFeatures": {"invincibility": True},
                    "activeFeatures": {"invincibility": True},
                }
            )

        def detach(self):
            pass

        def close(self):
            pass

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    with tempfile.TemporaryDirectory(prefix="mgt-corrupt-quarantine-") as directory:
        base = Path(directory)
        previous_logging = logging.root.manager.disable
        logging.disable(logging.CRITICAL)
        try:
            desired_path = base / "desired-state.json"
            corrupt_bytes = b'{"invincibility": true, broken'
            desired_path.write_bytes(corrupt_bytes)
            store = Hades2PreferenceStore(desired_path)
            desired, initialized = store.load()
            assert initialized is False
            assert desired["invincibility"] is False
            assert not desired_path.exists()
            quarantined = list(base.glob("desired-state.json.corrupt-*"))
            assert len(quarantined) == 1
            assert quarantined[0].read_bytes() == corrupt_bytes

            replacement = store.defaults()
            replacement["invincibility"] = True
            store.save(replacement)
            assert json.loads(desired_path.read_text(encoding="utf-8"))["invincibility"] is True
            assert quarantined[0].read_bytes() == corrupt_bytes

            wrong_shape = base / "wrong-shape.json"
            wrong_shape.write_text("[1, 2, 3]", encoding="utf-8")
            _, initialized = Hades2PreferenceStore(wrong_shape).load()
            assert initialized is False
            assert not wrong_shape.exists()
            assert len(list(base.glob("wrong-shape.json.corrupt-*"))) == 1

            stuck = base / "stuck.json"
            stuck.write_text("{broken", encoding="utf-8")
            with patch.object(
                persistence.os, "replace", side_effect=OSError("rename denied")
            ):
                stuck_store = Hades2PreferenceStore(stuck)
                safe, initialized = stuck_store.load()
            assert initialized is False and safe["invincibility"] is False
            assert isinstance(stuck_store.write_blocked_error, PersistenceError)
            assert stuck.read_text(encoding="utf-8") == "{broken"
            assert list(base.glob("stuck.json.corrupt-*")) == []
            try:
                stuck_store.save(dict(safe, invincibility=True))
            except PersistenceError:
                pass
            else:
                raise AssertionError("failed quarantine allowed the original file to be overwritten")
            assert stuck.read_text(encoding="utf-8") == "{broken"

            unreadable = base / "unreadable.json"
            unreadable.write_text(json.dumps({"invincibility": True}), encoding="utf-8")
            unreadable_bytes = unreadable.read_bytes()
            original_read_text = Path.read_text

            def failing_read_text(path, *args, **kwargs):
                if path == unreadable:
                    raise OSError("read denied")
                return original_read_text(path, *args, **kwargs)

            with patch.object(Path, "read_text", failing_read_text):
                unreadable_store = Hades2PreferenceStore(unreadable)
                safe, initialized = unreadable_store.load()
            assert initialized is False and safe["invincibility"] is False
            assert isinstance(unreadable_store.write_blocked_error, PersistenceError)
            try:
                unreadable_store.save(dict(safe, invincibility=True))
            except PersistenceError:
                pass
            else:
                raise AssertionError("read failure was treated as a writable missing preference file")
            assert unreadable.read_bytes() == unreadable_bytes

            vanished = base / "vanished.json"
            vanished.write_text(json.dumps({"invincibility": True}), encoding="utf-8")

            def vanished_read_text(path, *args, **kwargs):
                if path == vanished:
                    vanished.unlink(missing_ok=True)
                    raise FileNotFoundError("vanished")
                return original_read_text(path, *args, **kwargs)

            with patch.object(Path, "read_text", vanished_read_text):
                vanished_store = Hades2PreferenceStore(vanished)
                safe, initialized = vanished_store.load()
            assert initialized is False and safe["invincibility"] is False
            assert vanished_store.write_blocked_error is None
            vanished_store.save(dict(safe, invincibility=True))
            assert json.loads(vanished.read_text(encoding="utf-8"))["invincibility"] is True

            # Adapter integration: write-protected existing desired-state never adopts live Lua values.
            adapter_base = base / "blocked-adapter"
            context = hades2_adapter_context(adapter_base)
            context.data_dir.mkdir(parents=True)
            blocked_path = context.data_dir / "desired-state.json"
            blocked_path.write_text("{broken", encoding="utf-8")
            blocked_bytes = blocked_path.read_bytes()

            with patch.object(
                persistence.os, "replace", side_effect=OSError("rename denied")
            ):
                blocked_adapter = Hades2Adapter(context=context, transport=LiveTransport())
            assert blocked_adapter.preference_write_blocked is True
            assert blocked_adapter.preference_initialized is False
            blocked_adapter.execute("status", {})
            assert blocked_adapter.preference_initialized is False
            assert blocked_adapter.preferences["invincibility"] is False
            assert blocked_path.read_bytes() == blocked_bytes

            # Profile discovery & direct-load quarantine.
            profiles = Hades2ProfileService(base / "profiles")
            good = store.defaults()
            good["infiniteMoney"] = True
            profiles.save("healthy", good, {"invincibility": 1})

            bad_json = profiles.root / "bad-json.json"
            bad_json.write_text("{broken", encoding="utf-8")
            bad_envelope = profiles.root / "bad-envelope.json"
            bad_envelope.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "name": "broken",
                        "updatedAt": "2026-09-18T00:00:00+0000",
                        "desired": "not-an-object",
                    }
                ),
                encoding="utf-8",
            )

            rows = profiles.list()
            assert [row["name"] for row in rows] == ["healthy"]
            assert not bad_json.exists() and not bad_envelope.exists()
            assert len(list(profiles.root.glob("bad-json.json.corrupt-*"))) == 1
            assert len(list(profiles.root.glob("bad-envelope.json.corrupt-*"))) == 1

            direct_path = profiles.path("direct-corrupt")
            direct_path.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "name": "direct-corrupt",
                        "updatedAt": "2026-09-18T00:00:00+0000",
                        "desired": None,
                    }
                ),
                encoding="utf-8",
            )
            try:
                profiles.load("direct-corrupt")
            except ValueError as error:
                assert "损坏" in str(error)
            else:
                raise AssertionError("corrupt profile load unexpectedly succeeded")
            assert not direct_path.exists()
            assert len(list(profiles.root.glob(direct_path.name + ".corrupt-*"))) == 1
        finally:
            logging.disable(previous_logging)


def test_profile_envelope_and_shortcut_schema() -> None:
    def chord(code: int, modifiers: int, label: str) -> dict[str, object]:
        return {"keyCode": code, "modifiers": modifiers, "keyLabel": label}

    assert PROFILE_SCHEMA_VERSION == 7
    valid = {
        "invincibility": chord(18, 6144, "1"),
        "infiniteHealth": chord(19, 6144, "2"),
        "infiniteMoney": chord(5, 6144, "G"),
    }
    assert _normalize_shortcuts({"gardenQoL": chord(5, 6144, "G"), "damageEnabled": chord(26, 6144, "7"), **valid}) == valid

    # Backend persistence must not mirror Swift's action enum.
    assert "_SHORTCUT_ACTIONS = (" not in (ROOT / "Modules/hades2/backend/profile_service.py").read_text(encoding="utf-8")

    with tempfile.TemporaryDirectory(prefix="mgt-profile-envelope-") as directory:
        base = Path(directory)
        service = Hades2ProfileService(base / "profiles")
        desired = {"invincibility": False}
        normalized_desired = Hades2PreferenceStore.normalize(desired)

        service.save("stable", desired, {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}})
        stable_path = service.path("stable")
        stable_doc = json.loads(stable_path.read_text(encoding="utf-8"))
        assert set(stable_doc) == {"schemaVersion", "desiredSchemaVersion", "name", "updatedAt", "desired", "shortcuts"}
        assert stable_doc["schemaVersion"] == PROFILE_SCHEMA_VERSION
        assert stable_doc["desiredSchemaVersion"] == DESIRED_STATE_SCHEMA_VERSION
        assert service.load("stable")["desired"] == normalized_desired

        legacy_path = service.path("legacy")
        legacy_bytes = json.dumps(
            {"name": "legacy", "updatedAt": "", "desired": desired, "legacyMetadata": {"source": "old"}}
        ).encode("utf-8")
        legacy_path.write_bytes(legacy_bytes)
        assert all(row["name"] != "legacy" for row in service.list())
        try:
            service.load("legacy")
        except UnsupportedSchemaVersionError:
            pass
        else:
            raise AssertionError("legacy Profile was accepted")
        assert legacy_path.read_bytes() == legacy_bytes

        service.save("legacy", desired, {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}})
        assert service.load("legacy")["desired"] == normalized_desired
        assert json.loads(legacy_path.read_text(encoding="utf-8"))["schemaVersion"] == PROFILE_SCHEMA_VERSION

        previous_logging = logging.root.manager.disable
        logging.disable(logging.CRITICAL)
        try:
            unknown_path = service.path("unknown-field")
            unknown_path.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                        "name": "unknown-field",
                        "updatedAt": "2026-09-18T00:00:00+0000",
                        "desired": desired,
                        "surprise": True,
                    }
                ),
                encoding="utf-8",
            )
            assert all(row["name"] != "unknown-field" for row in service.list())
            assert not unknown_path.exists()
            assert len(list((base / "profiles").glob(unknown_path.name + ".corrupt-*"))) == 1

            bad_shortcuts_path = service.path("bad-shortcuts")
            bad_shortcuts_path.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                        "name": "bad-shortcuts",
                        "updatedAt": "2026-09-18T00:00:00+0000",
                        "desired": desired,
                        "shortcuts": ["invincibility"],
                    }
                ),
                encoding="utf-8",
            )
            try:
                service.load("bad-shortcuts")
            except ValueError:
                pass
            else:
                raise AssertionError("invalid shortcut container was accepted")
            assert not bad_shortcuts_path.exists()

            ghost_path = service.path("actual-name")
            ghost_path.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                        "name": "displayed-other-name",
                        "updatedAt": "2026-09-18T00:00:00+0000",
                        "desired": desired,
                    }
                ),
                encoding="utf-8",
            )
            assert all(row["name"] != "displayed-other-name" for row in service.list())
            assert not ghost_path.exists()

            missing_time_path = service.path("missing-time")
            missing_time_path.write_text(
                json.dumps(
                    {
                        "schemaVersion": PROFILE_SCHEMA_VERSION,
                        "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                        "name": "missing-time",
                        "desired": desired,
                    }
                ),
                encoding="utf-8",
            )
            assert all(row["name"] != "missing-time" for row in service.list())
            assert not missing_time_path.exists()
        finally:
            logging.disable(previous_logging)

        try:
            service.save("invalid-desired", [], {})
        except ValueError:
            pass
        else:
            raise AssertionError("non-object desired state was saved")
        assert not service.path("invalid-desired").exists()

        try:
            service.save("invalid-shortcuts", desired, "bad")
        except ValueError:
            pass
        else:
            raise AssertionError("non-object shortcuts were silently discarded")
        assert not service.path("invalid-shortcuts").exists()

        future_path = service.path("future")
        future_doc = {
            "schemaVersion": PROFILE_SCHEMA_VERSION + 1,
            "name": "future",
            "updatedAt": "2026-09-18T00:00:00+0000",
            "desired": desired,
        }
        future_path.write_text(json.dumps(future_doc, sort_keys=True), encoding="utf-8")
        try:
            service.delete("future")
        except UnsupportedSchemaVersionError:
            assert future_path.exists()
        else:
            raise AssertionError("name-based delete removed a newer profile")
        row = next(item for item in service.list() if item["name"] == "future")
        assert row["newerSchemaVersion"] == str(PROFILE_SCHEMA_VERSION + 1)
        assert all(item["name"] != "future" for item in service.manage_newer("delete", row["id"])["profiles"])
        assert not future_path.exists()

        service.save("chords", desired, valid)
        on_disk = json.loads(service.path("chords").read_text(encoding="utf-8"))
        assert on_disk["schemaVersion"] == PROFILE_SCHEMA_VERSION
        assert on_disk["desiredSchemaVersion"] == DESIRED_STATE_SCHEMA_VERSION
        assert on_disk["shortcuts"] == valid
        assert service.load("chords")["shortcuts"] == valid
        chords_row = next(item for item in service.list() if item["name"] == "chords")
        assert chords_row == {
            "id": service.path("chords").stem,
            "name": "chords",
            "updatedAt": on_disk["updatedAt"],
            "shortcuts": valid,
        }

        no_shortcuts_path = service.path("no-shortcuts")
        no_shortcuts_path.write_text(
            json.dumps(
                {
                    "schemaVersion": PROFILE_SCHEMA_VERSION,
                    "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                    "name": "no-shortcuts",
                    "updatedAt": "2026-09-18T00:00:00+0000",
                    "desired": desired,
                }
            ),
            encoding="utf-8",
        )
        assert service.load("no-shortcuts")["shortcuts"] == {}


def test_hades2_management_views_contract() -> None:
    # Hades2ManagementViews Profile manager binds TrainerProfileManagerView and shortcut warnings.
    hades2 = (ROOT / "Modules/hades2/frontend/Views/Hades2ManagementViews.swift").read_text(encoding="utf-8")
    adapter_slice = hades2[hades2.index("struct Hades2ProfileManagerView") : hades2.index("struct Hades2DiagnosticsView")]
    assert "TrainerProfileManagerView(" in adapter_slice
    assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
    workbench = (ROOT / "Modules/hades2/frontend/Hades2View.swift").read_text(encoding="utf-8")
    sheet = workbench[workbench.index(".sheet(isPresented: $profiles") : workbench.index(".sheet(isPresented: $model.diagnostics")]
    for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile", "model.manageNewerProfile"):
        assert command in sheet
    assert "enabled: { model.canUseLocalManagement }" in sheet
    assert "loadEnabled: { model.canEditDesired }" in sheet
    assert "entries: section.entries" in adapter_slice
    assert "activity.error.map" in adapter_slice
    assert "section.warning.map" in adapter_slice
    assert ".onDisappear { section.clearWarning() }" in adapter_slice


if __name__ == "__main__":
    test_store_durability_inspection_and_unicode_profiles()
    test_adapter_persistence_failure_and_router_code()
    test_corrupt_quarantine_and_write_protection()
    test_profile_envelope_and_shortcut_schema()
    test_hades2_management_views_contract()
    print("hades2_persistence_and_profiles_ok")
