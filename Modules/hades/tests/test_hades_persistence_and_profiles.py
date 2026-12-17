"""Hades I preference/profile atomic persistence, error keys, D4 shortcuts, Unicode stores, and Swift UI adapter."""

from base64 import b64decode
import io
import json
import logging
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core.adapter import AdapterError, GameAdapterContext  # noqa: E402
from core.persistence import normalize_shortcut_map  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from games.hades.adapter import HadesAdapter  # noqa: E402
from games.hades.preferences import HadesPreferenceStore  # noqa: E402
from games.hades.profiles import HadesProfileStore  # noqa: E402
from games.hades.schema import DEFAULT_FEATURES, DEFAULT_PREFERENCES, PREFERENCE_SCHEMA_VERSION  # noqa: E402
from persistence_test_helpers import assert_store_durability, assert_store_inspection_safety  # noqa: E402


def _chord(code: int, label: str, modifiers: int = 6144) -> dict:
    return {"keyCode": code, "modifiers": modifiers, "keyLabel": label}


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


with tempfile.TemporaryDirectory(prefix="mgt-hades-persistence-") as directory:
    root = Path(directory)
    prefs = HadesPreferenceStore(root / "hades/preferences.json")
    profiles = HadesProfileStore(root / "hades/profiles")
    desired = {**DEFAULT_PREFERENCES, "invincibility": True}
    desired_off = {**desired, "invincibility": False}

    previous_logging = logging.root.manager.disable
    logging.disable(logging.CRITICAL)
    try:
        assert_store_durability(
            (
                (prefs.path, prefs.save, prefs.load, desired, desired_off, AdapterError, "preferences_failed"),
                (
                    profiles.path("战斗"),
                    lambda value: profiles.save("战斗", value),
                    lambda: profiles.load("战斗"),
                    desired,
                    desired_off,
                    AdapterError,
                    "profile_write_failed",
                ),
            )
        )

        # Preserve exact Hades I compact JSON serializer formatting.
        pref_doc = json.loads(prefs.path.read_text(encoding="utf-8"))
        assert prefs.path.read_bytes() == json.dumps(pref_doc, allow_nan=False).encode("utf-8")
        prof_doc = json.loads(profiles.path("战斗").read_text(encoding="utf-8"))
        assert profiles.path("战斗").read_bytes() == json.dumps(
            prof_doc, ensure_ascii=False, allow_nan=False
        ).encode("utf-8")

        assert_store_inspection_safety(
            (
                (
                    prefs.path,
                    prefs.save,
                    desired,
                    AdapterError,
                    "preferences_failed",
                    "hades.error.preferencesReadFailed",
                    AdapterError,
                    (),
                ),
                (
                    profiles.path("战斗"),
                    lambda value: profiles.save("战斗", value),
                    desired,
                    AdapterError,
                    "profile_read_failed",
                    "hades.error.profileReadFailed",
                    AdapterError,
                    (),
                ),
            )
        )

        # Unreadable Profile stays intact and surfaces a read failure.
        path = profiles.path("战斗")
        before = path.read_bytes()
        failure = PermissionError("temporary read denial")
        real_read_text = Path.read_text

        def deny_read(selected, *args, **kwargs):
            if selected == path:
                raise failure
            return real_read_text(selected, *args, **kwargs)

        with patch.object(Path, "read_text", deny_read):
            try:
                profiles.load("战斗")
            except AdapterError as error:
                assert error.presentation == "hades.error.profileReadFailed"
                assert error.__cause__ is failure
            else:
                raise AssertionError("unreadable Hades Profile was loaded")
            with patch("core.persistence.logging.exception") as diagnostics:
                assert profiles.list() == []
            assert len(diagnostics.call_args_list) == 1
            assert diagnostics.call_args.args[0] == "Could not read profile %s; preserving file"
        assert path.read_bytes() == before
        assert not list(path.parent.glob(path.name + ".corrupt-*"))
    finally:
        logging.disable(previous_logging)

    # D4 parity in Hades I adapter: profiles store/replay optional shortcuts, legacy profiles stay empty.
    hades_data = root / "hades-data"
    hades_context = GameAdapterContext("hades", "Hades", 2, ROOT / "Modules/hades", {})
    hades_adapter = HadesAdapter(
        hades_context,
        runtime=_FakeHadesRuntime(),
        preferences=HadesPreferenceStore(hades_data / "preferences.json"),
        locate_process=lambda: (42, "/tmp/Hades/Game.macOS"),
    )
    shortcut_patch = {"_layoutVersion": 1, "invincibility": _chord(99, "F3", modifiers=(1 << 8) | (1 << 12))}
    hades_adapter.dispatch("set_feature", {"feature": "invincibility", "value": True}, "feat-on")
    saved_rows = hades_adapter.dispatch(
        "save_profile", {"name": "With Shortcuts", "shortcuts": shortcut_patch}, "save-shortcuts"
    )["profiles"]
    assert [row["name"] for row in saved_rows] == ["With Shortcuts"]
    assert hades_adapter.dispatch("load_profile", {"name": "With Shortcuts"}, "load-shortcuts")["shortcuts"] == shortcut_patch

    # A live replay that fails after the Profile is stored still returns its
    # shortcuts with the failure, keeps the stored intent and is not retried.
    class _FailingReplayRuntime(_FakeHadesRuntime):
        def command(self, command, params):
            self.calls.append((command, params))
            raise AdapterError("lua_error", "simulated replay failure")

    failing_runtime = _FailingReplayRuntime()
    failing_runtime.connected = True
    failing_preferences = HadesPreferenceStore(hades_data / "preferences.json")
    failing_preferences.save(dict(DEFAULT_PREFERENCES))
    failing_adapter = HadesAdapter(
        hades_context,
        runtime=failing_runtime,
        preferences=failing_preferences,
        locate_process=lambda: (42, "/tmp/Hades/Game.macOS"),
    )
    failing_adapter.connected = True
    failed = JsonlRequestRouter(failing_adapter, target_running_probe=lambda: False).handle(
        {"id": "load-live-fails", "command": "load_profile", "params": {"name": "With Shortcuts"}}
    )
    assert failed["ok"] is False and failed["error"]["code"] == "lua_error", failed
    assert failed["state"]["shortcuts"] == shortcut_patch, failed.get("state")
    assert [command for command, _params in failing_runtime.calls] == ["configure"]
    assert failing_preferences.load()["invincibility"] is True, "the stored Profile intent was rolled back"

    try:
        hades_adapter.dispatch("save_profile", {"name": "Bad Shortcuts", "shortcuts": ["not-a-dict"]}, "bad-shortcuts")
    except AdapterError as error:
        assert error.code == "invalid_value"
    else:
        raise AssertionError("invalid Hades I shortcuts payload was accepted")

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
    assert hades_adapter.dispatch("load_profile", {"name": "Legacy No Shortcuts"}, "load-legacy")["shortcuts"] == {}
    assert normalize_shortcut_map({"bad key": _chord(18, "1")}) == {}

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

    # Canonically equivalent Unicode names + newer-schema management on HadesProfileStore.
    unicode_store = HadesProfileStore(root / "unicode-profiles")
    names = ["Caf\u00e9", "Cafe\u0301"]
    for index, name in enumerate(names):
        unicode_store.save(name, {**DEFAULT_PREFERENCES, "invincibility": bool(index)})
    originals = {name: unicode_store.path(name).read_bytes() for name in names}
    rows = unicode_store.list()
    assert {row["name"] for row in rows} == set(names) and len({row["id"] for row in rows}) == 2
    assert HadesProfileStore(unicode_store.root).list() == rows
    for index, name in enumerate(names):
        assert unicode_store.load(name)["invincibility"] is bool(index)
    unicode_store.delete(names[0])
    remaining = unicode_store.list()
    assert len(remaining) == 1 and unicode_store.path(names[1]).read_bytes() == originals[names[1]]
    assert not unicode_store.path(names[0]).exists()
    unicode_store.delete(names[1])
    assert unicode_store.list() == []

    version = PREFERENCE_SCHEMA_VERSION + 1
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
    except AdapterError:
        pass
    else:
        raise AssertionError("newer Hades Profile format was loaded")
    unicode_store.manage_newer("delete", row["id"])
    assert not source.exists()

# HadesManagement Profile manager uses Core's TrainerProfileManagerView directly.
mg_source = (ROOT / "Modules/hades/frontend/HadesManagement.swift").read_text(encoding="utf-8")
adapter_slice = mg_source[mg_source.index("struct HadesProfileManagerView") : mg_source.index("struct HadesDiagnosticsView")]
assert "TrainerProfileManagerView(" in adapter_slice
assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
workbench = (ROOT / "Modules/hades/frontend/HadesTrainerView.swift").read_text(encoding="utf-8")
profile_sheet = workbench[workbench.index(".sheet(isPresented: $profiles") : workbench.index(".sheet(isPresented: $model.diagnostics")]
for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile", "model.manageNewerProfile"):
    assert command in profile_sheet
assert "enabled: { model.canUseBackend && model.canAcceptRuntimeAction }" in profile_sheet
assert "observationIssue: model.observationIssue" in profile_sheet
assert "activity.error.map" in adapter_slice

print("hades_persistence_and_profiles_ok")
