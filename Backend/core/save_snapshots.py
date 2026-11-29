import datetime
import hashlib
import json
import logging
import os
import re
import shutil
import tempfile
import time
import uuid
from pathlib import Path

from .errors import CoreSaveError
from .save_resolution import ResolvedSaveFile, SaveResolutionError, read_resolved_save_file
from .save_metadata import copy_owned_save_file, remove_owned_save_tree

_SCHEMA_VERSION = 1
_SNAPSHOT_ORIGINS = {"manual", "automaticPreEdit", "preRestore", "unclassified"}
_STAGING_MIN_AGE_SECONDS = 24 * 60 * 60
_SNAPSHOT_STAGE_RE = re.compile(r'^\.snapshot-[A-Za-z0-9_]+$')
_MANIFEST_STAGE_RE = re.compile(r'^\.manifest-[A-Za-z0-9_]+\.json$')
_SNAPSHOT_ID_RE = re.compile(r'^snap-[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$')
_SHA256_RE = re.compile(r'^[0-9a-f]{64}$')


class SaveSnapshotError(CoreSaveError):
    code = 'snapshot_invalid'
    presentation_key = 'host.save.error.invalidSnapshot'


class SaveSnapshotBusyError(SaveSnapshotError):
    code = 'save_busy'
    presentation_key = 'host.save.error.busy'


class SaveNotFoundError(SaveSnapshotError):
    code = 'save_not_found'
    presentation_key = 'host.save.error.notFound'


class _SaveSnapshotRace(SaveSnapshotError):
    pass


def _sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def _safe_relative(value):
    if not isinstance(value, str) or not value or '\\' in value:
        raise SaveSnapshotError('Snapshot manifest contains an unsafe path.')
    path = Path(value)
    if path.is_absolute() or '..' in path.parts or str(path) in ('', '.'):
        raise SaveSnapshotError('Snapshot manifest contains an unsafe path.')
    return path


def _validate_display_name(value):
    if not isinstance(value, str) or not value.strip() or len(value.strip()) > 96:
        raise ValueError('Snapshot name must contain 1-96 visible characters.')
    value = value.strip()
    if '/' in value or '\\' in value or any(ord(ch) < 32 for ch in value):
        raise ValueError('Snapshot name contains unsafe characters.')
    return value


def _validate_name_details(value):
    if value is None:
        return []
    if not isinstance(value, (list, tuple)) or len(value) > 4:
        raise ValueError('Snapshot nameDetails must contain at most four strings.')
    details = []
    for item in value:
        if not isinstance(item, str) or not item.strip() or len(item.strip()) > 64:
            raise ValueError('Snapshot nameDetails entries must contain 1-64 visible characters.')
        clean = item.strip()
        if any(ord(ch) < 32 for ch in clean):
            raise ValueError('Snapshot nameDetails contain unsafe characters.')
        details.append(clean)
    return details


def _validate_localized_presentation(value):
    if value is None:
        return {}
    if not isinstance(value, dict) or len(value) > 8:
        raise ValueError('Snapshot localizedPresentation must be a small language map.')
    presentations = {}
    for language, row in value.items():
        if (
            not isinstance(language, str)
            or re.fullmatch(r'[A-Za-z0-9-]{1,16}', language) is None
            or not isinstance(row, dict)
        ):
            raise ValueError('Snapshot localizedPresentation entry is invalid.')
        presentations[language] = {
            'name': _validate_display_name(row.get('name')),
            'details': _validate_name_details(row.get('details', [])),
        }
    return presentations


def _local_timestamp():
    return datetime.datetime.now().strftime('%Y-%m-%dT%H:%M:%S')


class SaveSnapshotStore:
    def __init__(self, game_id, data_root):
        self.game_id = game_id
        self.data_root = Path(data_root)
        self.game_root = self.data_root / game_id
        self.root = self.game_root / 'saves'
        self.snapshots = self.root / 'snapshots'

    def ensure_storage_root(self):
        expected_parent = self.data_root.resolve(strict=False)
        if self.game_root.is_symlink() or self.root.is_symlink():
            raise SaveSnapshotError('Save management storage path cannot be a symbolic link.')
        if self.game_root.resolve(strict=False).parent != expected_parent:
            raise SaveSnapshotError('Save management storage escaped its data root.')
        self.root.mkdir(parents=True, exist_ok=True)
        if self.game_root.is_symlink() or self.root.is_symlink() or not self.root.is_dir():
            raise SaveSnapshotError('Save management storage path is unsafe.')
        if self.game_root.resolve(strict=False).parent != self.data_root.resolve(strict=False):
            raise SaveSnapshotError('Save management storage escaped its data root.')
        return self.root

    def _ensure_parent(self):
        self.ensure_storage_root()
        if self.snapshots.is_symlink():
            raise SaveSnapshotError('Snapshot storage path cannot be a symbolic link.')
        self.snapshots.mkdir(parents=True, exist_ok=True)
        if self.snapshots.is_symlink() or not self.snapshots.is_dir():
            raise SaveSnapshotError('Snapshot storage path is unsafe.')

    def _reclaim_stale_staging(self, now=None):
        self._ensure_parent()
        now = time.time() if now is None else now
        snapshots_root = self.snapshots.resolve(strict=False)
        for candidate in snapshots_root.iterdir():
            is_snapshot_stage = _SNAPSHOT_STAGE_RE.fullmatch(candidate.name) is not None
            if not is_snapshot_stage and not _SNAPSHOT_ID_RE.fullmatch(candidate.name):
                continue
            try:
                if candidate.is_symlink():
                    continue
                stage_parent = candidate.resolve(strict=False)
                if stage_parent.parent != snapshots_root:
                    continue
                if is_snapshot_stage:
                    metadata = candidate.lstat()
                    if now - metadata.st_mtime < _STAGING_MIN_AGE_SECONDS or not candidate.is_dir():
                        continue
                    remove_owned_save_tree(candidate)
                    continue

                for manifest_stage in candidate.iterdir():
                    if not _MANIFEST_STAGE_RE.fullmatch(manifest_stage.name):
                        continue
                    try:
                        metadata = manifest_stage.lstat()
                        if now - metadata.st_mtime < _STAGING_MIN_AGE_SECONDS or manifest_stage.is_symlink():
                            continue
                        resolved = manifest_stage.resolve(strict=False)
                        if resolved.parent != stage_parent or not manifest_stage.is_file():
                            continue
                        manifest_stage.unlink()
                    except (FileNotFoundError, OSError):
                        continue
            except (FileNotFoundError, OSError):
                continue

    def _new_id(self):
        stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
        return 'snap-{}-{}'.format(stamp, uuid.uuid4().hex[:8])

    def _path_for_id(self, snapshot_id, require_exists=True):
        if not isinstance(snapshot_id, str) or not _SNAPSHOT_ID_RE.fullmatch(snapshot_id):
            raise ValueError('Snapshot ID is invalid.')
        self._ensure_parent()
        path = self.snapshots / snapshot_id
        if path.resolve(strict=False).parent != self.snapshots.resolve(strict=False):
            raise SaveSnapshotError('Snapshot path is unsafe.')
        if require_exists:
            if path.is_symlink():
                raise SaveSnapshotError('Snapshot path is unsafe.')
            if not path.exists():
                raise SaveNotFoundError('Snapshot does not exist.')
            if not path.is_dir():
                raise SaveSnapshotError('Snapshot does not exist or is unsafe.')
        return path

    def _inventory_path_for_id(self, snapshot_id):
        """Resolve one displayed inventory directory, including invalid rows."""
        if (
            not isinstance(snapshot_id, str)
            or not snapshot_id.startswith('snap-')
            or '/' in snapshot_id
            or '\\' in snapshot_id
            or snapshot_id in ('.', '..')
        ):
            raise ValueError('Snapshot ID is invalid.')

        self._ensure_parent()
        data_root = self.data_root.resolve(strict=False)
        snapshots = self.snapshots.resolve(strict=True)
        try:
            snapshots.relative_to(data_root)
        except ValueError as error:
            raise SaveSnapshotError('Snapshot storage escaped its data root.') from error

        # Only operate on directories that the inventory itself would expose;
        # this excludes symlinks, files, parent paths, and non-snap storage.
        path = self.snapshots / snapshot_id
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise SaveSnapshotError('Snapshot does not exist or is unsafe.')
        if not any(row['id'] == snapshot_id for row in self.list_snapshots()):
            raise SaveNotFoundError('Snapshot does not exist.')
        resolved = path.resolve(strict=True)
        if resolved.parent != snapshots or resolved == snapshots:
            raise SaveSnapshotError('Snapshot path is unsafe.')
        try:
            resolved.relative_to(data_root)
        except ValueError as error:
            raise SaveSnapshotError('Snapshot path escaped its data root.') from error
        return path, resolved

    def snapshot_folder(self, snapshot_id):
        _, resolved = self._inventory_path_for_id(snapshot_id)
        return str(resolved)

    def _normalize_sources(self, files):
        unique = {}
        for row in files:
            if not isinstance(row, ResolvedSaveFile):
                raise SaveSnapshotError('Snapshot source set is invalid.')
            if row.source_path.is_symlink() or not row.source_path.is_file():
                raise SaveSnapshotError('Snapshot source is missing or unsafe.')
            relative = _safe_relative(row.relative_path).as_posix()
            key = (row.root_id, relative)
            unique[key] = ResolvedSaveFile(row.root_id, relative, row.source_path)
        if not unique:
            raise SaveNotFoundError('No real save files were found.')
        return [unique[key] for key in sorted(unique)]

    def create_snapshot(
        self,
        resolver,
        hot=False,
        display_name=None,
        name_details=None,
        created_at=None,
        describe=None,
        *,
        origin="manual",
    ):
        if not callable(resolver):
            raise ValueError('Snapshot creation requires a resolver callback.')
        if type(hot) is not bool:
            raise ValueError('Snapshot hot flag must be boolean.')
        if not isinstance(origin, str) or origin not in _SNAPSHOT_ORIGINS:
            raise ValueError('Snapshot creation origin is invalid.')
        self._ensure_parent()
        snapshot_id = self._new_id()
        created_at = created_at or _local_timestamp()
        if not isinstance(created_at, str) or not created_at or '+' in created_at or created_at.endswith('Z'):
            raise ValueError('Snapshot createdAt must be a local timestamp without timezone.')
        explicit_name = _validate_display_name(display_name) if display_name is not None else None
        explicit_details = _validate_name_details(name_details) if name_details is not None else None
        attempts = 4 if hot else 1

        for attempt in range(attempts):
            current = self._normalize_sources(resolver())
            described_name, described_details, described_localized = (None, [], {})
            naming_warning = ''
            if describe is not None:
                if not callable(describe):
                    raise ValueError('Snapshot describe callback must be callable.')
                try:
                    description = describe(tuple(current), created_at)
                    if not isinstance(description, (tuple, list)) or len(description) not in (2, 3):
                        raise ValueError(
                            'Snapshot describe callback must return (name, details[, localizedPresentation]).'
                        )
                    described_name, described_details = description[:2]
                    if described_name is not None:
                        described_name = _validate_display_name(described_name)
                    described_details = _validate_name_details(described_details)
                    described_localized = _validate_localized_presentation(
                        description[2] if len(description) == 3 else {}
                    )
                except Exception:
                    logging.exception('Snapshot provider presentation is invalid; using a timestamp name')
                    described_name, described_details, described_localized = (None, [], {})
                    naming_warning = 'provider_invalid'
            name = explicit_name
            if name is None:
                name = (
                    _validate_display_name(described_name)
                    if described_name is not None
                    else created_at.replace('T', ' ').replace(':', '-')
                )
            details = explicit_details if explicit_details is not None else _validate_name_details(described_details)
            localized_presentation = _validate_localized_presentation(described_localized)
            automatic_name = explicit_name is None and bool(localized_presentation)
            stage = Path(tempfile.mkdtemp(prefix='.snapshot-', dir=str(self.snapshots)))
            try:
                manifest_files = []
                copied_hashes = {}
                for row in current:
                    key = (row.root_id, row.relative_path)
                    before = _sha256(row.source_path)
                    destination = stage / 'files' / row.root_id / _safe_relative(row.relative_path)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    copy_owned_save_file(row.source_path, destination, sync=True)
                    if _sha256(destination) != before or _sha256(row.source_path) != before:
                        raise _SaveSnapshotRace('Save changed while copying.')
                    copied_hashes[key] = before
                    manifest_files.append(
                        {
                            'rootId': row.root_id,
                            'relativePath': row.relative_path,
                            'sha256': before,
                            'size': destination.stat().st_size,
                        }
                    )

                after = self._normalize_sources(resolver())
                if [(row.root_id, row.relative_path) for row in after] != [
                    (row.root_id, row.relative_path) for row in current
                ]:
                    raise _SaveSnapshotRace('Save file set changed while snapshotting.')
                for row in after:
                    if _sha256(row.source_path) != copied_hashes[(row.root_id, row.relative_path)]:
                        raise _SaveSnapshotRace('Save changed while verifying snapshot.')

                manifest = {
                    'schemaVersion': _SCHEMA_VERSION,
                    'origin': origin,
                    'protected': origin != 'automaticPreEdit' or explicit_name is not None,
                    'retentionEligible': False,
                    'createdAtNs': str(time.time_ns()),
                    'snapshotId': snapshot_id,
                    'gameId': self.game_id,
                    'createdAt': created_at,
                    'displayName': name,
                    'nameDetails': details,
                    'automaticName': automatic_name,
                    'localizedPresentation': localized_presentation,
                    'namingWarning': naming_warning,
                    'hot': hot,
                    'files': manifest_files,
                }
                manifest_path = stage / 'manifest.json'
                with manifest_path.open('w', encoding='utf-8', newline='') as handle:
                    json.dump(manifest, handle, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False)
                    handle.write('\n')
                    handle.flush()
                    os.fsync(handle.fileno())

                final = self._path_for_id(snapshot_id, require_exists=False)
                os.replace(stage, final)
                stage = None
                return self._row(final, manifest, valid=True)
            except _SaveSnapshotRace as error:
                if not hot or attempt + 1 >= attempts:
                    message = (
                        'Save changed during snapshot creation.'
                        if not hot
                        else 'Save did not become stable during hot backup.'
                    )
                    raise SaveSnapshotBusyError(message) from error
                time.sleep(0.08 * (attempt + 1))
            finally:
                if stage is not None:
                    try:
                        remove_owned_save_tree(stage)
                    except OSError:
                        logging.exception('Snapshot staging cleanup failed: %s', stage)

        raise SaveSnapshotError('Snapshot creation failed.')

    def _read_manifest(self, root, *, capture_contents=False):
        manifest_path = root / 'manifest.json'
        if manifest_path.is_symlink() or not manifest_path.is_file():
            raise SaveSnapshotError('Snapshot manifest is missing or unsafe.')
        try:
            manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
        except (OSError, ValueError) as error:
            raise SaveSnapshotError('Snapshot manifest cannot be read.') from error
        if not isinstance(manifest, dict):
            raise SaveSnapshotError('Snapshot manifest must be an object.')
        if manifest.get('schemaVersion') != _SCHEMA_VERSION:
            raise SaveSnapshotError('Snapshot schema version is unsupported.')
        if manifest.get('snapshotId') != root.name or manifest.get('gameId') != self.game_id:
            raise SaveSnapshotError('Snapshot identity does not match its location.')
        if not isinstance(manifest.get('createdAt'), str) or not manifest['createdAt']:
            raise SaveSnapshotError('Snapshot createdAt is invalid.')
        _validate_display_name(manifest.get('displayName'))
        manifest['nameDetails'] = _validate_name_details(manifest.get('nameDetails', []))
        manifest['localizedPresentation'] = _validate_localized_presentation(manifest.get('localizedPresentation', {}))
        manifest['automaticName'] = manifest.get('automaticName', False)
        if manifest.get('namingWarning', '') not in ('', 'provider_invalid'):
            raise SaveSnapshotError('Snapshot naming warning is invalid.')
        if type(manifest['automaticName']) is not bool:
            raise SaveSnapshotError('Snapshot automaticName flag is invalid.')
        if manifest['automaticName'] and not manifest['localizedPresentation']:
            raise SaveSnapshotError('Snapshot automatic name has no localized presentation.')
        if type(manifest.get('hot')) is not bool:
            raise SaveSnapshotError('Snapshot hot flag is invalid.')
        manifest['origin'] = manifest.get('origin', 'unclassified')
        manifest['protected'] = manifest.get('protected', True)
        manifest['retentionEligible'] = manifest.get('retentionEligible', False)
        if (
            not isinstance(manifest['origin'], str)
            or manifest['origin'] not in _SNAPSHOT_ORIGINS
            or type(manifest['protected']) is not bool
        ):
            raise SaveSnapshotError('Snapshot origin/protection metadata is invalid.')
        if type(manifest['retentionEligible']) is not bool or (
            manifest['retentionEligible'] and manifest['origin'] != 'automaticPreEdit'
        ):
            raise SaveSnapshotError('Snapshot retention metadata is invalid.')
        if 'createdAtNs' in manifest and (
            not isinstance(manifest['createdAtNs'], str) or not manifest['createdAtNs'].isdigit()
        ):
            raise SaveSnapshotError('Snapshot creation order is invalid.')
        files = manifest.get('files')
        if not isinstance(files, list) or not files:
            raise SaveSnapshotError('Snapshot file manifest is empty or invalid.')

        expected = {}
        for item in files:
            if not isinstance(item, dict):
                raise SaveSnapshotError('Snapshot file manifest is invalid.')
            root_id = item.get('rootId')
            relative = item.get('relativePath')
            digest = item.get('sha256')
            size = item.get('size')
            if not isinstance(root_id, str) or not root_id:
                raise SaveSnapshotError('Snapshot root ID is invalid.')
            relative_path = _safe_relative(relative).as_posix()
            if not isinstance(digest, str) or not _SHA256_RE.fullmatch(digest):
                raise SaveSnapshotError('Snapshot SHA-256 is invalid.')
            if type(size) is not int or size < 0:
                raise SaveSnapshotError('Snapshot file size is invalid.')
            key = (root_id, relative_path)
            if key in expected:
                raise SaveSnapshotError('Snapshot file manifest contains duplicates.')
            expected[key] = (digest, size, relative)

        files_root = root / 'files'
        if files_root.is_symlink() or not files_root.is_dir():
            raise SaveSnapshotError('Snapshot files directory is missing or unsafe.')
        actual = {}
        for item in files_root.rglob('*'):
            if item.is_symlink():
                raise SaveSnapshotError('Snapshot contains a symbolic link.')
            if not item.is_file():
                continue
            if item.name == '.DS_Store':
                continue
            relative_to_files = item.relative_to(files_root)
            if len(relative_to_files.parts) < 2:
                raise SaveSnapshotError('Snapshot file is missing a root ID.')
            root_id = relative_to_files.parts[0]
            relative_path = Path(*relative_to_files.parts[1:]).as_posix()
            actual[(root_id, relative_path)] = item
        if set(actual) != set(expected):
            raise SaveSnapshotError('Snapshot file set does not match its manifest.')
        contents = {}
        for key, (digest, size, relative) in expected.items():
            path = actual[key]
            if capture_contents:
                source = ResolvedSaveFile(key[0], key[1], path)
                raw = read_resolved_save_file(root, source)
                observed = hashlib.sha256(raw).hexdigest()
                if len(raw) != size or observed != digest:
                    raise SaveSnapshotError('Snapshot file failed integrity verification.')
                # Canonical paths locate the file; its manifest spelling remains
                # the source identity presented by source_files().
                contents[(key[0], relative)] = raw
            elif path.stat().st_size != size or _sha256(path) != digest:
                raise SaveSnapshotError('Snapshot file failed integrity verification.')
        return (manifest, contents) if capture_contents else manifest

    def load_verified_snapshot(self, snapshot_id):
        root = self._path_for_id(snapshot_id).resolve()
        return {'root': root, 'manifest': self._read_manifest(root)}

    def load_verified_snapshot_with_contents(self, snapshot_id):
        """Verify one snapshot manifest and capture each authenticated member once."""
        root = self._path_for_id(snapshot_id).resolve()
        manifest, contents = self._read_manifest(root, capture_contents=True)
        return {'root': root, 'manifest': manifest, 'contents': contents}

    def read_source_file(self, snapshot_id, root_id, relative_path):
        verified = self.load_verified_snapshot(snapshot_id)
        matches = [
            item
            for item in verified['manifest']['files']
            if (item['rootId'], item['relativePath']) == (root_id, relative_path)
        ]
        if len(matches) != 1:
            raise SaveSnapshotError('Snapshot source is missing or ambiguous.')
        item = matches[0]
        path = verified['root'] / 'files' / root_id / _safe_relative(relative_path)
        if path.is_symlink() or not path.is_file():
            raise SaveSnapshotError('Snapshot source is unsafe.')
        try:
            path.resolve().relative_to(verified['root'])
        except ValueError as error:
            raise SaveSnapshotError('Snapshot source escaped its contained storage.') from error
        source = ResolvedSaveFile(root_id, relative_path, path)
        try:
            raw = read_resolved_save_file(verified['root'], source)
        except SaveResolutionError as error:
            raise SaveSnapshotError('Snapshot source is missing or unsafe.') from error
        if len(raw) != item['size'] or hashlib.sha256(raw).hexdigest() != item['sha256']:
            raise SaveSnapshotError('Snapshot source changed after verification.')
        return source, raw

    def _row(self, root, manifest, valid, error=''):
        name = root.name
        created_at = ''
        file_count = 0
        name_details = []
        localized_presentation = {}
        automatic_name = False
        hot = False

        if isinstance(manifest, dict):
            candidate_name = manifest.get('displayName')
            try:
                name = _validate_display_name(candidate_name)
            except ValueError:
                pass

            candidate_created_at = manifest.get('createdAt')
            if isinstance(candidate_created_at, str):
                created_at = candidate_created_at

            files = manifest.get('files')
            if isinstance(files, list):
                file_count = len(files)

            candidate_hot = manifest.get('hot')
            if type(candidate_hot) is bool:
                hot = candidate_hot

            if valid:
                name_details = _validate_name_details(manifest.get('nameDetails', []))
                localized_presentation = _validate_localized_presentation(manifest.get('localizedPresentation', {}))
                automatic_name = manifest.get('automaticName', False) is True

        return {
            'id': root.name,
            'name': name,
            'createdAt': created_at,
            'fileCount': file_count,
            'origin': manifest.get('origin', 'unclassified') if valid else 'unclassified',
            'protected': manifest.get('protected', True) if valid else True,
            'retentionEligible': manifest.get('retentionEligible', False) if valid else False,
            'createdAtNs': manifest.get('createdAtNs', '0') if valid else '0',
            'storageBytes': self.storage_bytes(root),
            'nameDetails': name_details,
            'automaticName': automatic_name,
            'localizedPresentation': localized_presentation,
            'namingWarning': manifest.get('namingWarning', '') if valid else '',
            'hot': hot,
            'path': str(root.resolve()),
            'valid': valid,
            'error': error,
        }

    def list_snapshots(self):
        self._ensure_parent()
        self._reclaim_stale_staging()
        rows = []
        for root in sorted(self.snapshots.glob('snap-*'), reverse=True):
            if root.is_symlink() or not root.is_dir():
                continue
            manifest = None
            manifest_path = root / 'manifest.json'
            if not manifest_path.is_symlink() and manifest_path.is_file():
                try:
                    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
                except (OSError, ValueError):
                    manifest = None
            try:
                verified = self._read_manifest(root)
                rows.append(self._row(root, verified, valid=True))
            except (SaveSnapshotError, ValueError, OSError) as error:
                rows.append(self._row(root, manifest, valid=False, error=str(error)))
        return rows

    @staticmethod
    def storage_bytes(root):
        """Logical bytes of contained directory entries, without following links.

        Include the manifest and invalid/unlisted files, not a manifest's claimed
        sizes. A permission/read failure is unknown size, never reported as zero.
        """

        def unreadable(error):
            raise error

        try:
            if Path(root).is_symlink() or not Path(root).is_dir():
                return None
            total = 0
            for parent, directories, files in os.walk(root, followlinks=False, onerror=unreadable):
                for name in list(directories):
                    path = Path(parent) / name
                    if path.is_symlink():
                        total += path.lstat().st_size
                        directories.remove(name)
                for name in files:
                    total += (Path(parent) / name).lstat().st_size
            return total
        except OSError:
            return None

    def _update_metadata(self, snapshot_id, mutate):
        verified = self.load_verified_snapshot(snapshot_id)
        root = verified['root']
        manifest = dict(verified['manifest'])
        mutate(manifest)
        fd, temp_name = tempfile.mkstemp(prefix='.manifest-', suffix='.json', dir=str(root))
        try:
            with os.fdopen(fd, 'w', encoding='utf-8', newline='') as handle:
                json.dump(manifest, handle, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False)
                handle.write('\n')
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temp_name, root / 'manifest.json')
        finally:
            try:
                Path(temp_name).unlink()
            except FileNotFoundError:
                pass
        return self._row(root, manifest, valid=True)

    def rename_snapshot(self, snapshot_id, display_name):
        name = _validate_display_name(display_name)

        def rename(manifest):
            manifest['displayName'] = name
            manifest['automaticName'] = False
            manifest['protected'] = True

        return self._update_metadata(snapshot_id, rename)

    def protect_snapshot(self, snapshot_id, protected):
        if type(protected) is not bool:
            raise ValueError('Snapshot protection must be boolean.')

        def protect(manifest):
            if manifest['origin'] != 'automaticPreEdit':
                raise ValueError('Only automatic pre-edit backups participate in retention.')
            manifest['protected'] = protected

        return self._update_metadata(snapshot_id, protect)

    def confirm_pre_edit(self, snapshot_id):
        # Creation starts ineligible. A crash, failed Apply, or failed metadata
        # update leaves those recovery bytes permanently outside eviction.
        def confirm(manifest):
            if manifest['origin'] != 'automaticPreEdit':
                raise SaveSnapshotError('Successful edit backup has an unexpected origin.')
            manifest['retentionEligible'] = True

        return self._update_metadata(snapshot_id, confirm)

    def delete_snapshot(self, snapshot_id):
        root, _ = self._inventory_path_for_id(snapshot_id)
        path = str(root.resolve())
        shutil.rmtree(root)
        if root.exists():
            raise SaveSnapshotError('Snapshot deletion failed.')
        return {'deleted': True, 'id': snapshot_id, 'path': path}
