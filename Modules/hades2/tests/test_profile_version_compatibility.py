from base64 import b64decode
import fcntl
import json
import os
import logging
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.protocol import JsonlRequestRouter
from games.hades2.persistence import UnsupportedSchemaVersionError
from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION, Hades2PreferenceStore
from games.hades2.profile_service import (
    PROFILE_COMPATIBILITY_FLOOR,
    PROFILE_SCHEMA_VERSION,
    Hades2ProfileService,
)

FIXTURES = Path(__file__).resolve().parent / "fixtures/profiles"
assert PROFILE_SCHEMA_VERSION == 7
assert PROFILE_COMPATIBILITY_FLOOR == 3
assert DESIRED_STATE_SCHEMA_VERSION == 14

fixture_paths = sorted(FIXTURES.glob("profile-v*.json"))
fixture_versions = {
    json.loads(path.read_text(encoding="utf-8"))["schemaVersion"]
    for path in fixture_paths
}
assert set(range(PROFILE_COMPATIBILITY_FLOOR, PROFILE_SCHEMA_VERSION)) <= fixture_versions, (
    "every historical Profile version must retain a compatibility fixture before the schema can advance"
)


def canonical_desired(raw, schema_version, root):
    path = root / f"desired-v{schema_version}.json"
    document = dict(raw)
    document["schemaVersion"] = schema_version
    path.write_text(json.dumps(document, ensure_ascii=False), encoding="utf-8")
    loaded, initialized = Hades2PreferenceStore(path).load()
    assert initialized is True
    return loaded


base = Path(tempfile.mkdtemp(prefix="mgt-profile-version-compat-"))
service = Hades2ProfileService(base / "profiles")

loaded_by_name = {}
for fixture_path in fixture_paths:
    payload = json.loads(fixture_path.read_text(encoding="utf-8"))
    path = service.path(payload["name"])
    original_bytes = fixture_path.read_bytes()
    path.write_bytes(original_bytes)

    loaded = service.load(payload["name"])
    loaded_by_name[payload["name"]] = loaded
    assert path.read_bytes() == original_bytes, "historical Profile load must be non-destructive"

    if payload["schemaVersion"] == 3:
        source_desired_schema = 3
    elif payload["schemaVersion"] == 4:
        source_desired_schema = 4 if "nextRoomRewardToken" in payload["desired"] else 3
    elif payload["schemaVersion"] in (5, 6):
        source_desired_schema = payload["desiredSchemaVersion"]
    else:
        raise AssertionError(f"unexpected historical fixture version: {payload['schemaVersion']}")

    expected = canonical_desired(payload["desired"], source_desired_schema, base)
    assert loaded["desired"] == expected, (
        f"{fixture_path.name}: Profile desired migration diverged from desired-state migration"
    )

rows = {row["name"]: row for row in service.list()}
assert {
    "release-0.1-v3",
    "profile-v4-desired-v3",
    "profile-v4-desired-v4",
    "profile-v5-desired-v4",
    "profile-v6-desired-v13",
} <= set(rows)

v3_shortcuts = loaded_by_name["release-0.1-v3"]["shortcuts"]
assert v3_shortcuts["invincibility"] == {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}
assert v3_shortcuts["infiniteHealth"] == {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"}
assert v3_shortcuts["disableAll"] == {"keyCode": 29, "modifiers": 6144, "keyLabel": "0"}

for profile_name in ("profile-v4-desired-v3", "profile-v4-desired-v4", "profile-v5-desired-v4"):
    desired = loaded_by_name[profile_name]["desired"]
    assert "nextRoomReward" not in desired
    assert "nextRoomRewardToken" not in desired
    assert "nextOccurrenceTarget" not in desired
    assert "nextOccurrenceToken" not in desired
assert loaded_by_name["profile-v5-desired-v4"]["desired"]["invincibility"] is True
assert "godMode" not in loaded_by_name["profile-v5-desired-v4"]["desired"]
assert loaded_by_name["profile-v5-desired-v4"]["shortcuts"]["invincibility"]["keyLabel"] == "X"
assert "godMode" not in loaded_by_name["profile-v5-desired-v4"]["shortcuts"]
assert loaded_by_name["profile-v6-desired-v13"]["shortcuts"]["applyWorldExit"] == {
    "keyCode": 13,
    "modifiers": 6144,
    "keyLabel": "W",
}
assert "applyNextRoomReward" not in loaded_by_name["profile-v6-desired-v13"]["shortcuts"]

v3_desired = loaded_by_name["release-0.1-v3"]["desired"]
assert v3_desired["damageMultiplier"] == 2.0
assert "damageEnabled" not in v3_desired
assert "damageEnabled" not in v3_shortcuts
assert "gardenQoL" not in v3_desired

service.save("current-v7", {"invincibility": True}, {})
current_path = service.path("current-v7")
current_doc = json.loads(current_path.read_text(encoding="utf-8"))
assert current_doc["schemaVersion"] == PROFILE_SCHEMA_VERSION
assert current_doc["desiredSchemaVersion"] == DESIRED_STATE_SCHEMA_VERSION
assert set(current_doc) == {
    "schemaVersion", "desiredSchemaVersion", "name", "updatedAt", "desired", "shortcuts"
}
assert service.load("current-v7")["desired"] == canonical_desired(
    current_doc["desired"], DESIRED_STATE_SCHEMA_VERSION, base
)

embedded_old = service.path("embedded-old")
embedded_old.write_text(json.dumps({
    "schemaVersion": PROFILE_SCHEMA_VERSION,
    "desiredSchemaVersion": 3,
    "name": "embedded-old",
    "updatedAt": "2026-09-23T00:00:00+0000",
    "desired": {"godMode": True, "nextRoomReward": "RoomMoneyDrop"},
}), encoding="utf-8")
assert service.load("embedded-old")["desired"] == canonical_desired(
    {"godMode": True, "nextRoomReward": "RoomMoneyDrop"}, 3, base
)

future_desired_path = service.path("future-desired")
future_desired_doc = {
    "schemaVersion": PROFILE_SCHEMA_VERSION,
    "desiredSchemaVersion": DESIRED_STATE_SCHEMA_VERSION + 1,
    "name": "future-desired",
    "updatedAt": "2026-09-23T00:00:00+0000",
    "desired": {"future": True},
}
future_desired_bytes = json.dumps(future_desired_doc, sort_keys=True).encode("utf-8")
future_desired_path.write_bytes(future_desired_bytes)
try:
    service.load("future-desired")
except UnsupportedSchemaVersionError as error:
    assert error.kind == "Profile desired-state"
else:
    raise AssertionError("future embedded desired schema was accepted")
assert future_desired_path.read_bytes() == future_desired_bytes
try:
    service.save("future-desired", {"invincibility": False}, {})
except UnsupportedSchemaVersionError as error:
    assert error.kind == "Profile desired-state"
else:
    raise AssertionError("future embedded desired schema was overwritten by save")
assert future_desired_path.read_bytes() == future_desired_bytes
assert not list((base / "profiles").glob(future_desired_path.name + ".corrupt-*"))

# An older supported outer envelope can still carry a future nested payload.
# Listing/loading it and attempting a same-name save must preserve its bytes.
for envelope_version in range(PROFILE_COMPATIBILITY_FLOOR, PROFILE_SCHEMA_VERSION):
    older_future_name = f"older-v{envelope_version}-future-desired"
    older_future_path = service.path(older_future_name)
    older_future_bytes = json.dumps(dict(
        future_desired_doc,
        schemaVersion=envelope_version,
        name=older_future_name,
    ), sort_keys=True).encode("utf-8")
    older_future_path.write_bytes(older_future_bytes)
    row = next(row for row in service.list() if row["name"] == older_future_name)
    assert row["newerPayloadVersion"] == str(DESIRED_STATE_SCHEMA_VERSION + 1)
    for operation in (
        lambda: service.load(older_future_name),
        lambda: service.save(older_future_name, {"invincibility": False}, {}),
    ):
        try:
            operation()
        except UnsupportedSchemaVersionError as error:
            assert error.kind == "Profile desired-state"
        else:
            raise AssertionError("future nested payload in an older envelope was accepted or overwritten")
        assert older_future_path.read_bytes() == older_future_bytes
    assert not list(service.root.glob(older_future_path.name + ".corrupt-*"))

future_path = service.path("future-profile")
future_doc = {
    "schemaVersion": PROFILE_SCHEMA_VERSION + 1,
    "name": "future-profile",
    "updatedAt": "2026-09-23T00:00:00+0000",
    "desired": {"future": True},
}
future_bytes = json.dumps(future_doc, sort_keys=True).encode("utf-8")
future_path.write_bytes(future_bytes)
for operation in (
    lambda: service.load("future-profile"),
    lambda: service.save("future-profile", {"invincibility": False}, {}),
):
    try:
        operation()
    except UnsupportedSchemaVersionError as error:
        assert error.kind == "Profile"
    else:
        raise AssertionError("future Profile schema was accepted or overwritten")
    assert future_path.read_bytes() == future_bytes
assert not list((base / "profiles").glob(future_path.name + ".corrupt-*"))

invalid_display_path = service.path("future-display")
invalid_display_bytes = json.dumps(dict(future_doc, name=chr(0xD800), updatedAt=chr(0xDC00))).encode("utf-8")
invalid_display_path.write_bytes(invalid_display_bytes)
wire_rows = service.list()
untrusted_row = next(row for row in wire_rows if row["id"] == invalid_display_path.stem)
assert untrusted_row["name"] == invalid_display_path.stem and untrusted_row["updatedAt"] == ""
JsonlRequestRouter.encode_reply({"profiles": wire_rows})
exported = service.manage_newer("export", invalid_display_path.stem)
assert b64decode(exported["profileBytes"]) == invalid_display_bytes

original_replace = os.replace
original_link = os.link
mutations = []

def check_lock(func, kind):
    def write(source, target):
        with (service.root / ".profiles.lock").open("a") as lock:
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
    service.save("locked-publication", {"invincibility": False})
    service.manage_newer("copy", invalid_display_path.stem, "opaque-publication")
assert mutations == ["save", "copy"]
copied_path = service.path("opaque-publication")
copied_bytes = copied_path.read_bytes()
try:
    service.save("opaque-publication", {"invincibility": False})
except UnsupportedSchemaVersionError:
    assert copied_path.read_bytes() == copied_bytes
else:
    raise AssertionError("ordinary save overwrote a published future copy")

unsupported_path = service.path("unsupported-old")
unsupported_bytes = json.dumps({
    "schemaVersion": PROFILE_COMPATIBILITY_FLOOR - 1,
    "name": "unsupported-old",
    "updatedAt": "2026-09-23T00:00:00+0000",
    "desired": {},
}, sort_keys=True).encode("utf-8")
unsupported_path.write_bytes(unsupported_bytes)
try:
    service.load("unsupported-old")
except UnsupportedSchemaVersionError:
    pass
else:
    raise AssertionError("unsupported old numeric Profile schema was accepted")
assert unsupported_path.read_bytes() == unsupported_bytes

logging.disable(logging.CRITICAL)
try:
    corrupt_path = service.path("corrupt-schema")
    corrupt_path.write_text(json.dumps({
        "schemaVersion": "five",
        "name": "corrupt-schema",
        "updatedAt": "2026-09-23T00:00:00+0000",
        "desired": {},
    }), encoding="utf-8")
    try:
        service.load("corrupt-schema")
    except ValueError:
        pass
    else:
        raise AssertionError("malformed Profile schema identity was not treated as corrupt")
    assert not corrupt_path.exists()
    assert len(list((base / "profiles").glob(corrupt_path.name + ".corrupt-*"))) == 1
finally:
    logging.disable(logging.NOTSET)

print("profile_version_compatibility_ok")
