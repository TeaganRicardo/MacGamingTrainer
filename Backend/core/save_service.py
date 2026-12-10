import datetime
import json
import logging
import os
import time
import uuid
from pathlib import Path
from typing import Callable, Optional, Union

from .errors import CoreSaveError
from .module_manifest import SaveManagementSpec
from .persistence import atomic_write_text
from .save_resolution import (
    ResolvedSaveFile,
    SaveProvider,
    SaveResolutionError,
    load_save_provider,
    read_resolved_save_file,
    resolve_save_files,
)
from .save_restore import (
    SaveBusyError,
    SaveRestorePreparationInterrupted,
    SaveRestoreTransaction,
    SaveRollbackError,
    SaveTargetRunningError,
)
from .save_snapshots import SaveSnapshotError, SaveSnapshotStore
from .save_retention import SaveBackupRetention


class SaveManagementUnsupportedError(CoreSaveError):
    code = 'save_unsupported'
    presentation_key = 'host.save.error.unsupported'


class SaveStagedUnavailableError(CoreSaveError):
    code = 'staged_unavailable'
    presentation_key = 'host.save.error.stagedUnavailable'


class SaveStagedIndeterminateError(CoreSaveError):
    code = 'staged_indeterminate'
    presentation_key = 'host.save.error.stagedIndeterminate'


class CoreSaveService:
    def __init__(
        self,
        game_id: str,
        spec: Optional[SaveManagementSpec],
        data_root: Union[str, Path],
        target_running_probe: Callable[[], bool],
        provider_loader: Optional[Callable[[str], SaveProvider]] = None,
    ) -> None:
        self.game_id = game_id
        self.spec = spec
        self.target_running_probe = target_running_probe
        self.store = SaveSnapshotStore(game_id, Path(data_root))
        self.retention = SaveBackupRetention(self.store)
        self.provider: Optional[SaveProvider] = None
        if spec is not None and spec.provider is not None:
            loader = provider_loader or load_save_provider
            self.provider = loader(spec.provider)

    def _require_supported(self):
        if self.spec is None:
            raise SaveManagementUnsupportedError('This game does not support save management.')

    def _resolve(self, *, owned_keys=None):
        self._require_supported()
        if self.provider is None:
            return resolve_save_files(self.spec, owned_keys=owned_keys)
        return resolve_save_files(self.spec, provider_loader=lambda target: self.provider, owned_keys=owned_keys)

    def _provider_busy(self, files):
        if self.provider is None:
            return False
        value = self.provider.restore_busy(files)
        if type(value) is not bool:
            raise RuntimeError('Save Provider restore_busy must return bool.')
        return value

    def _snapshot_naming(self, files, created_at):
        if self.provider is None:
            return None, [], {}
        value = self.provider.describe_snapshot(tuple(files), created_at)
        if value is None:
            return None, [], {}
        if not isinstance(value, dict):
            raise RuntimeError('Save Provider describe_snapshot must return an object.')
        default_name = value.get('defaultName')
        if default_name is not None and not isinstance(default_name, str):
            raise RuntimeError('Save Provider defaultName must be a string or null.')
        localized = value.get('localizedPresentation', {})
        if not isinstance(localized, dict):
            raise RuntimeError('Save Provider localizedPresentation must be an object.')
        return default_name, value.get('nameDetails', []), localized

    def _running(self):
        return bool(self.target_running_probe())

    def _transaction(self):
        return SaveRestoreTransaction(
            self.store,
            self.spec,
            self._resolve,
            busy_probe=self._provider_busy if self.provider is not None else None,
            snapshot_describer=self._snapshot_naming if self.provider is not None else None,
            target_running_probe=self._running,
        )

    def resolved_files(self):
        self._require_supported()
        return tuple(self._resolve())

    def source_files(self, snapshot_id=None):
        """Return declared live files or the members of one verified snapshot."""
        self._require_supported()
        if snapshot_id is None:
            return self.resolved_files()
        verified = self.store.load_verified_snapshot(snapshot_id)
        return tuple(
            ResolvedSaveFile(
                item['rootId'], item['relativePath'], verified['root'] / 'files' / item['rootId'] / item['relativePath']
            )
            for item in verified['manifest']['files']
        )

    def source_files_with_bytes(self, snapshot_id=None, *, is_source):
        """Read available live source candidates or authenticate a complete snapshot.

        A live candidate can disappear during enumeration. Keep other candidates
        readable; an explicit open still verifies and reports its chosen source.
        """
        self._require_supported()
        if snapshot_id is not None:
            verified = self.store.load_verified_snapshot_with_contents(snapshot_id)
            files = tuple(
                ResolvedSaveFile(
                    item['rootId'],
                    item['relativePath'],
                    verified['root'] / 'files' / item['rootId'] / item['relativePath'],
                )
                for item in verified['manifest']['files']
            )
            return files, verified['contents']

        files = self.resolved_files()
        roots = {root.id: Path(root.path).expanduser() for root in self.spec.roots}
        contents = {}
        for row in files:
            if not is_source(row.relative_path):
                continue
            root = roots.get(row.root_id)
            if root is None:
                raise SaveResolutionError('Save source root is missing or ambiguous.')
            try:
                contents[(row.root_id, row.relative_path)] = read_resolved_save_file(root, row)
            except SaveResolutionError as error:
                logging.warning(
                    'Could not read live Save Editor source %s/%s: %s', row.root_id, row.relative_path, error
                )
        return files, contents

    def read_source_file(self, root_id, relative_path, snapshot_id=None):
        """Read by contained identity; never accept a caller-supplied file path."""
        self._require_supported()
        if snapshot_id is not None:
            return self.store.read_source_file(snapshot_id, root_id, relative_path)
        matches = [row for row in self.resolved_files() if (row.root_id, row.relative_path) == (root_id, relative_path)]
        if len(matches) != 1:
            raise SaveResolutionError('Save source is missing or ambiguous.')
        root = next(root for root in self.spec.roots if root.id == root_id)
        return matches[0], read_resolved_save_file(root.path, matches[0])

    def replace_files(
        self,
        replacements,
        expected_hashes=None,
        post_install_verify=None,
        *,
        expected_paths=None,
        allow_running=True,
    ):
        self._require_supported()
        if type(allow_running) is not bool:
            raise ValueError('allow_running must be boolean.')
        running = self._running()
        if running and not allow_running:
            raise SaveTargetRunningError('Game must be stopped before applying a save edit.')
        transaction = self._transaction()
        result = transaction.replace_files(
            replacements,
            expected_hashes,
            post_install_verify=post_install_verify,
            expected_paths=expected_paths,
            target_running=running,
        )
        # The transaction has already committed and verified. Retention errors
        # are separate maintenance feedback, never a failed Apply or rollback.
        try:
            pending = self.pending_restore()
            pinned = (pending['snapshotId'],) if pending and pending.get('snapshotId') else ()
            result['retention'] = self.retention.after_successful_edit(
                result['previousSnapshotId'],
                pinned,
                recovery_pending=bool(pending and pending.get('indeterminate'))
                or transaction.has_unresolved_recovery(),
            )
        except Exception:
            logging.exception('Automatic backup checkpoint failed after a confirmed save edit')
            self.retention.warning = 'cleanup_failed'
            result['retention'] = {'deletedIds': [], 'warning': 'cleanup_failed'}
        return result

    def _staged_path(self):
        return self.store.ensure_storage_root() / 'staged-restore.json'

    def _staged_applying_paths(self):
        root = self.store.ensure_storage_root()
        return sorted(root.glob('.staged-restore-applying-*.json'))

    def _recovery_paths(self):
        root = self.store.ensure_storage_root()
        transactions = root / 'transactions'
        if not transactions.exists() and not transactions.is_symlink():
            return []
        if transactions.is_symlink() or not transactions.is_dir():
            raise SaveSnapshotError('Save transaction storage path is unsafe.')
        root_resolved = root.resolve(strict=False)
        transactions_resolved = transactions.resolve(strict=False)
        if transactions_resolved.parent != root_resolved:
            raise SaveSnapshotError('Save transaction storage escaped its data root.')

        paths = []
        for candidate in sorted(transactions.glob('.rollback-*')):
            if candidate.is_symlink() or not candidate.is_dir():
                continue
            resolved = candidate.resolve(strict=False)
            if resolved.parent != transactions_resolved:
                continue
            paths.append(str(resolved))
        return paths

    def _write_staged(self, path, payload):
        self.store.ensure_storage_root()
        atomic_write_text(
            path, json.dumps(payload, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + '\n'
        )

    def _quarantine_staged(self, path):
        stamp = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())
        destination = path.with_name('{}.corrupt-{}-{}'.format(path.name, stamp, uuid.uuid4().hex[:8]))
        try:
            os.replace(path, destination)
            return destination
        except OSError:
            return None

    @staticmethod
    def _read_staged_payload(path):
        if path.is_symlink() or not path.is_file():
            raise ValueError('Staged restore marker is unsafe.')
        payload = json.loads(path.read_text(encoding='utf-8'))
        if not isinstance(payload, dict):
            raise ValueError('Staged restore marker must be an object.')
        return payload

    def _staged_snapshot_ids(self):
        ids = set()
        for path in (self._staged_path(), *self._staged_applying_paths()):
            try:
                payload = self._read_staged_payload(path)
            except (OSError, ValueError):
                continue
            for key in ('snapshotId', 'previousSnapshotId'):
                snapshot_id = payload.get(key)
                if isinstance(snapshot_id, str) and snapshot_id:
                    ids.add(snapshot_id)
        return ids

    def _read_staged_marker(self, path):
        payload = self._read_staged_payload(path)
        snapshot_id = payload.get('snapshotId')
        preserve_current = payload.get('preserveCurrent')
        staged_at = payload.get('stagedAt')
        if not isinstance(snapshot_id, str) or not snapshot_id:
            raise ValueError('Staged restore snapshot ID is invalid.')
        if type(preserve_current) is not bool:
            raise ValueError('Staged restore preserveCurrent is invalid.')
        if not isinstance(staged_at, str) or not staged_at or len(staged_at) > 128:
            raise ValueError('Staged restore timestamp is invalid.')
        self.store.load_verified_snapshot(snapshot_id)
        return {
            'snapshotId': snapshot_id,
            'preserveCurrent': preserve_current,
            'stagedAt': staged_at,
        }

    def pending_restore(self):
        self._require_supported()
        applying = self._staged_applying_paths()
        if applying:
            # An applying marker survived a process loss. The save mutation may
            # have not started, partially completed, rolled back, or committed;
            # never infer an outcome or replay it automatically.
            try:
                pending = self._read_staged_marker(applying[0])
            except Exception:
                logging.exception('Staged restore claim remains indeterminate; its intent is unavailable')
                pending = {}
            pending['indeterminate'] = True
            pending['indeterminateCount'] = len(applying)
            return pending

        path = self._staged_path()
        if not path.exists() and not path.is_symlink():
            return None
        try:
            pending = self._read_staged_marker(path)
            pending['indeterminate'] = False
            pending['canRetryWhileRunning'] = self.spec.restore_policy == 'hotPreferred'
            return pending
        except OSError:
            raise
        except (ValueError, SaveSnapshotError) as error:
            if isinstance(error.__cause__, OSError):
                raise error.__cause__ from error
            quarantined = self._quarantine_staged(path)
            if quarantined is None and (path.exists() or path.is_symlink()):
                raise RuntimeError('Corrupt staged restore marker could not be quarantined.') from error
            return None

    def _stage(self, snapshot_id, preserve_current):
        if not self.spec.staged_restore:
            raise SaveStagedUnavailableError('This game cannot stage restore until exit.')
        if self._staged_applying_paths():
            raise SaveStagedIndeterminateError(
                'A previous staged restore was interrupted; inspect the save state and clear it before staging another restore.'
            )
        self.store.load_verified_snapshot(snapshot_id)
        payload = {
            'snapshotId': snapshot_id,
            'preserveCurrent': preserve_current,
            'stagedAt': datetime.datetime.now().strftime('%Y-%m-%dT%H:%M:%S'),
        }
        self._write_staged(self._staged_path(), payload)
        return {'staged': True, **payload}

    def recovery_paths(self):
        """Return residual rollback directories for maintenance and retention reporting."""
        self._require_supported()
        return tuple(self._recovery_paths())

    def recovery_targets(self, target=None):
        """Return unresolved recovery records from Core Save, optionally for one target."""
        self._require_supported()
        keys = None
        if target is not None:
            if not isinstance(target, ResolvedSaveFile):
                raise ValueError('Recovery target must be a resolved save file.')
            keys = {(target.root_id, target.relative_path)}
        return self._transaction().unresolved_recovery_targets(keys)

    def list_state(self):
        self._require_supported()
        snapshots = self.store.list_snapshots()
        recovery_paths = self._recovery_paths()
        return {
            'snapshots': snapshots,
            'namingWarning': 'provider_invalid' if any(row['namingWarning'] for row in snapshots) else '',
            'pendingRestore': self.pending_restore(),
            'pendingRestoreSnapshotIds': sorted(self._staged_snapshot_ids()),
            'recoveryPaths': recovery_paths,
            **self.retention.state(snapshots, recovery_paths),
        }

    def configure_retention(self, max_count, max_bytes):
        self._require_supported()
        return self.retention.configure(max_count, max_bytes)

    def protect(self, snapshot_id, protected):
        self._require_supported()
        return self.store.protect_snapshot(snapshot_id, protected)

    def backup(self, display_name=None):
        self._require_supported()
        running = self._running()
        if running and not self.spec.hot_backup:
            raise SaveBusyError('Game is running and live backup is disabled.')
        return self.store.create_snapshot(
            self._resolve,
            hot=running,
            display_name=display_name,
            origin="manual",
            describe=self._snapshot_naming if self.provider is not None else None,
        )

    def rename(self, snapshot_id, display_name):
        self._require_supported()
        return self.store.rename_snapshot(snapshot_id, display_name)

    def delete(self, snapshot_id):
        self._require_supported()
        if snapshot_id in self._staged_snapshot_ids():
            raise ValueError('Pending restore snapshot cannot be deleted.')
        return self.store.delete_snapshot(snapshot_id)

    def folder(self, snapshot_id=None):
        self._require_supported()
        if snapshot_id is not None:
            return self.store.snapshot_folder(snapshot_id)
        self.store._ensure_parent()
        return str(self.store.snapshots.resolve())

    def restore(self, snapshot_id, preserve_current=True):
        self._require_supported()
        if type(preserve_current) is not bool:
            raise ValueError('preserveCurrent must be boolean.')
        self.store.load_verified_snapshot(snapshot_id)
        running = self._running()
        if running and self.spec.restore_policy == 'stoppedOnly':
            return self._stage(snapshot_id, preserve_current)

        # An explicit Restore supersedes the ordinary queued request. Clear it
        # before writing so an interrupted new restore cannot leave it armed.
        self._staged_path().unlink(missing_ok=True)
        try:
            return self._transaction().restore(
                snapshot_id,
                preserve_current=preserve_current,
                target_running=running,
            )
        except SaveBusyError:
            if self.spec.staged_restore and (running or self._running()):
                return self._stage(snapshot_id, preserve_current)
            raise

    def cancel_staged(self):
        self._require_supported()
        paths = [self._staged_path(), *self._staged_applying_paths()]
        cancelled = False
        for path in paths:
            if path.exists() or path.is_symlink():
                path.unlink()
                cancelled = True
        return {'cancelled': cancelled}

    def apply_staged(self, *, expected_snapshot_id=None):
        self._require_supported()
        pending = self.pending_restore()
        if pending is None:
            return {'applied': False}
        if pending.get('indeterminate'):
            return {'applied': False, 'indeterminate': True}
        if expected_snapshot_id is not None and pending['snapshotId'] != expected_snapshot_id:
            return {'applied': False}
        running = self._running()
        if running and (expected_snapshot_id is None or not pending['canRetryWhileRunning']):
            raise SaveBusyError('Game is still running.')

        path = self._staged_path()
        claimed = path.with_name('.staged-restore-applying-{}.json'.format(uuid.uuid4().hex))
        os.replace(path, claimed)

        def record_previous_snapshot(snapshot_id):
            # Preserve the link before mutation, including if acknowledgement is lost after commit.
            self._write_staged(
                claimed,
                {
                    'snapshotId': pending['snapshotId'],
                    'preserveCurrent': pending['preserveCurrent'],
                    'stagedAt': pending['stagedAt'],
                    'previousSnapshotId': snapshot_id,
                },
            )

        try:
            result = self._transaction().restore(
                pending['snapshotId'],
                record_previous_snapshot=record_previous_snapshot,
                preserve_current=pending['preserveCurrent'],
                target_running=running,
            )
        except SaveRestorePreparationInterrupted as error:
            try:
                os.replace(claimed, path)
            except OSError:
                logging.exception('Failed to restore staged marker after rollback-copy interruption: %s', claimed)
            if isinstance(error.__cause__, KeyboardInterrupt):
                raise error.__cause__
            raise
        except SaveRollbackError:
            # Rollback has explicitly failed, so the real-save outcome is not
            # proven. Keep the applying claim visible as indeterminate; turning
            # it back into an ordinary pending marker could auto-replay it.
            logging.error('Staged restore rollback failed; preserving indeterminate claim: %s', claimed)
            raise
        except BaseException as error:
            if not isinstance(error, Exception):
                # SIGTERM is surfaced as KeyboardInterrupt by the backend
                # process. A control-flow interruption can itself occur during
                # rollback, so fail closed instead of assuming rollback finished.
                logging.error('Staged restore interrupted; preserving indeterminate claim: %s', claimed)
                raise
            # Ordinary exceptions from a transaction whose outcome is known may
            # restore the instruction to pending for a later explicit/automatic retry.
            try:
                os.replace(claimed, path)
            except OSError:
                logging.exception('Failed to restore staged marker after restore failure: %s', claimed)
            raise

        applied = claimed.with_name(claimed.name.replace('.staged-restore-applying-', '.staged-restore-applied-', 1))
        try:
            os.replace(claimed, applied)
        except OSError:
            # The restore committed but acknowledgement was not made durable.
            # Leave the applying marker in place so the next process fails
            # closed instead of guessing that replay is safe.
            logging.exception('Failed to acknowledge committed staged restore: %s', claimed)
            return {'applied': True, 'snapshotId': pending['snapshotId'], 'restore': result}
        try:
            applied.unlink(missing_ok=True)
        except OSError:
            logging.warning('Applied staged restore marker cleanup deferred: %s', applied)
        return {'applied': True, 'snapshotId': pending['snapshotId'], 'restore': result}
