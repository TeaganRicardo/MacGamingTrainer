"""Hades II preference/profile schema migrations, forward-version protection, and root-to-hades2 relocation."""

from __future__ import annotations

import json
import logging
import os
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from games.hades2.adapter import Hades2Adapter  # noqa: E402
from games.hades2.desired_reconciliation import DesiredReconciliationOutcome  # noqa: E402
from games.hades2.persistence import PersistenceError, UnsupportedSchemaVersionError  # noqa: E402
from games.hades2.preferences import (  # noqa: E402
    DESIRED_STATE_SCHEMA_VERSION,
    Hades2PreferenceStore,
    normalize_persisted_desired,
)
from games.hades2.profile_service import PROFILE_SCHEMA_VERSION, Hades2ProfileService  # noqa: E402
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context  # noqa: E402
from hades2_resident_session_fakes import FakeResidentSession  # noqa: E402


def test_preferences_normalization_and_profile_boundary() -> None:
    raw = {
        "statLocks": {
            "grasp": 30.0,
            "enemyHealth": 175.5,
            "dodge": 101,
            "unknown": 5,
            "crit": float("nan"),
        },
        "vitalLocks": {
            "health": {"current": 120, "max": 160, "ignored": 1},
            "mana": {"current": 0, "max": 90},
            "armor": {"current": 25, "max": 999},
            "broken-health": {"current": 1, "max": 1},
            "health-missing-max": {"current": 50},
        },
        "resourceLocks": {
            "Money": 999,
            "MetaCurrency": 12.0,
            "bad-string": "oops",
            "bad-float": 2.5,
            "bad-negative": -1,
            "bad-bool": True,
            "": 4,
        },
        "rerollsLock": 7.0,
        "elementLocks": {
            "Fire": 8,
            "Aether": 3.0,
            "Void": 2,
            "Water": "oops",
        },
        "nextRoomReward": "WeaponUpgrade",
    }
    normalized = Hades2PreferenceStore.normalize(raw)
    assert normalized["statLocks"] == {"grasp": 30, "enemyHealth": 175.5}
    assert normalized["vitalLocks"] == {
        "health": {"current": 120, "max": 160},
        "mana": {"current": 0, "max": 90},
        "armor": {"current": 25},
    }
    assert normalized["resourceLocks"] == {"Money": 999, "MetaCurrency": 12}
    assert normalized["rerollsLock"] == 7
    assert normalized["elementLocks"] == {"Fire": 8, "Aether": 3}
    assert "nextRoomReward" not in normalized and "nextRoomRewardToken" not in normalized

    partial_vitals = Hades2PreferenceStore.normalize(
        {
            "vitalLocks": {
                "health": {"current": 50},
                "mana": {"current": 10},
                "armor": {"current": 5},
            },
        }
    )
    assert partial_vitals["vitalLocks"] == {"armor": {"current": 5}}

    invalid = Hades2PreferenceStore.normalize(
        {
            "statLocks": {"grasp": 30.5, "enemyHealth": 9},
            "vitalLocks": {
                "health": {"current": 0, "max": 100},
                "mana": {"current": 20, "max": float("inf")},
                "armor": {"current": -1},
            },
            "resourceLocks": {"Money": 1000000},
            "rerollsLock": 2.9,
            "elementLocks": {"Earth": 1000000},
            "nextRoomReward": "x" * 129,
        }
    )
    assert invalid["statLocks"] == {}
    assert invalid["vitalLocks"] == {}
    assert invalid["resourceLocks"] == {}
    assert invalid["rerollsLock"] is None
    assert invalid["elementLocks"] == {}
    assert "nextRoomReward" not in invalid and "nextRoomRewardToken" not in invalid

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

    class OfflineTransport:
        pid = None
        last_duration = 0.0

        def alive(self):
            return False

        def detach(self):
            pass

        def close(self):
            pass

        def create_time_warp_controller(self, helper_path, image_names):
            return FakeTimeWarpController()

    class RecordingReconciler:
        def __init__(self):
            self.calls = []

        def reconcile(self, desired, observed, *, force_full=False):
            self.calls.append(
                (
                    json.loads(json.dumps(desired)),
                    json.loads(json.dumps(observed)),
                    force_full,
                )
            )
            return DesiredReconciliationOutcome(reply=None, confirmed=True, mismatches=())

    with tempfile.TemporaryDirectory(prefix="mgt-preference-schema-") as directory:
        base = Path(directory)
        path = base / "desired-state.json"
        path.write_text(
            json.dumps(
                {
                    "resourceLocks": {"Money": "oops"},
                    "elementLocks": {"Fire": "oops", "Bogus": 3},
                    "statLocks": {"grasp": 12.5, "unknown": 5},
                    "vitalLocks": {"health": "oops", "bogus": {"current": 1}},
                    "rerollsLock": 2.9,
                }
            ),
            encoding="utf-8",
        )
        loaded, initialized = Hades2PreferenceStore(path).load()
        assert initialized is True
        assert loaded["resourceLocks"] == {}
        assert loaded["elementLocks"] == {}
        assert loaded["statLocks"] == {}
        assert loaded["vitalLocks"] == {}
        assert loaded["rerollsLock"] is None

        # Malformed legacy desired-state never breaks reconnect replay.
        context = hades2_adapter_context(base / "adapter")
        context.data_dir.mkdir(parents=True)
        (context.data_dir / "desired-state.json").write_text(
            json.dumps(
                {
                    "gardenQoL": True,
                    "resourceLocks": {"Money": "oops"},
                    "elementLocks": {"Fire": "oops"},
                    "statLocks": {"grasp": 12.5},
                    "rerollsLock": 2.9,
                }
            ),
            encoding="utf-8",
        )
        adapter = Hades2Adapter(context=context, transport=FakeTransport())
        adapter.state.update(
            {
                "connected": True,
                "status": "ready",
                "capabilities": {"setFeature": True},
                "desiredFeatures": {},
                "stats": {},
                "resources": [],
                "elements": [],
                "healthLocked": False,
                "manaLocked": False,
                "armorLocked": False,
                "rerollsLocked": False,
                "nextRoomReward": None,
            }
        )
        recorder = RecordingReconciler()
        adapter.desired_reconciler = recorder
        adapter._replay_preferences(dict(adapter.state), force_full=True)
        assert len(recorder.calls) == 1
        canonical_desired, _, force_full = recorder.calls[0]
        assert force_full is True
        assert "gardenQoL" not in canonical_desired
        assert canonical_desired["resourceLocks"] == {}
        assert canonical_desired["elementLocks"] == {}
        assert canonical_desired["statLocks"] == {}
        assert canonical_desired["rerollsLock"] is None

        # ProfileService owns only the envelope; semantic desired validation stays single-sourced.
        profile_context = hades2_adapter_context(base / "profile-desired-boundary")
        profile_adapter = Hades2Adapter(context=profile_context, transport=OfflineTransport())
        profile_path = profile_adapter.profile_service.path("bad-desired")
        profile_path.write_text(
            json.dumps(
                {
                    "schemaVersion": PROFILE_SCHEMA_VERSION,
                    "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION,
                    "name": "bad-desired",
                    "updatedAt": "2026-09-18T00:00:00+0000",
                    "desired": {
                        "gardenQoL": True,
                        "resourceLocks": {"Money": "oops", "MetaCurrency": 12.0},
                        "elementLocks": {"Fire": "oops", "Water": 4.0},
                        "statLocks": {"grasp": 30.0, "enemyHealth": 9},
                    },
                }
            ),
            encoding="utf-8",
        )
        loaded_profile_state = profile_adapter.load_profile("bad-desired")
        assert loaded_profile_state["loadedProfile"] == "bad-desired"
        assert "gardenQoL" not in profile_adapter.preferences
        assert profile_adapter.preferences["resourceLocks"] == {"MetaCurrency": 12}
        assert profile_adapter.preferences["elementLocks"] == {"Water": 4}
        assert profile_adapter.preferences["statLocks"] == {"grasp": 30}
        persisted = json.loads((profile_context.data_dir / "desired-state.json").read_text(encoding="utf-8"))
        assert persisted["resourceLocks"] == {"MetaCurrency": 12}
        assert persisted["elementLocks"] == {"Water": 4}
        assert persisted["statLocks"] == {"grasp": 30}


def test_schema_versioning_and_namespace_migration() -> None:
    class FutureSchemaTransport:
        pid = 9001
        last_duration = 0.01

        def __init__(self):
            self.execute_calls = 0

        def alive(self):
            return True

        def execute(self, source):
            self.execute_calls += 1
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

    with tempfile.TemporaryDirectory(prefix="mgt-schema-version-") as directory:
        base = Path(directory)
        previous_logging = logging.root.manager.disable
        logging.disable(logging.CRITICAL)
        try:
            desired_path = base / "desired-state.json"
            legacy = Hades2PreferenceStore.defaults()
            legacy["godMode"] = True
            legacy["nextRoomReward"] = "RoomRewardMoney"
            legacy["boonRarity"]["allowLegendary"] = True
            legacy["boonRarity"]["allowDuo"] = True
            desired_path.write_text(json.dumps(legacy), encoding="utf-8")
            legacy_bytes = desired_path.read_bytes()

            store = Hades2PreferenceStore(desired_path)
            loaded, initialized = store.load()
            assert initialized is True
            assert loaded["invincibility"] is True
            assert "nextRoomReward" not in loaded and "nextRoomRewardToken" not in loaded
            assert loaded["boonRarity"]["forceLegendary"] is False
            assert loaded["boonRarity"]["forceDuo"] is False
            assert "boonChoiceEnabled" not in loaded and "boonChoiceCount" not in loaded
            assert desired_path.read_bytes() == legacy_bytes

            v2_path = base / "desired-v2.json"
            v2_doc = Hades2PreferenceStore.defaults()
            v2_doc["schemaVersion"] = 2
            v2_doc["boonRarity"] = {
                "target": "Epic",
                "multiplier": 100.0,
                "allowLegendary": True,
                "allowDuo": False,
            }
            v2_path.write_text(json.dumps(v2_doc), encoding="utf-8")
            v2_loaded, v2_initialized = Hades2PreferenceStore(v2_path).load()
            assert v2_initialized is True
            assert v2_loaded["boonRarity"]["forceLegendary"] is True
            assert v2_loaded["boonRarity"]["forceDuo"] is False
            assert "allowLegendary" not in v2_loaded["boonRarity"] and "allowDuo" not in v2_loaded["boonRarity"]

            store.save(loaded)
            upgraded = json.loads(desired_path.read_text(encoding="utf-8"))
            assert upgraded["schemaVersion"] == DESIRED_STATE_SCHEMA_VERSION
            assert upgraded["invincibility"] is True
            assert "godMode" not in upgraded
            assert "nextRoomReward" not in upgraded and "nextRoomRewardToken" not in upgraded

            future_path = base / "future-desired.json"
            future_doc = dict(legacy, schemaVersion=DESIRED_STATE_SCHEMA_VERSION + 1)
            future_path.write_text(json.dumps(future_doc, sort_keys=True), encoding="utf-8")
            future_bytes = future_path.read_bytes()
            future_store = Hades2PreferenceStore(future_path)
            safe, initialized = future_store.load()
            assert initialized is False and safe["invincibility"] is False
            assert future_store.unsupported_schema_version == DESIRED_STATE_SCHEMA_VERSION + 1
            assert future_path.read_bytes() == future_bytes
            assert list(base.glob("future-desired.json.corrupt-*")) == []
            try:
                future_store.save(dict(safe, invincibility=True))
            except UnsupportedSchemaVersionError as error:
                assert error.code == "unsupported_schema"
            else:
                raise AssertionError("newer desired-state schema was overwritten")
            assert future_path.read_bytes() == future_bytes

            adapter_base = base / "future-adapter"
            context = hades2_adapter_context(adapter_base)
            context.data_dir.mkdir(parents=True)
            adapter_desired = context.data_dir / "desired-state.json"
            adapter_desired.write_text(json.dumps(future_doc, sort_keys=True), encoding="utf-8")
            adapter_desired_bytes = adapter_desired.read_bytes()

            future_transport = FutureSchemaTransport()
            adapter = Hades2Adapter(context=context, transport=future_transport)
            assert adapter.preference_write_blocked is True
            assert adapter.preference_dirty is False
            state = adapter.execute("status", {})
            assert state["status"] == "ready"
            assert adapter.preference_initialized is False
            assert adapter_desired.read_bytes() == adapter_desired_bytes

            calls_before_teardown = future_transport.execute_calls
            try:
                adapter.execute("disable_all", {})
            except UnsupportedSchemaVersionError as error:
                assert error.code == "unsupported_schema"
            else:
                raise AssertionError("future desired-state teardown hid its durable-state error")
            assert future_transport.execute_calls == calls_before_teardown + 1
            assert adapter_desired.read_bytes() == adapter_desired_bytes

            invalid_path = base / "invalid-version.json"
            invalid_path.write_text(json.dumps(dict(legacy, schemaVersion="1")), encoding="utf-8")
            _, initialized = Hades2PreferenceStore(invalid_path).load()
            assert initialized is False
            assert not invalid_path.exists()
            assert len(list(base.glob("invalid-version.json.corrupt-*"))) == 1

            null_version_path = base / "null-version.json"
            null_version_path.write_text(json.dumps(dict(legacy, schemaVersion=None)), encoding="utf-8")
            _, initialized = Hades2PreferenceStore(null_version_path).load()
            assert initialized is False
            assert not null_version_path.exists()
            assert len(list(base.glob("null-version.json.corrupt-*"))) == 1

            profiles = Hades2ProfileService(base / "profiles")
            profiles.save("current", loaded, {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}})
            current_doc = json.loads(profiles.path("current").read_text(encoding="utf-8"))
            assert current_doc["schemaVersion"] == PROFILE_SCHEMA_VERSION
            assert current_doc["desiredSchemaVersion"] == DESIRED_STATE_SCHEMA_VERSION

            legacy_profile_path = profiles.path("legacy")
            legacy_profile_path.write_text(
                json.dumps({"name": "legacy", "updatedAt": "", "desired": legacy}), encoding="utf-8"
            )
            legacy_profile_bytes = legacy_profile_path.read_bytes()
            assert "legacy" not in [row["name"] for row in profiles.list()]
            try:
                profiles.load("legacy")
            except UnsupportedSchemaVersionError as error:
                assert error.code == "unsupported_schema"
            else:
                raise AssertionError("legacy Profile schema was accepted")
            assert legacy_profile_path.read_bytes() == legacy_profile_bytes

            profiles.save("legacy", loaded, {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}})
            assert json.loads(legacy_profile_path.read_text(encoding="utf-8"))["schemaVersion"] == PROFILE_SCHEMA_VERSION
            assert profiles.load("legacy")["desired"]["invincibility"] is True

            future_profile_path = profiles.path("future")
            future_profile = {
                "schemaVersion": PROFILE_SCHEMA_VERSION + 1,
                "name": "future",
                "updatedAt": "2026-09-18T00:00:00+0000",
                "desired": {"invincibility": True},
            }
            future_profile_path.write_text(json.dumps(future_profile, sort_keys=True), encoding="utf-8")
            future_profile_bytes = future_profile_path.read_bytes()
            assert next(row for row in profiles.list() if row["name"] == "future")["newerSchemaVersion"]
            for op in (
                lambda: profiles.load("future"),
                lambda: profiles.save("future", loaded, {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}}),
                lambda: profiles.delete("future"),
            ):
                try:
                    op()
                except UnsupportedSchemaVersionError as error:
                    assert error.code == "unsupported_schema"
                else:
                    raise AssertionError("future Profile schema was accepted, overwritten, or deleted")
                assert future_profile_path.read_bytes() == future_profile_bytes
            deleted = profiles.manage_newer("delete", future_profile_path.stem)
            assert not future_profile_path.exists() and all(row["name"] != "future" for row in deleted["profiles"])

            invalid_profile_path = profiles.root / "invalid-schema.json"
            invalid_profile_path.write_text(
                json.dumps({"schemaVersion": True, "name": "invalid", "desired": {}}), encoding="utf-8"
            )
            profiles.list()
            assert not invalid_profile_path.exists()
            assert len(list(profiles.root.glob("invalid-schema.json.corrupt-*"))) == 1

            null_profile_path = profiles.root / "null-schema.json"
            null_profile_path.write_text(
                json.dumps({"schemaVersion": None, "name": "null-schema", "desired": {}}), encoding="utf-8"
            )
            profiles.list()
            assert not null_profile_path.exists()
            assert len(list(profiles.root.glob("null-schema.json.corrupt-*"))) == 1

            # WP4.2 root-to-hades2/ migration.
            mig_context = hades2_adapter_context(base / "root-migration")
            legacy_root = mig_context.data_dir.parent
            legacy_root.mkdir(parents=True, exist_ok=True)
            legacy_desired = dict(loaded, invincibility=True)
            (legacy_root / "desired-state.json").write_text(json.dumps(legacy_desired), encoding="utf-8")
            legacy_profiles = Hades2ProfileService(legacy_root / "profiles")
            legacy_profiles.save(
                "migrated-preset",
                legacy_desired,
                {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}},
            )
            old_root_profile = legacy_profiles.path("old-root-v1")
            old_root_profile.write_text(
                json.dumps({"schemaVersion": 1, "name": "old-root-v1", "desired": {}}), encoding="utf-8"
            )
            future_root_profile = legacy_profiles.path("future-root")
            future_root_profile.write_text(
                json.dumps({"schemaVersion": PROFILE_SCHEMA_VERSION + 1, "name": "future-root", "desired": {}}),
                encoding="utf-8",
            )
            (legacy_root / "backups/sig-1").mkdir(parents=True)
            (legacy_root / "backups/sig-1/manifest.json").write_text('{"status":"prepared"}\n', encoding="utf-8")
            (legacy_root / "diagnostics").mkdir(parents=True)
            (legacy_root / "diagnostics/report.json").write_text('{"ok":true}\n', encoding="utf-8")

            mig_adapter = Hades2Adapter(context=mig_context, transport=FutureSchemaTransport())
            assert mig_adapter.preferences["invincibility"] is True
            legacy_marker = legacy_root / "desired-state.json"
            marker_bytes = legacy_marker.read_bytes()
            assert json.loads(marker_bytes)["relocatedTo"] == "hades2/desired-state.json"
            old_path_store = Hades2PreferenceStore(legacy_marker)
            _, initialized = old_path_store.load()
            assert initialized is False and old_path_store.write_blocked_error is not None
            try:
                old_path_store.save(dict(loaded, invincibility=False))
            except UnsupportedSchemaVersionError:
                pass
            else:
                raise AssertionError("a pre-namespace writer can create a second desired-state history")
            assert legacy_marker.read_bytes() == marker_bytes
            assert (mig_context.data_dir / "desired-state.json").is_file()
            assert not (legacy_root / "profiles").exists()
            assert [row["name"] for row in mig_adapter.profile_service.list()] == ["future-root", "migrated-preset"]
            assert (mig_context.data_dir / "backups/sig-1/manifest.json").is_file()
            assert (mig_context.data_dir / "diagnostics/report.json").is_file()
            for refused_name in ("old-root-v1", "future-root"):
                try:
                    mig_adapter.profile_service.load(refused_name)
                except UnsupportedSchemaVersionError as error:
                    assert error.code == "unsupported_schema"
                else:
                    raise AssertionError(f"migrated unsupported profile {refused_name} was accepted")

            (legacy_root / "desired-state.json").write_text(
                json.dumps(dict(loaded, invincibility=False)), encoding="utf-8"
            )
            mig_adapter_reload = Hades2Adapter(context=mig_context, transport=FutureSchemaTransport())
            assert mig_adapter_reload.preferences["invincibility"] is True
            retained = list((mig_context.data_dir / "legacy-desired-state").glob("*.json"))
            assert len(retained) == 1 and json.loads(retained[0].read_text())["invincibility"] is False
            assert json.loads(legacy_marker.read_text())["relocatedTo"] == "hades2/desired-state.json"

            interrupted_context = hades2_adapter_context(base / "migration-interrupted")
            interrupted_source = interrupted_context.data_dir.parent / "desired-state.json"
            interrupted_source.parent.mkdir(parents=True)
            interrupted_bytes = (json.dumps(dict(loaded, invincibility=True)) + "\r\n").encode("utf-8")
            interrupted_source.write_bytes(interrupted_bytes)
            interrupted_target = interrupted_context.data_dir / "desired-state.json"
            pending = interrupted_context.data_dir / ".legacy-desired-state.json"
            original_replace = os.replace

            def interrupt_final_move(src, dst):
                if Path(src) == pending and Path(dst) == interrupted_target:
                    raise OSError("synthetic interruption before final move")
                return original_replace(src, dst)

            with patch("games.hades2.persistence.os.replace", side_effect=interrupt_final_move):
                interrupted_adapter = Hades2Adapter(context=interrupted_context, transport=FutureSchemaTransport())
            assert pending.read_bytes() == interrupted_bytes and not interrupted_target.exists()
            try:
                interrupted_adapter.set_desired("invincibility", False)
            except PersistenceError:
                pass
            else:
                raise AssertionError("interrupted namespace transition left a writable defaults store")
            resumed_adapter = Hades2Adapter(context=interrupted_context, transport=FutureSchemaTransport())
            assert resumed_adapter.preferences["invincibility"] is True
            assert interrupted_target.read_bytes() == interrupted_bytes and not pending.exists()

            fresh_context = hades2_adapter_context(base / "fresh-namespace")
            fresh_source = fresh_context.data_dir.parent / "desired-state.json"
            fresh_target = fresh_context.data_dir / "desired-state.json"
            fresh_adapter = Hades2Adapter(context=fresh_context, transport=FutureSchemaTransport())
            assert fresh_adapter.preference_initialized is False and not fresh_target.exists()
            fresh_again = Hades2Adapter(context=fresh_context, transport=FutureSchemaTransport())
            assert fresh_again.preference_initialized is False and not fresh_again.preference_write_blocked
            fresh_again.set_desired("invincibility", True)
            assert fresh_target.is_file()
            downgraded_store = Hades2PreferenceStore(fresh_source)
            defaults, initialized = downgraded_store.load()
            assert initialized is False
            try:
                downgraded_store.save(defaults)
            except UnsupportedSchemaVersionError:
                pass
            else:
                raise AssertionError("first namespaced write left the legacy path writable")
            assert Hades2PreferenceStore(fresh_target).load()[0]["invincibility"] is True

            # #821: OSError / PermissionError during legacy migration leaves files in place.
            fail_context = hades2_adapter_context(base / "migration-failure")
            fail_legacy_root = fail_context.data_dir.parent
            fail_legacy_root.mkdir(parents=True, exist_ok=True)
            fail_desired = fail_legacy_root / "desired-state.json"
            fail_desired.write_text(json.dumps(dict(loaded, invincibility=True)), encoding="utf-8")
            fail_desired_bytes = fail_desired.read_bytes()
            fail_legacy_profiles = Hades2ProfileService(fail_legacy_root / "profiles")
            fail_legacy_profiles.save(
                "blocked-preset",
                legacy_desired,
                {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}},
            )
            fail_profile_path = fail_legacy_profiles.path("blocked-preset")
            fail_profile_bytes = fail_profile_path.read_bytes()

            captured_warnings = []

            class _CaptureWarningHandler(logging.Handler):
                def emit(self, record):
                    if record.levelno >= logging.WARNING:
                        captured_warnings.append(record.getMessage())

            handler = _CaptureWarningHandler()
            root_logger = logging.getLogger()
            root_logger.addHandler(handler)
            logging.disable(logging.NOTSET)
            try:
                real_replace = os.replace

                def deny_legacy_replace(src, dst):
                    if str(fail_legacy_root) in str(src):
                        raise PermissionError(13, "Permission denied", str(src))
                    return real_replace(src, dst)

                with patch("games.hades2.persistence.os.replace", side_effect=deny_legacy_replace):
                    fail_adapter = Hades2Adapter(context=fail_context, transport=FutureSchemaTransport())
            finally:
                logging.disable(logging.CRITICAL)
                root_logger.removeHandler(handler)

            assert len(captured_warnings) == 1, captured_warnings
            assert fail_desired.read_bytes() == fail_desired_bytes
            assert fail_profile_path.read_bytes() == fail_profile_bytes
            assert not (fail_context.data_dir / "desired-state.json").exists()
            assert not (fail_context.data_dir / "profiles" / "blocked-preset.json").exists()
            assert fail_adapter.state["warnings"] == ["hades2.warning.dataMigrationFailed"]
            with (
                patch("games.hades2.adapter.locate_target", return_value=None),
                patch(
                    "games.hades2.preparation.compatibility",
                    return_value={
                        "compatible": True,
                        "version": "143476",
                        "steam_build": "25481925",
                        "warnings": ["hades2.warning.dataMigrationFailed"],
                    },
                ),
            ):
                scanned = fail_adapter.scan()
            assert scanned["warnings"] == ["hades2.warning.dataMigrationFailed"]

            before_preferences = dict(fail_adapter.preferences)
            try:
                fail_adapter.set_desired("invincibility", not before_preferences["invincibility"])
            except PersistenceError as error:
                assert "could not be migrated" in error.diagnostic
            else:
                raise AssertionError("desired-state edit succeeded while its legacy migration was incomplete")
            assert fail_desired.read_bytes() == fail_desired_bytes
            assert not (fail_context.data_dir / "desired-state.json").exists()
            assert fail_adapter.preferences == before_preferences

            if os.geteuid() != 0:
                ro_context = hades2_adapter_context(base / "migration-readonly")
                ro_legacy_root = ro_context.data_dir.parent
                (ro_context.data_dir / "profiles").mkdir(parents=True, exist_ok=True)
                ro_profiles = Hades2ProfileService(ro_legacy_root / "profiles")
                ro_profiles.save(
                    "ro-preset",
                    legacy_desired,
                    {"invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}},
                )
                ro_profile_path = ro_profiles.path("ro-preset")
                ro_dir = ro_legacy_root / "profiles"
                os.chmod(ro_dir, 0o555)
                try:
                    ro_adapter = Hades2Adapter(context=ro_context, transport=FutureSchemaTransport())
                finally:
                    os.chmod(ro_dir, 0o755)
                assert ro_profile_path.is_file()
                assert not (ro_context.data_dir / "profiles" / "ro-preset.json").exists()
                assert ro_adapter.state["warnings"] == ["hades2.warning.dataMigrationFailed"]
        finally:
            logging.disable(previous_logging)


def test_currency_preference_migration() -> None:
    old = normalize_persisted_desired(
        {
            "gardenQoL": True,
            "infiniteMoney": True,
            "infiniteRerolls": True,
            "resourceLocks": {"Money": 25},
            "rerollsLock": 3,
        },
        9,
    )
    assert "gardenQoL" not in old
    assert not old["infiniteMoney"] and not old["infiniteRerolls"]
    assert old["resourceLocks"] == {"Money": 25} and old["rerollsLock"] == 3

    current = Hades2PreferenceStore.normalize(
        {
            "infiniteMoney": True,
            "infiniteRerolls": True,
            "resourceLocks": {"Money": 25, "Ore": 7},
            "rerollsLock": 3,
        }
    )
    assert current["resourceLocks"] == {"Ore": 7} and current["rerollsLock"] is None

    with tempfile.TemporaryDirectory(prefix="mgt-currency-preferences-") as temporary:
        context = hades2_adapter_context(temporary)
        session = FakeResidentSession()
        session.detach()
        adapter = Hades2Adapter(context=context, resident_session=session, time_warp_controller=FakeTimeWarpController())
        adapter.preferences["resourceLocks"] = {"Money": 25, "Ore": 7}
        adapter.preferences["rerollsLock"] = 3
        adapter.dispatch("set_desired", {"feature": "infiniteMoney", "value": True}, "gold-mode")
        adapter.dispatch("set_desired", {"feature": "infiniteRerolls", "value": True}, "reroll-mode")
        assert adapter.preferences["resourceLocks"] == {"Ore": 7}
        assert adapter.preferences["rerollsLock"] is None
        reopened = Hades2Adapter(context=context, resident_session=session, time_warp_controller=FakeTimeWarpController())
        assert reopened.preferences["infiniteMoney"] and reopened.preferences["infiniteRerolls"]
        assert reopened.preferences["resourceLocks"] == {"Ore": 7}
        assert reopened.preferences["rerollsLock"] is None
        assert session.calls == [], "detached preferences must not execute a game mutation"

        service = Hades2ProfileService(Path(temporary) / "profiles")
        custom_chord = {"keyCode": 5, "modifiers": 6144, "keyLabel": "G"}
        service.save("currency", current, {"_layoutVersion": 1, "infiniteHealth": custom_chord, "gardenQoL": custom_chord})
        loaded = service.load("currency")
        assert loaded["desired"]["infiniteMoney"] and loaded["desired"]["infiniteRerolls"]
        assert loaded["shortcuts"] == {"_layoutVersion": 1, "infiniteHealth": custom_chord}
        serialized = json.loads(service.path("currency").read_text())
        assert "gardenQoL" not in serialized["desired"] and "gardenQoL" not in serialized["shortcuts"]
        assert "mature_garden" not in serialized["desired"], "garden mutation must not become replayable intent"


if __name__ == "__main__":
    test_preferences_normalization_and_profile_boundary()
    test_schema_versioning_and_namespace_migration()
    test_currency_preference_migration()
    print("hades2_schema_migrations_ok")
