import errno
import json
import os
import stat
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core import save_metadata, save_restore
from core.save_resolution import HOT_SAVE_HOLDING_PREFIX, ResolvedSaveFile, SaveResolutionError
from core.save_restore import SaveBusyError, SaveRestoreError, SaveRollbackError
from core.save_service import CoreSaveService


def make_service(folder, running_probe, include=("*.sav",)):
    saves = folder / "saves"
    saves.mkdir()
    current = saves / "Profile1.sav"
    current.write_bytes(b"current")
    spec = SaveManagementSpec(
        roots=(SaveRootSpec("main", str(saves), include),),
        provider=None,
        hot_backup=True,
        restore_policy="hotPreferred",
        staged_restore=True,
    )
    service = CoreSaveService("example", spec, folder / "data", running_probe)
    return service, current


def replacement(folder, payload=b"edited"):
    staged = folder / "replacement.sav"
    staged.write_bytes(payload)
    return ResolvedSaveFile("main", "Profile1.sav", staged)


# Core permits a running replacement by default; callers may explicitly
# request a stopped-game-only operation.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-replace-") as temporary:
    folder = Path(temporary)
    service, current = make_service(folder, lambda: True)
    row = replacement(folder)

    try:
        service.replace_files((row,), expected_paths={("main", "Profile1.sav"): current.resolve()}, allow_running=False)
    except SaveBusyError:
        pass
    else:
        raise AssertionError("running replacement ignored an explicit cold-only request")
    assert current.read_bytes() == b"current"
    assert service.list_state()["snapshots"] == []

    result = service.replace_files(
        (row,),
        expected_paths={("main", "Profile1.sav"): current.resolve()},
    )
    assert result["replaced"] is True
    assert result["hot"] is True
    assert current.read_bytes() == b"edited"
    previous = service.store.load_verified_snapshot(result["previousSnapshotId"])
    assert (previous["root"] / "files/main/Profile1.sav").read_bytes() == b"current"


# Opting into hot capability does not turn a cold transaction into a hot one
# after preparation has begun. If the game launches between the service probe
# and mutation, the transaction fails closed.
class LaunchProbe:
    def __init__(self):
        self.calls = 0

    def __call__(self):
        self.calls += 1
        return self.calls >= 2


with tempfile.TemporaryDirectory(prefix="mgt-core-hot-launch-race-") as temporary:
    folder = Path(temporary)
    probe = LaunchProbe()
    service, current = make_service(folder, probe)
    row = replacement(folder)
    try:
        service.replace_files(
            (row,),
            expected_paths={("main", "Profile1.sav"): current.resolve()},
            allow_running=True,
        )
    except SaveBusyError:
        pass
    else:
        raise AssertionError("cold replacement silently changed transaction mode after game launch")
    assert current.read_bytes() == b"current"
    assert service.list_state()["snapshots"] == []


# A running writer that rewrites the target after installation keeps its
# newer version live. The verified pre-write state is still in the snapshot.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-write-race-") as temporary:
    folder = Path(temporary)
    service, current = make_service(folder, lambda: True)
    row = replacement(folder)

    def game_rewrites_after_install():
        current.write_bytes(b"game-race")

    try:
        service.replace_files(
            (row,),
            post_install_verify=game_rewrites_after_install,
            expected_paths={("main", "Profile1.sav"): current.resolve()},
            allow_running=True,
        )
    except SaveRestoreError:
        pass
    else:
        raise AssertionError("hot replacement reported success after a concurrent target rewrite")
    assert current.read_bytes() == b"game-race"
    assert len(service.list_state()["snapshots"]) == 1
    assert not service.recovery_paths()

# The game can hold the pre-swap inode open. Keep it through the normal hot
# verification window and detect a write through that already-open handle.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-open-writer-") as temporary:
    folder = Path(temporary)
    service, current = make_service(folder, lambda: True)
    row = replacement(folder)
    live_inode = current.stat().st_ino
    with current.open("r+b") as writer:

        def game_finishes_write(_delay):
            writer.write(b"finished-open-write")
            writer.truncate()
            writer.flush()
            os.fsync(writer.fileno())

        with patch.object(save_restore.time, "sleep", side_effect=game_finishes_write):
            try:
                service.replace_files((row,), allow_running=True)
            except SaveRestoreError as error:
                assert "newer live save was preserved" in str(error)
            else:
                raise AssertionError("hot commit discarded a write to the displaced inode")
    assert current.read_bytes() == b"finished-open-write"
    assert current.stat().st_ino == live_inode
    assert not service.recovery_paths()


# A replacement owns only its selected files. A different live profile may
# continue saving, including when a target failure requires rollback. The full
# pre-write snapshot remains available for deliberate whole-set restoration.
for target_race in (True, False):
    with tempfile.TemporaryDirectory(prefix="mgt-core-hot-selected-target-") as temporary:
        folder = Path(temporary)
        service, selected = make_service(folder, lambda: True)
        active = selected.with_name("Profile2.sav")
        active.write_bytes(b"active-before")
        row = replacement(folder)

        def concurrent_game_write():
            active.write_bytes(b"active-new-progress")
            if target_race:
                selected.write_bytes(b"selected-race")

        try:
            result = service.replace_files(
                (row,),
                post_install_verify=concurrent_game_write,
                expected_paths={("main", "Profile1.sav"): selected.resolve()},
                allow_running=True,
            )
        except SaveRestoreError:
            assert target_race, "an unrelated profile write aborted the selected replacement"
        else:
            assert not target_race and result["replaced"]
        assert active.read_bytes() == b"active-new-progress", "rollback overwrote an unselected profile"
        assert selected.read_bytes() == (b"selected-race" if target_race else b"edited")
        snapshot = service.store.load_verified_snapshot(service.list_state()["snapshots"][0]["id"])
        assert (snapshot["root"] / "files/main/Profile1.sav").read_bytes() == b"current"
        assert (snapshot["root"] / "files/main/Profile2.sav").read_bytes() == b"active-before"


# The game may also save another profile while the pre-write copy is taken.
# Only the selected file must hold still; the copy keeps one intact version of
# each other file. Any change to the selected file still aborts before writing.
real_copy = save_metadata.copy_owned_save_contents
capture_races = {
    # name: (file being copied, game acts before/after that copy, game action,
    #        Apply succeeds, Profile2.sav in the pre-edit snapshot)
    "sibling saved": ("Profile2.sav", "after", "save sibling", True, b"active-before"),
    "sibling saving": ("Profile2.sav", "before", "save sibling", True, b"active-new-progress-1"),
    "sibling replaced": ("Profile2.sav", "before", "replace sibling", True, b"active-before"),
    "opened sibling deleted": ("Profile2.sav", "before", "delete sibling", True, b"active-before"),
    "sibling created": ("Profile1.sav", "after", "create sibling", True, b"active-before"),
    "sibling deleted": ("Profile1.sav", "after", "delete sibling", True, None),
    "sibling never settles": ("Profile2.sav", "before", "keep saving sibling", False, None),
    "selected saved": ("Profile1.sav", "after", "save selected", False, None),
    "selected deleted": ("Profile1.sav", "after", "delete selected", False, None),
}
for race_name, (trigger, timing, action, succeeds, snapshot_sibling) in capture_races.items():
    with tempfile.TemporaryDirectory(prefix="mgt-core-hot-capture-race-") as temporary:
        folder = Path(temporary)
        service, selected = make_service(folder, lambda: True)
        sibling = selected.with_name("Profile2.sav")
        sibling.write_bytes(b"active-before")
        sibling.chmod(0o640)
        created = selected.with_name("Profile3.sav")
        row = replacement(folder)
        acted = []

        def game_acts():
            if acted and action != "keep saving sibling":
                return
            acted.append(action)
            if action in ("save sibling", "keep saving sibling"):
                sibling.write_bytes(b"active-new-progress-%d" % len(acted))
            elif action == "replace sibling":
                newer = folder / "newer.sav"
                newer.write_bytes(b"atomically replaced sibling")
                newer.replace(sibling)
            elif action == "create sibling":
                created.write_bytes(b"new-profile")
            elif action == "delete sibling":
                sibling.unlink()
            elif action == "save selected":
                selected.write_bytes(b"selected-race")
            elif action == "delete selected":
                selected.unlink()

        def copy_during_game_save(source, destination, *args, **kwargs):
            capturing = ".rollback-" in str(destination) and Path(destination).name == trigger
            if capturing and timing == "before":
                game_acts()
            copied = real_copy(source, destination, *args, **kwargs)
            if capturing and timing == "after":
                game_acts()
            return copied

        with patch.object(save_metadata, "copy_owned_save_contents", copy_during_game_save):
            try:
                result = service.replace_files(
                    (row,),
                    expected_paths={("main", "Profile1.sav"): selected.resolve()},
                    allow_running=True,
                )
            except (SaveBusyError, SaveRestoreError, FileNotFoundError):
                assert not succeeds, "{}: another profile's save aborted the selected Apply".format(race_name)
                assert service.list_state()["snapshots"] == [], race_name
                if action == "save selected":
                    assert selected.read_bytes() == b"selected-race", race_name
                elif action == "delete selected":
                    assert not selected.exists(), race_name
                else:
                    assert selected.read_bytes() == b"current", race_name
            else:
                assert succeeds and result["replaced"], "{}: selected file change did not abort".format(race_name)
                assert selected.read_bytes() == b"edited", race_name
                snapshot = service.store.load_verified_snapshot(result["previousSnapshotId"])
                files = snapshot["root"] / "files/main"
                assert (files / "Profile1.sav").read_bytes() == b"current", race_name
                if snapshot_sibling is None:
                    assert not (files / "Profile2.sav").exists(), race_name
                else:
                    assert (files / "Profile2.sav").read_bytes() == snapshot_sibling, race_name
                    assert stat.S_IMODE((files / "Profile2.sav").stat().st_mode) == 0o640, race_name
                assert not (files / "Profile3.sav").exists(), race_name
        assert acted, race_name
        assert not service.recovery_paths(), race_name
        # Neither outcome writes another profile.
        if action in ("save sibling", "keep saving sibling"):
            assert sibling.read_bytes() == b"active-new-progress-%d" % len(acted), race_name
        elif action == "delete sibling":
            assert not sibling.exists(), race_name
        elif action == "replace sibling":
            assert sibling.read_bytes() == b"atomically replaced sibling", race_name
        else:
            assert sibling.read_bytes() == b"active-before", race_name
        assert created.exists() == (action == "create sibling"), race_name


# A glob can observe a file that is unlinked before its resolver validation.
# The member may be absent during initial capture or the final capture check.
original_glob = Path.glob
for resolution_call in (1, 2):
    for operation in ("apply", "remove selected", "restore"):
        with tempfile.TemporaryDirectory(prefix="mgt-core-hot-resolution-race-") as temporary:
            folder = Path(temporary)
            service, selected = make_service(folder, lambda: True)
            sibling = selected.with_name("Profile2.sav")
            sibling.write_bytes(b"sibling before")
            snapshot_id = service.backup()["id"] if operation == "restore" else None
            vanished = selected if operation == "remove selected" else sibling
            row = ResolvedSaveFile("main", "Profile1.sav", folder / "edited")
            row.source_path.write_bytes(b"edited")
            inventory_calls = []

            def glob_and_unlink(directory, pattern, *args, **kwargs):
                members = list(original_glob(directory, pattern, *args, **kwargs))
                if directory == selected.parent and pattern == "*.sav":
                    inventory_calls.append(directory)
                    if len(inventory_calls) == resolution_call:
                        assert vanished in members
                        vanished.unlink()
                return iter(members)

            with patch.object(Path, "glob", glob_and_unlink):
                if operation == "apply":
                    result = service.replace_files((row,), allow_running=True)
                    assert result["replaced"]
                else:
                    try:
                        if operation == "restore":
                            service.restore(snapshot_id, preserve_current=False)
                        else:
                            service.replace_files((row,), allow_running=True)
                    except SaveResolutionError:
                        pass
                    else:
                        raise AssertionError(f"{operation} ignored a missing required member")

            assert len(inventory_calls) >= resolution_call
            assert not vanished.exists()
            assert not service.recovery_paths()
            if operation == "apply":
                assert selected.read_bytes() == b"edited"
                snapshot = service.store.load_verified_snapshot(result["previousSnapshotId"])
                files = snapshot["root"] / "files/main"
                assert (files / selected.name).read_bytes() == b"current"
                if resolution_call == 1:
                    assert not (files / sibling.name).exists()
                else:
                    assert (files / sibling.name).read_bytes() == b"sibling before"
            elif operation == "remove selected":
                assert sibling.read_bytes() == b"sibling before"
                assert not service.list_state()["snapshots"]
            else:
                assert selected.read_bytes() == b"current"


# Publish after the final baseline read but before the native rename. Both
# normal entry points recover the exact displaced inode, including its mode.
for action in ("apply", "restore", "restore delete", "restore create"):
    with tempfile.TemporaryDirectory(prefix="mgt-core-hot-displaced-") as temporary:
        folder = Path(temporary)
        service, current = make_service(folder, lambda: True)
        sibling = current.with_name("Profile2.sav")
        sibling.write_bytes(b"unselected")
        if action == "apply":
            incoming = current
            row = replacement(folder)
        else:
            if action == "restore delete":
                incoming = current.with_name("obsolete.sav")
            elif action == "restore create":
                incoming = current.with_name("new-slot.sav")
                incoming.write_bytes(b"snapshot-only")
            else:
                incoming = current
            snapshot_id = service.backup()["id"]
            if action == "restore delete":
                incoming.write_bytes(b"obsolete")
            elif action == "restore create":
                incoming.unlink()
            current.write_bytes(b"present-before-restore")
        sibling_inode = sibling.stat().st_ino
        native = save_restore._rename_retaining
        new_inode = []

        def game_saves_in_commit_window(source, destination, directory_fd, *, exchange=False):
            match = source == incoming.name if action == "restore delete" else destination == incoming.name
            if match and not new_inode:
                side = incoming.with_name("native.autosave")
                side.write_bytes(b"latest-save")
                side.chmod(0o640)
                os.replace(side, incoming)
                new_inode.append(incoming.stat().st_ino)
                assert incoming.read_bytes() == b"latest-save"
            return native(source, destination, directory_fd, exchange=exchange)

        with patch.object(save_restore, "_rename_retaining", side_effect=game_saves_in_commit_window):
            try:
                if action == "apply":
                    service.replace_files((row,), allow_running=True)
                else:
                    service.restore(snapshot_id, preserve_current=action != "restore delete")
            except SaveRestoreError as error:
                assert not isinstance(error, SaveRollbackError), str(error)
            else:
                raise AssertionError("hot commit ignored a newer save")
        assert new_inode == [incoming.stat().st_ino]
        assert incoming.read_bytes() == b"latest-save"
        assert stat.S_IMODE(incoming.stat().st_mode) == 0o640
        assert sibling.stat().st_ino == sibling_inode
        assert sibling.read_bytes() == b"unselected"
        assert not service.recovery_paths()
        assert not list(incoming.parent.glob(HOT_SAVE_HOLDING_PREFIX + "*"))


# A wildcard module does not classify a hot transaction's retained inode as
# another game save during verification, backup, or recovery.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-wildcard-") as temporary:
    service, current = make_service(Path(temporary), lambda: True, include=("**/*",))
    lookalike = current.with_name(HOT_SAVE_HOLDING_PREFIX + "notes")
    lookalike.write_bytes(b"ordinary file")
    snapshot_id = service.backup()["id"]
    current.write_bytes(b"changed")
    result = service.restore(snapshot_id)
    assert result["restored"] and result["hot"]
    assert current.read_bytes() == b"current"
    assert {row.source_path for row in service.resolved_files()} == {current, lookalike}


# If the game publishes again in the final rollback window, its bytes are
# retained under a name documented by the durable recovery journal.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-rollback-displaced-") as temporary:
    folder = Path(temporary)
    service, current = make_service(folder, lambda: True)
    row = replacement(folder)
    native = save_restore._rename_retaining
    game_writes = []

    def game_saves_before_each_exchange(source, destination, directory_fd, *, exchange=False):
        if exchange and destination == current.name:
            side = current.with_name("native.autosave")
            payload = b"pre-install-save" if not game_writes else b"pre-rollback-save"
            side.write_bytes(payload)
            os.replace(side, current)
            game_writes.append(payload)
        return native(source, destination, directory_fd, exchange=exchange)

    with patch.object(save_restore, "_rename_retaining", side_effect=game_saves_before_each_exchange):
        try:
            service.replace_files((row,), allow_running=True)
        except SaveRollbackError as error:
            recovery = Path(error.recovery_path)
        else:
            raise AssertionError("hot rollback did not report its retained competing save")
    assert game_writes == [b"pre-install-save", b"pre-rollback-save"]
    assert current.read_bytes() == b"pre-install-save"
    assert service.recovery_paths() == (str(recovery.resolve()),)
    evidence = json.loads((recovery / "hot-files.json").read_text())
    assert "concurrently with rollback" in evidence["reason"]
    (held,) = evidence["files"]
    assert held["target"] == str(current.resolve())
    assert Path(held["holdingPath"]).read_bytes() == b"pre-rollback-save"

# A post-install game save must not erase the original when the player did
# not ask to keep a separate pre-restore snapshot.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-original-recovery-") as temporary:
    folder = Path(temporary)
    service, current = make_service(folder, lambda: True)
    snapshot_id = service.backup()["id"]
    current.write_bytes(b"before-restore")
    native = save_restore._rename_retaining
    published = []

    def game_saves_after_exchange(source, destination, directory_fd, *, exchange=False):
        result = native(source, destination, directory_fd, exchange=exchange)
        if exchange and destination == current.name:
            published.append(True)
            side = current.with_name("native.autosave")
            side.write_bytes(b"new-game-save")
            os.replace(side, current)
        return result

    with patch.object(save_restore, "_rename_retaining", side_effect=game_saves_after_exchange):
        try:
            service.restore(snapshot_id, preserve_current=False)
        except SaveRollbackError as error:
            recovery = Path(error.recovery_path)
        else:
            raise AssertionError("failed hot Restore discarded its only pre-write recovery copy")
    assert published == [True]
    assert current.read_bytes() == b"new-game-save"
    assert service.recovery_paths() == (str(recovery.resolve()),)
    assert (recovery / "files/main/Profile1.sav").read_bytes() == b"before-restore"
    evidence = json.loads((recovery / "hot-files.json").read_text())
    assert "original save was preserved" in evidence["reason"]
    (held,) = evidence["files"]
    assert Path(held["holdingPath"]).read_bytes() == b"before-restore"
    assert [row["id"] for row in service.list_state()["snapshots"]] == [snapshot_id]

# A directory rename invalidates the textual holding path. The last-minute
# game save can be at either name in the captured directory, depending on
# whether the inverse exchange had already taken place when it moved.
for move_after_exchange, second_save, held_bytes, relocated_live_bytes in (
    (1, False, b"before-commit-save", b"edited"),
    (1, True, b"before-commit-save", b"after-commit-save"),
    (2, False, b"edited", b"before-commit-save"),
):
    with tempfile.TemporaryDirectory(prefix="mgt-core-hot-redirected-recovery-") as temporary:
        folder = Path(temporary)
        service, current = make_service(folder, lambda: True)
        row = replacement(folder)
        native = save_restore._rename_retaining
        moved = folder / "moved"
        exchanges = []

        def redirect_directory(source, destination, directory_fd, *, exchange=False):
            exchanges.append(exchange)
            if len(exchanges) == 1:
                independent = current.with_name("native.autosave")
                independent.write_bytes(b"before-commit-save")
                os.replace(independent, current)
            native(source, destination, directory_fd, exchange=exchange)
            if len(exchanges) == move_after_exchange:
                current.parent.rename(moved)
                current.parent.mkdir()
                current.write_bytes(b"unrelated-live-directory")
                if second_save:
                    independent = moved / "native.autosave"
                    independent.write_bytes(b"after-commit-save")
                    os.replace(independent, moved / current.name)

        with patch.object(save_restore, "_rename_retaining", side_effect=redirect_directory):
            try:
                service.replace_files((row,), allow_running=True)
            except SaveRollbackError as error:
                recovery = Path(error.recovery_path)
            else:
                raise AssertionError("redirected save directory lost recovery evidence")
        evidence = json.loads((recovery / "hot-files.json").read_text())
        (held,) = evidence["files"]
        assert not Path(held["holdingPath"]).exists()
        assert Path(held["recoveryCopyPath"]).read_bytes() == held_bytes
        assert Path(held["relocatedLiveCopyPath"]).read_bytes() == relocated_live_bytes
        assert (moved / current.name).read_bytes() == relocated_live_bytes
        assert current.read_bytes() == b"unrelated-live-directory"
        assert exchanges == [True] * move_after_exchange

# During rollback of a newly created slot, a writer can replace our file
# immediately before the inverse rename. Its save belongs back at the live
# name if it is still free. A later save at that name must keep both versions.
for second_save in (False, True):
    with tempfile.TemporaryDirectory(prefix="mgt-core-hot-created-slot-recovery-") as temporary:
        folder = Path(temporary)
        service, current = make_service(folder, lambda: True)
        added = current.with_name("new-slot.sav")
        added.write_bytes(b"snapshot-slot")
        snapshot_id = service.backup()["id"]
        added.unlink()
        removed = current.with_name("unwanted.sav")
        removed.write_bytes(b"before-restore")
        native = save_restore._rename_retaining
        writes = []

        def publish(target, payload):
            side = current.with_name("native.autosave")
            side.write_bytes(payload)
            os.replace(side, target)
            writes.append(payload)

        def game_saves_around_inverse(source, destination, directory_fd, *, exchange=False):
            if source == removed.name:
                publish(removed, b"removed-slot-save")
            elif source == added.name:
                publish(added, b"created-slot-save")
            elif destination == added.name and second_save and len(writes) == 2:
                publish(added, b"later-created-slot-save")
            return native(source, destination, directory_fd, exchange=exchange)

        with patch.object(save_restore, "_rename_retaining", side_effect=game_saves_around_inverse):
            try:
                service.restore(snapshot_id)
            except SaveRestoreError as error:
                assert isinstance(error, SaveRollbackError) is second_save, str(error)
                if second_save:
                    recovery = Path(error.recovery_path)
            else:
                raise AssertionError("hot Restore did not detect a change during deletion")
        assert writes[:2] == [b"removed-slot-save", b"created-slot-save"]
        assert removed.read_bytes() == b"removed-slot-save"
        if second_save:
            assert writes[2:] == [b"later-created-slot-save"]
            assert added.read_bytes() == b"later-created-slot-save"
            evidence = json.loads((recovery / "hot-files.json").read_text())
            held = next(file for file in evidence["files"] if Path(file["target"]) == added.resolve())
            assert Path(held["holdingPath"]).read_bytes() == b"created-slot-save"
        else:
            assert writes[2:] == []
            assert added.read_bytes() == b"created-slot-save"
            assert service.recovery_paths() == ()

# A filesystem without retaining rename cannot make a safe save write. Restore
# and Apply report the limitation before changing the live file in either mode.
with tempfile.TemporaryDirectory(prefix="mgt-core-hot-no-exchange-") as temporary:
    folder = Path(temporary)
    running = True
    service, current = make_service(folder, lambda: running)
    row = replacement(folder)
    snapshot_id = service.backup()["id"]
    current.write_bytes(b"new-live-save")
    with patch.object(save_restore, "_rename_retaining", side_effect=OSError(errno.ENOTSUP, "exchange unsupported")):
        for running in (True, False):
            for mutate in (lambda: service.replace_files((row,), allow_running=True), lambda: service.restore(snapshot_id)):
                try:
                    mutate()
                except SaveRestoreError as error:
                    assert "filesystem" in str(error)
                else:
                    raise AssertionError("save mutation used an unsupported filesystem")
    assert current.read_bytes() == b"new-live-save"
    assert service.pending_restore() is None
    assert service.recovery_paths() == ()
    assert not list(current.parent.glob(HOT_SAVE_HOLDING_PREFIX + "*"))


print("core_save_hot_replace_ok")
