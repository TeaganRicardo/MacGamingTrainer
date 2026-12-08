"""Core structured-edit lifecycle: pinning, validation, verified install and recovery."""
import hashlib
import json
from pathlib import Path
from unittest.mock import patch
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_restore import SaveRestoreError, SaveRollbackError, SaveTargetChangedError
from save_transaction_fixture import intercept_save_mutations
from core.save_service import CoreSaveService
from core.structured_save_edit import StructuredSaveEditSession


class FixtureDocument:
    def __init__(self, value):
        self.value = value


class FixtureCodec:
    """A second-module-shaped codec; Core sees only structured encode/decode."""

    def encode(self, document):
        if not isinstance(document, FixtureDocument):
            raise TypeError("Expected a structured fixture document.")
        return json.dumps({"value": document.value}, separators=(",", ":")).encode("utf-8")

    def decode(self, payload):
        decoded = json.loads(payload.decode("utf-8"))
        if not isinstance(decoded, dict) or type(decoded.get("value")) is not int:
            raise ValueError("Malformed structured fixture document.")
        return FixtureDocument(decoded["value"])

    def load(self, path):
        return self.decode(Path(path).read_bytes())


CODEC = FixtureCodec()


def environment(base, *, two_files=False):
    saves = base / "saves"
    saves.mkdir(parents=True)
    original = CODEC.encode(FixtureDocument(10))
    (saves / "Profile1.sav").write_bytes(original)
    if two_files:
        (saves / "Profile2.sav").write_bytes(CODEC.encode(FixtureDocument(20)))
    spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(saves), ("Profile*.sav",)),),
        provider=None,
        hot_backup=True,
        restore_policy="hotPreferred",
        staged_restore=True,
    )
    service = CoreSaveService("structured-fixture", spec, base / "data", lambda: False)
    return saves, service, original


def identity(path):
    return {"rootId": "main", "relativePath": path}


def open_session(service, *, target="Profile1.sav"):
    return StructuredSaveEditSession.open(
        service,
        identity("Profile1.sav"),
        CODEC,
        target=identity(target) if target else None,
    )


def rejects(error_type, action):
    try:
        action()
    except error_type as error:
        return error
    raise AssertionError("An unverified structured edit reported success.")


def test_structured_edit_session_owns_the_complete_recoverable_lifecycle():
    with tempfile.TemporaryDirectory(prefix="mgt-core-structured-edit-") as temporary:
        base = Path(temporary)

        # A source can be opened without a write target. Apply remains
        # unavailable until a game adapter explicitly selects a physical target.
        saves, service, original = environment(base / "no-target")
        unbound = open_session(service, target=None)
        rejects(ValueError, lambda: unbound.apply(FixtureDocument(19)))
        assert service.list_state()["snapshots"] == []
        unbound.set_target(identity("Profile1.sav"))
        unbound.apply(FixtureDocument(19))
        assert CODEC.decode((saves / "Profile1.sav").read_bytes()).value == 19
        assert unbound.document.value == 19

        # Source identity and source digest stay pinned while the rolling
        # baseline advances after each verified edit to an explicitly chosen target.
        saves, service, original = environment(base / "repeat", two_files=True)
        session = open_session(service, target="Profile2.sav", )
        assert session.source_identity == identity("Profile1.sav")
        assert session.source_sha256 == hashlib.sha256(original).hexdigest()
        assert session.target == identity("Profile2.sav")
        first = CODEC.encode(FixtureDocument(21))
        first_result = session.apply(FixtureDocument(21))
        assert first_result["applied"] and first_result["replaced"]
        assert (saves / "Profile2.sav").read_bytes() == first
        assert (saves / "Profile1.sav").read_bytes() == original
        assert session.source_sha256 == hashlib.sha256(original).hexdigest()
        assert session.target_sha256 == hashlib.sha256(first).hexdigest()
        assert session.document.value == 21
        previous = service.store.load_verified_snapshot(first_result["previousSnapshotId"])
        assert (previous["root"] / "files/main/Profile2.sav").read_bytes() == CODEC.encode(FixtureDocument(20))

        second = CODEC.encode(FixtureDocument(22))
        second_result = session.apply(FixtureDocument(22))
        assert (saves / "Profile2.sav").read_bytes() == second
        assert session.target_sha256 == hashlib.sha256(second).hexdigest()
        snapshots = len(service.list_state()["snapshots"])
        rejects(ValueError, lambda: session.apply(FixtureDocument(22)))
        assert len(service.list_state()["snapshots"]) == snapshots

        # An explicit target must be a currently declared physical save file.
        rejects(ValueError, lambda: session.set_target(identity("../outside.sav")))
        assert session.target == identity("Profile2.sav")

        # An unchanged edit or malformed structured candidate is rejected
        # before any write or backup.
        saves, service, original = environment(base / "unchanged")
        session = open_session(service)
        rejects(ValueError, lambda: session.apply(FixtureDocument(session.document.value)))
        assert service.list_state()["snapshots"] == []
        rejects(ValueError, lambda: session.apply(FixtureDocument("malformed")))
        assert (saves / "Profile1.sav").read_bytes() == original
        assert service.list_state()["snapshots"] == []
        rejects(TypeError, lambda: session.apply(b"arbitrary bytes"))
        rejects(AttributeError, lambda: setattr(session, "document", b"arbitrary bytes"))
        assert (saves / "Profile1.sav").read_bytes() == original

        saves, service, original = environment(base / "stale")
        session = open_session(service)
        external = CODEC.encode(FixtureDocument(12))
        (saves / "Profile1.sav").write_bytes(external)
        applied = session.apply(FixtureDocument(11))
        assert (saves / "Profile1.sav").read_bytes() == CODEC.encode(FixtureDocument(11))
        prior = service.store.load_verified_snapshot(applied["previousSnapshotId"])
        assert (prior["root"] / "files/main/Profile1.sav").read_bytes() == external
        assert session.target == identity("Profile1.sav")
        assert session.source_sha256 == hashlib.sha256(original).hexdigest()
        assert session.document.value == 11

        # Matching the selected digest does not imply the live bytes match it.
        for target, value in (("Profile1.sav", 10), ("Profile2.sav", 20)):
            saves, service, _ = environment(base / "stale-no-op" / target, two_files=True)
            session = open_session(service, target=target)
            (saves / target).write_bytes(external)
            applied = session.apply(FixtureDocument(value))
            assert (saves / target).read_bytes() == CODEC.encode(FixtureDocument(value))
            prior = service.store.load_verified_snapshot(applied["previousSnapshotId"])
            assert (prior["root"] / "files/main" / target).read_bytes() == external

        # Replacing a selected file with an alias invalidates its confirmation.
        saves, service, original = environment(base / "stale-path", two_files=True)
        session = open_session(service)
        target = saves / "Profile1.sav"
        other = saves / "Profile2.sav"
        target.unlink()
        target.symlink_to(other)
        rejects(SaveTargetChangedError, lambda: session.apply(FixtureDocument(11)))
        assert target.is_symlink() and CODEC.decode(other.read_bytes()).value == 20
        assert session.target is None
        assert service.list_state()["snapshots"] == []

        # A new parent with byte-identical saves is still a different destination.
        saves, service, original = environment(base / "stale-directory")
        session = open_session(service)
        moved = saves.with_name("previous-saves")
        create_snapshot = service.store.create_snapshot

        def replace_directory_after_snapshot(*args, **kwargs):
            snapshot = create_snapshot(*args, **kwargs)
            saves.rename(moved)
            saves.mkdir()
            (saves / "Profile1.sav").write_bytes(original)
            return snapshot

        with patch.object(service.store, "create_snapshot", replace_directory_after_snapshot):
            rejects(SaveTargetChangedError, lambda: session.apply(FixtureDocument(11)))
        assert (saves / "Profile1.sav").read_bytes() == (moved / "Profile1.sav").read_bytes() == original
        assert session.target is None

        # A failed install with a verified rollback remains retryable; the
        # original baseline advances only after the later confirmed success.
        saves, service, original = environment(base / "rollback-ok")
        session = open_session(service)
        calls = []

        def fail_once_after_install(destination, perform):
            if Path(destination) == (saves / "Profile1.sav").resolve():
                calls.append(str(destination))
                if len(calls) == 1:
                    perform()
                    raise OSError("simulated lost install acknowledgement")
            return perform()

        with intercept_save_mutations(fail_once_after_install):
            rejects(SaveRestoreError, lambda: session.apply(FixtureDocument(13)))
        assert len(calls) == 2
        assert (saves / "Profile1.sav").read_bytes() == original
        assert session.recovery_path is None
        assert session.target_sha256 == hashlib.sha256(original).hexdigest()
        assert session.document.value == 10
        session.apply(FixtureDocument(13))
        assert CODEC.decode((saves / "Profile1.sav").read_bytes()).value == 13
        assert session.document.value == 13

        # A failed rollback preserves terminal recovery evidence and permanently
        # prevents this session from replaying the uncertain candidate.
        saves, service, original = environment(base / "rollback-failed")
        session = open_session(service)
        calls = []

        def fail_install_and_rollback(destination, perform):
            if Path(destination) == (saves / "Profile1.sav").resolve():
                calls.append(str(destination))
                if len(calls) == 1:
                    perform()
                    raise OSError("simulated lost install acknowledgement")
                raise OSError("simulated rollback failure")
            return perform()

        with intercept_save_mutations(fail_install_and_rollback):
            failure = rejects(SaveRollbackError, lambda: session.apply(FixtureDocument(14)))
            assert session.recovery_path == str(failure.recovery_path)
            assert session.recovery_unresolved is True
            blocked = rejects(ValueError, lambda: session.apply(FixtureDocument(14)))
            assert blocked.code == "rollback_failed"
            assert blocked.presentation == "host.save.error.rollbackFailed"
            assert blocked.recovery_path == str(failure.recovery_path)
        assert len(calls) == 2
        recovery = Path(session.recovery_path)
        assert recovery.is_dir()
        assert (recovery / "files/main/Profile1.sav").read_bytes() == original
        assert str(recovery.resolve()) in service.list_state()["recoveryPaths"]

        # KeyboardInterrupt during rollback has no exception.recovery_path.
        # Core must discover the new retained recovery directory and lock the
        # same session rather than relying on a module-specific error attribute.
        saves, service, original = environment(base / "rollback-interrupted")
        session = open_session(service)
        calls = []

        def interrupt_rollback(destination, perform):
            if Path(destination) == (saves / "Profile1.sav").resolve():
                calls.append(str(destination))
                if len(calls) == 1:
                    perform()
                    raise OSError("simulated lost install acknowledgement")
                raise KeyboardInterrupt()
            return perform()

        with intercept_save_mutations(interrupt_rollback):
            rejects(KeyboardInterrupt, lambda: session.apply(FixtureDocument(15)))
            assert session.recovery_path is not None
            assert session.recovery_unresolved is True
            rejects(ValueError, lambda: session.apply(FixtureDocument(15)))
        assert len(calls) == 2
        recovery = Path(session.recovery_path)
        assert recovery.is_dir()
        assert (recovery / "files/main/Profile1.sav").read_bytes() == original
        assert str(recovery.resolve()) in service.list_state()["recoveryPaths"]

        # If recovery inspection itself fails after an interrupted rollback,
        # Core locks the session and reports the unresolved state without
        # inventing a recovery path.
        saves, service, original = environment(base / "recovery-uninspectable")
        session = open_session(service)
        real_targets = service.recovery_targets
        target_queries = []

        def fail_recovery_inspection(target=None):
            target_queries.append(target)
            raise OSError("synthetic recovery inventory failure")

        service.recovery_targets = fail_recovery_inspection
        calls = []

        def interrupt_uninspectable_rollback(destination, perform):
            if Path(destination) == (saves / "Profile1.sav").resolve():
                calls.append(str(destination))
                if len(calls) == 1:
                    perform()
                    raise OSError("simulated lost install acknowledgement")
                raise KeyboardInterrupt()
            return perform()

        with intercept_save_mutations(interrupt_uninspectable_rollback):
            rejects(KeyboardInterrupt, lambda: session.apply(FixtureDocument(16)))
        assert session.recovery_unresolved is True
        assert session.recovery_path is None
        service.recovery_targets = real_targets
        blocked = rejects(ValueError, lambda: session.apply(FixtureDocument(16)))
        assert blocked.code == "rollback_failed"
        assert blocked.presentation == "host.save.error.recoveryUnresolved"
        assert len(target_queries) == 1
        assert target_queries[0].relative_path == "Profile1.sav"
        recovery_paths = service.list_state()["recoveryPaths"]
        assert len(recovery_paths) == 1
        recovery = Path(recovery_paths[0])
        assert recovery.is_dir()
        assert (recovery / "files/main/Profile1.sav").read_bytes() == original


if __name__ == "__main__":
    test_structured_edit_session_owns_the_complete_recoverable_lifecycle()
    print("core_structured_save_edit_ok")
