"""Generic recoverable lifecycle for game-owned structured save documents.

Core owns physical source/target identity, pinned digests, candidate staging,
verified replacement, baseline advancement and terminal recovery evidence.
Game adapters supply a structured codec and retain save eligibility and meaning.
There is deliberately no apply-bytes entrypoint.
"""

from __future__ import annotations

import inspect
import logging
import os
import stat
import tempfile
import uuid
from collections import OrderedDict
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
from typing import TYPE_CHECKING, Any, Generic, Optional, Protocol, TypeVar, cast

from .errors import PresentableError
from .save_resolution import ResolvedSaveFile
from .save_restore import SaveTargetChangedError

if TYPE_CHECKING:
    from .save_service import CoreSaveService

_Document = TypeVar("_Document")
_Workspace = TypeVar("_Workspace", bound="SaveEditorWorkspaceProtocol")


def _sha256_file(path: Path) -> str:
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as handle:
        before = os.fstat(handle.fileno())
        if not stat.S_ISREG(before.st_mode):
            raise ValueError("Save Editor target is not a regular file.")
        digest = sha256()
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
        after = os.fstat(handle.fileno())
        if (before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
            after.st_ino,
            after.st_size,
            after.st_mtime_ns,
            after.st_ctime_ns,
        ):
            raise ValueError("Save Editor target changed while its version was being captured.")
        return digest.hexdigest()


class StructuredSaveEligibilityProtocol(Protocol):
    """Protocol for game-owned save member eligibility predicates."""

    def editor_files(self, files: Sequence[ResolvedSaveFile]) -> Sequence[Mapping[str, Any]]: ...
    def is_source(self, relative_path: str) -> bool: ...


class SaveEditorWorkspaceProtocol(Protocol):
    """Minimum lifecycle surface managed by Core's workspace registry."""

    identifier: str
    baseline_generation: str

    def summary(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...
    def set_target(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...


class FullSaveEditorWorkspaceProtocol(SaveEditorWorkspaceProtocol, Protocol):
    """Extended workspace surface for standard Save Editor query and mutation dispatch."""

    def query(self, **kwargs: Any) -> dict[str, Any]: ...
    def detail(self, entry_id: str, language: Any = "en") -> dict[str, Any]: ...
    def stage(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...
    def unstage(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...
    def review(self, language: Any = "en") -> dict[str, Any]: ...
    def cancel(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...
    def apply(self, *args: Any, **kwargs: Any) -> dict[str, Any]: ...


def _as_dict_result(value: object, command: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise TypeError(f"Save Editor operation {command!r} must return a mapping.")
    return value


class StructuredSaveCodec(Protocol[_Document]):
    """Game-owned adapter for one structured save document format."""

    def decode(self, payload: bytes) -> _Document:
        """Decode bytes into the game's structured document type."""
        ...

    def encode(self, document: _Document) -> bytes:
        """Encode only the game's structured document type."""
        ...

    def load(self, path: Path) -> _Document:
        """Reload the installed physical document through the game codec."""
        ...


class StructuredSaveEditValidationError(PresentableError, ValueError):
    """A structured candidate did not survive the game's codec validation."""

    def __init__(self, message: str) -> None:
        super().__init__("invalid_request", "host.save.error.failed", diagnostic=message, message=message)


@dataclass(frozen=True)
class _PreparedSaveCandidate(Generic[_Document]):
    document: _Document
    encoded: bytes


class SaveEditorRequestError(PresentableError, ValueError):
    """Invalid Save Editor request, state, or baseline carrying a Host presentation key."""

    def __init__(
        self,
        code: str,
        presentation: str,
        diagnostic: str,
        *,
        arguments: Sequence[object] = (),
    ) -> None:
        super().__init__(
            code,
            presentation,
            diagnostic=diagnostic,
            arguments=arguments,
            message=diagnostic,
        )


class StructuredSaveEditRecoveryError(PresentableError, ValueError):
    """A prior uncertain Apply locks this session until recovery is inspected."""

    code = "rollback_failed"

    def __init__(self, recovery_paths: Iterable[str]) -> None:
        self.recovery_paths = tuple(recovery_paths)
        if self.recovery_paths:
            display = "\n".join(self.recovery_paths)
            diagnostic = (
                "A previous structured Save Editor Apply could not be rolled back. "
                "Recovery evidence was preserved at: " + display
            )
            super().__init__(
                self.code,
                "host.save.error.rollbackFailed",
                diagnostic=diagnostic,
                arguments=(display,),
                recovery_path=display,
                message=diagnostic,
            )
        else:
            diagnostic = (
                "A previous structured Save Editor Apply has unresolved recovery evidence; "
                "the recovery location could not be inspected."
            )
            super().__init__(self.code, "host.save.error.recoveryUnresolved", diagnostic=diagnostic, message=diagnostic)


class StructuredSaveEditWorkspaceLimitError(PresentableError, ValueError):
    """All open Save Editor workspace slots are pinned by staged edits or unresolved recovery."""

    code = "workspace_limit"

    def __init__(self) -> None:
        diagnostic = (
            "Save Editor open workspace limit reached while existing workspaces have "
            "unsaved edits or unresolved recovery. Close an existing Save Editor window first."
        )
        super().__init__(
            self.code,
            "host.save.error.workspaceLimit",
            diagnostic=diagnostic,
            message=diagnostic,
        )


@dataclass(frozen=True)
class StructuredSaveEligibility:
    """Game-owned save file eligibility, source validation, and default-source selection."""

    editor_files: Callable[..., list[dict[str, Any]]]
    is_source: Callable[[str], bool]
    default_source: Optional[Callable[[Sequence[ResolvedSaveFile]], Optional[dict[str, str]]]] = None
    target_files: Optional[Callable[..., list[dict[str, Any]]]] = None
    is_source_file: Optional[Callable[[ResolvedSaveFile], bool]] = None


class StructuredSaveEditSession(Generic[_Document]):
    """One pinned structured source and explicit physical replacement target."""

    __slots__ = (
        "_save_service",
        "_codec",
        "_source_file",
        "_source_identity",
        "_target",
        "_eligibility",
        "_source_metadata",
        "_source_sha256",
        "_live_source_path",
        "_live_source_version",
        "_target_sha256",
        "_document",
        "_recovery_paths",
        "_recovery_unresolved",
    )

    def __init__(
        self,
        save_service: CoreSaveService,
        codec: StructuredSaveCodec[_Document],
        source_file: ResolvedSaveFile,
        source_identity: dict[str, str],
        source_sha256: str,
        document: _Document,
        *,
        eligibility: Optional[StructuredSaveEligibilityProtocol] = None,
        source_metadata: Optional[Mapping[str, str]] = None,
    ) -> None:
        self._save_service = save_service
        self._codec = codec
        self._source_file = source_file
        self._source_identity = dict(source_identity)
        self._target: Optional[ResolvedSaveFile] = None
        self._target_sha256: Optional[str] = None
        self._eligibility = eligibility
        self._source_metadata = dict(source_metadata) if source_metadata is not None else dict(source_identity)
        self._source_sha256 = source_sha256
        self._live_source_path = (
            source_file.source_path.resolve() if self._source_metadata.get("kind") == "currentFile" else None
        )
        self._live_source_version = source_sha256
        self._document = document
        self._recovery_paths: tuple[str, ...] = ()
        self._recovery_unresolved = False

    @classmethod
    def open(
        cls,
        save_service: CoreSaveService,
        source_identity: object,
        codec: StructuredSaveCodec[_Document],
        *,
        snapshot_id: Optional[str] = None,
        target: object = None,
        eligibility: Optional[StructuredSaveEligibilityProtocol] = None,
        source_metadata: Optional[Mapping[str, str]] = None,
    ) -> StructuredSaveEditSession[_Document]:
        identity = cls._identity(source_identity, "source")
        selected, raw = save_service.read_source_file(
            identity["rootId"],
            identity["relativePath"],
            snapshot_id,
        )
        document = codec.decode(raw)
        effective_metadata = (
            dict(source_metadata)
            if source_metadata is not None
            else {
                "kind": "managedBackup" if snapshot_id is not None else "currentFile",
                **identity,
            }
        )
        session = cls(
            save_service,
            codec,
            selected,
            identity,
            sha256(raw).hexdigest(),
            document,
            eligibility=eligibility,
            source_metadata=effective_metadata,
        )
        if target is not None:
            session.set_target(target)
        return session

    @staticmethod
    def _eligible_target_identities(
        save_service: CoreSaveService, eligibility: StructuredSaveEligibilityProtocol
    ) -> list[dict[str, str]]:
        target_files_fn = getattr(eligibility, "target_files", None)
        files_fn = target_files_fn if callable(target_files_fn) else getattr(eligibility, "editor_files", None)
        if not callable(files_fn):
            raise TypeError("Save eligibility must expose callable editor_files or target_files.")
        return [
            {"rootId": str(row["rootId"]), "relativePath": str(row["relativePath"])}
            for row in files_fn(save_service.resolved_files())
        ]

    @classmethod
    def open_selected(
        cls,
        save_service: CoreSaveService,
        codec: StructuredSaveCodec[_Document],
        eligibility: StructuredSaveEligibilityProtocol,
        *,
        source: Optional[Mapping[str, Any]] = None,
        relative_path: Optional[str] = None,
        root_id: Optional[str] = None,
        snapshot_id: Optional[str] = None,
        target: Optional[Mapping[str, Any]] = None,
        default_target: bool = False,
    ) -> StructuredSaveEditSession[_Document]:
        is_source_fn = getattr(eligibility, "is_source", None)
        if not callable(is_source_fn):
            raise TypeError("Save eligibility must expose callable is_source.")

        if source is not None:
            checked_source = (
                cls._identity(dict(source), "source")
                if isinstance(source, Mapping)
                else cls._identity(source, "source")
            )
            selected_root: Optional[str] = checked_source["rootId"]
            selected_path = checked_source["relativePath"]
        elif relative_path is not None:
            if not isinstance(relative_path, str) or not relative_path:
                raise ValueError("Save Editor source must identify one save file.")
            selected_root = root_id
            selected_path = relative_path
        else:
            default_fn = getattr(eligibility, "default_source", None)
            default_choice: Optional[Mapping[str, str]] = (
                default_fn(save_service.source_files(snapshot_id)) if callable(default_fn) else None
            )
            if default_choice is None:
                raise ValueError("Save Editor requires an explicit supported source file.")
            checked_default = cls._identity(dict(default_choice), "source")
            selected_root = checked_default["rootId"]
            selected_path = checked_default["relativePath"]

        if not is_source_fn(selected_path):
            raise ValueError("Save Editor source is not a supported structured save.")

        matches = [
            row
            for row in save_service.source_files(snapshot_id)
            if row.relative_path == selected_path and (selected_root is None or row.root_id == selected_root)
        ]
        if len(matches) != 1:
            raise ValueError("Save Editor source is missing or ambiguous.")

        matched = matches[0]
        is_source_file_fn = getattr(eligibility, "is_source_file", None)
        if callable(is_source_file_fn) and not is_source_file_fn(matched):
            raise SaveEditorRequestError(
                "invalid_request",
                "host.saveEditor.invalidValue",
                "Save Editor source is not a supported structured save.",
            )
        identity = {"rootId": matched.root_id, "relativePath": matched.relative_path}
        source_metadata: dict[str, str] = {"kind": "managedBackup" if snapshot_id is not None else "currentFile"}
        if snapshot_id is not None:
            source_metadata["snapshotId"] = snapshot_id
        source_metadata.update(identity)

        selected_target: Optional[dict[str, str]] = None
        if target is not None:
            selected_target = cls._identity(dict(target) if isinstance(target, Mapping) else target, "target")
            if selected_target not in cls._eligible_target_identities(save_service, eligibility):
                raise ValueError("Save Editor target is missing or unsupported.")
        elif default_target:
            if identity in cls._eligible_target_identities(save_service, eligibility):
                selected_target = dict(identity)

        return cls.open(
            save_service,
            identity,
            codec,
            snapshot_id=snapshot_id,
            target=selected_target,
            eligibility=eligibility,
            source_metadata=source_metadata,
        )

    @staticmethod
    def _identity(identity: object, role: str) -> dict[str, str]:
        if (
            not isinstance(identity, dict)
            or set(identity) != {"rootId", "relativePath"}
            or not isinstance(identity["rootId"], str)
            or not identity["rootId"]
            or not isinstance(identity["relativePath"], str)
            or not identity["relativePath"]
        ):
            raise ValueError("Structured Save Editor {} must identify one physical save file.".format(role))
        return {"rootId": identity["rootId"], "relativePath": identity["relativePath"]}

    def _resolve_target(self, identity: object) -> ResolvedSaveFile:
        selected = self._identity(identity, "target")
        if self._eligibility is not None:
            if selected not in self._eligible_target_identities(self._save_service, self._eligibility):
                raise ValueError("Save Editor target is missing or unsupported.")
        matches = [
            row
            for row in self._save_service.resolved_files()
            if (row.root_id, row.relative_path) == (selected["rootId"], selected["relativePath"])
        ]
        if len(matches) != 1:
            raise ValueError("Structured Save Editor target is missing or ambiguous.")
        row = matches[0]
        try:
            physical_path = row.source_path.resolve(strict=True)
        except OSError as error:
            raise ValueError("Structured Save Editor target is no longer available.") from error
        return ResolvedSaveFile(row.root_id, row.relative_path, physical_path)

    @property
    def document(self) -> _Document:
        return self._document

    @property
    def source(self) -> dict[str, str]:
        return dict(self._source_metadata)

    @property
    def source_identity(self) -> dict[str, str]:
        return dict(self._source_identity)

    @property
    def source_sha256(self) -> str:
        return self._source_sha256

    @property
    def target_sha256(self) -> Optional[str]:
        return self._target_sha256

    @property
    def target(self) -> Optional[dict[str, str]]:
        if self._target is None:
            return None
        return {
            "rootId": self._target.root_id,
            "relativePath": self._target.relative_path,
        }

    @property
    def relative_path(self) -> str:
        return self._target.relative_path if self._target is not None else self._source_file.relative_path

    @property
    def recovery_path(self) -> Optional[str]:
        return self._recovery_paths[0] if len(self._recovery_paths) == 1 else None

    @property
    def recovery_paths(self) -> tuple[str, ...]:
        return self._recovery_paths

    @property
    def recovery_unresolved(self) -> bool:
        return self._recovery_unresolved

    def _read_recovery_paths(self, target: Optional[ResolvedSaveFile]) -> tuple[str, ...]:
        records = self._save_service.recovery_targets(target)
        if not isinstance(records, (list, tuple)):
            raise RuntimeError("Core Save returned invalid recovery evidence.")
        paths: set[str] = set()
        for record in records:
            if not isinstance(record, Mapping):
                raise RuntimeError("Core Save returned invalid recovery evidence.")
            path = record.get("recoveryPath")
            if not isinstance(path, str) or not path:
                raise RuntimeError("Core Save returned invalid recovery evidence.")
            paths.add(path)
        return tuple(sorted(paths))

    def _targets_live_source(self, target: ResolvedSaveFile) -> bool:
        return self._live_source_path is not None and (
            target.source_path == self._live_source_path
            or (
                target.root_id == self._source_identity["rootId"]
                and target.relative_path == self._source_identity["relativePath"]
            )
        )

    @staticmethod
    def _live_source_changed_error() -> SaveTargetChangedError:
        return SaveTargetChangedError(
            "The live save source changed after it was loaded for editing.",
            presentation_key="host.saveEditor.sourceChanged",
        )

    def set_target(self, identity: object) -> Optional[dict[str, str]]:
        target = self._resolve_target(identity)
        target_sha256 = _sha256_file(target.source_path)
        if self._targets_live_source(target) and (
            target.source_path != self._live_source_path or target_sha256 != self._live_source_version
        ):
            raise self._live_source_changed_error()
        recovery_paths = self._read_recovery_paths(target)
        self._target = target
        self._target_sha256 = target_sha256
        self._recovery_paths = recovery_paths
        self._recovery_unresolved = bool(recovery_paths)
        return self.target

    def restore_target(self, identity: Optional[Mapping[str, str]], target_sha256: Optional[str]) -> None:
        """Restore the previously confirmed target and its original version pin."""
        if identity is None:
            self._target = None
            self._target_sha256 = None
            self._recovery_paths = ()
            self._recovery_unresolved = False
            return
        target = self._resolve_target(identity)
        if not isinstance(target_sha256, str) or len(target_sha256) != 64:
            raise ValueError("Previous Save Editor target version is invalid.")
        recovery_paths = self._read_recovery_paths(target)
        self._target = target
        self._target_sha256 = target_sha256
        self._recovery_paths = recovery_paths
        self._recovery_unresolved = bool(recovery_paths)

    def _encode(self, document: _Document) -> bytes:
        payload = self._codec.encode(document)
        if type(payload) is not bytes:
            raise TypeError("Structured save codec must return bytes.")
        return payload

    def _record_recovery(self, paths: Iterable[str]) -> None:
        self._recovery_paths = tuple(sorted(set(paths)))
        self._recovery_unresolved = True

    def _capture_recovery_after_failure(self, error: BaseException) -> None:
        inspected = False
        try:
            paths = self._read_recovery_paths(self._target)
            self._recovery_paths = paths
            self._recovery_unresolved = bool(paths)
            inspected = True
        except BaseException:
            # If terminal evidence cannot be inspected after a transaction
            # interruption, the session must not permit another Apply.
            self._record_recovery(())
        if not inspected and isinstance(error, PresentableError) and error.recovery_path is not None:
            self._record_recovery((error.recovery_path,))

    def _require_resolved(self) -> None:
        if self._recovery_unresolved:
            raise StructuredSaveEditRecoveryError(self._recovery_paths)

    def _require_apply_target(self, allow_running: bool) -> ResolvedSaveFile:
        if type(allow_running) is not bool:
            raise ValueError("allow_running must be boolean.")
        self._require_resolved()
        if self._target is None or self._target_sha256 is None:
            raise ValueError("Save Editor requires an explicitly selected physical write target.")
        return self._target

    def _prepare_candidate(self, candidate: _Document) -> _PreparedSaveCandidate[_Document]:
        encoded = self._encode(candidate)
        normalized = self._codec.decode(encoded)
        if self._encode(normalized) != encoded:
            raise StructuredSaveEditValidationError(
                "Save codec output is not stable after decode; review cannot verify the installed result."
            )
        return _PreparedSaveCandidate(normalized, encoded)

    def apply(self, candidate: _Document, *, allow_running: bool = False) -> dict[str, object]:
        target = self._require_apply_target(allow_running)
        prepared = self._prepare_candidate(candidate)
        return self._install_candidate(prepared.document, prepared.encoded, target, allow_running=allow_running)

    def _apply_prepared_candidate(
        self, candidate: _PreparedSaveCandidate[_Document], *, allow_running: bool
    ) -> dict[str, object]:
        target = self._require_apply_target(allow_running)
        return self._install_candidate(candidate.document, candidate.encoded, target, allow_running=allow_running)

    def _install_candidate(
        self, candidate: _Document, encoded: bytes, target: ResolvedSaveFile, *, allow_running: bool
    ) -> dict[str, object]:
        encoded_sha256 = sha256(encoded).hexdigest()
        targets_live_source = self._targets_live_source(target)
        target_sha256 = self._target_sha256
        if target_sha256 is None:
            raise ValueError("Save Editor requires an explicitly selected physical write target.")
        if encoded_sha256 == target_sha256:
            try:
                current = self._resolve_target(self.target)
                unchanged = current == target and _sha256_file(current.source_path) == target_sha256
            except (FileNotFoundError, ValueError):
                unchanged = False
            if not unchanged:
                self.restore_target(None, None)
                if targets_live_source:
                    raise self._live_source_changed_error()
                raise SaveTargetChangedError("Save target changed after it was selected for editing.")
            raise ValueError("Save Editor document has no changes to apply.")

        target_path = Path(target.source_path)
        key = (target.root_id, target.relative_path)
        temporary = tempfile.TemporaryDirectory(prefix="mgt-structured-save-edit-")
        try:
            staged = Path(temporary.name) / target_path.name
            with staged.open("wb") as handle:
                handle.write(encoded)
                handle.flush()
                os.fsync(handle.fileno())

            replacement = ResolvedSaveFile(
                target.root_id,
                target.relative_path,
                staged,
            )

            def verify_installed() -> None:
                installed = self._codec.load(target_path)
                if self._encode(installed) != encoded:
                    raise StructuredSaveEditValidationError(
                        "Installed structured save did not round-trip to the edited document."
                    )

            expected_hashes = {key: target_sha256}
            try:
                result = self._save_service.replace_files(
                    (replacement,),
                    expected_hashes,
                    post_install_verify=verify_installed,
                    expected_paths={key: target_path},
                    allow_running=allow_running,
                )
            except SaveTargetChangedError as error:
                self.restore_target(None, None)
                if targets_live_source:
                    raise self._live_source_changed_error() from error
                raise
            except BaseException as error:
                self._capture_recovery_after_failure(error)
                raise
            self._target_sha256 = encoded_sha256
            if targets_live_source:
                # Receipt provenance remains the source from which the editor opened.
                self._live_source_version = encoded_sha256
            self._document = candidate
        except BaseException:
            try:
                temporary.cleanup()
            except OSError:
                logging.exception('Failed Save Editor staging cleanup: %s', temporary.name)
            raise
        try:
            temporary.cleanup()
        except OSError:
            logging.exception('Save Editor staging cleanup failed after a verified edit: %s', temporary.name)
            result['maintenanceWarning'] = 'staging_cleanup_failed'
        return {
            "applied": True,
            "relativePath": target.relative_path,
            "runtimeReloaded": False,
            **result,
        }


DEFAULT_MAX_OPEN_SAVE_WORKSPACES = 8


class SaveEditorWorkspaceRegistry(Generic[_Workspace]):
    """Core registry owning open Save Editor workspaces, baselines, eviction, and standard routes."""

    STANDARD_COMMANDS = frozenset(
        {
            "inventory",
            "open",
            "close",
            "target",
            "query",
            "detail",
            "stage",
            "unstage",
            "review",
            "cancel",
            "apply",
            "save_editor_inventory",
            "save_editor_open",
            "save_editor_close",
            "save_editor_target",
            "save_editor_query",
            "save_editor_detail",
            "save_editor_stage",
            "save_editor_unstage",
            "save_editor_review",
            "save_editor_cancel",
            "save_editor_apply",
        }
    )

    def __init__(
        self,
        get_save_service: Callable[[], Optional[CoreSaveService]],
        *,
        inventory: Callable[[CoreSaveService, Optional[str]], dict[str, Any]],
        open_workspace: Callable[..., _Workspace],
        max_open: int = DEFAULT_MAX_OPEN_SAVE_WORKSPACES,
        unavailable_error: Optional[Callable[[], Exception]] = None,
        not_open_error: Optional[Callable[[object], Exception]] = None,
        stale_baseline_error: Optional[Callable[[], Exception]] = None,
    ) -> None:
        if type(max_open) is not int or max_open < 1:
            raise ValueError("max_open must be a positive integer.")
        self._get_save_service = get_save_service
        self._inventory = inventory
        self._open_workspace = open_workspace
        self._max_open = max_open
        self._unavailable_error = unavailable_error or (
            lambda: SaveEditorRequestError(
                "save_management_unavailable",
                "host.save.error.failed",
                "Save Editor save management is unavailable.",
            )
        )
        self._not_open_error = not_open_error or (
            lambda _identifier: SaveEditorRequestError(
                "invalid_request",
                "host.save.error.workspaceExpired",
                "Save Editor workspace is not open.",
            )
        )
        self._stale_baseline_error = stale_baseline_error or (
            lambda: SaveEditorRequestError(
                "stale_baseline",
                "host.saveEditor.staleBaseline",
                "Save Editor document baseline is stale; refresh before editing.",
            )
        )
        self._workspaces: OrderedDict[str, _Workspace] = OrderedDict()

    def _require_save_service(self) -> CoreSaveService:
        service = self._get_save_service()
        if service is None:
            raise self._unavailable_error()
        return service

    @staticmethod
    def _close_workspace(workspace: object) -> None:
        close_fn = getattr(workspace, "close", None)
        if callable(close_fn):
            close_fn()

    @staticmethod
    def _is_protected(workspace: object) -> bool:
        if getattr(workspace, "pending", None) or getattr(workspace, "_pending", None):
            return True
        if getattr(workspace, "recovery_unresolved", False):
            return True
        session = getattr(workspace, "session", None)
        if session is None:
            session = getattr(workspace, "_session", None)
        if session is not None and getattr(session, "recovery_unresolved", False):
            return True
        return False

    def clear(self) -> None:
        while self._workspaces:
            _identifier, workspace = self._workspaces.popitem(last=False)
            self._close_workspace(workspace)

    def __len__(self) -> int:
        return len(self._workspaces)

    def __contains__(self, identifier: object) -> bool:
        return isinstance(identifier, str) and identifier in self._workspaces

    def __getitem__(self, identifier: str) -> _Workspace:
        return self._workspaces[identifier]

    def get(self, identifier: str, default: Optional[_Workspace] = None) -> Optional[_Workspace]:
        return self._workspaces.get(identifier, default)

    def inventory(self, params: Optional[Mapping[str, Any]] = None) -> dict[str, Any]:
        service = self._require_save_service()
        raw_snapshot = params.get("snapshotId") if params is not None else None
        if raw_snapshot is not None and not isinstance(raw_snapshot, str):
            raise ValueError("Save Editor snapshot identity must be a string.")
        return self._inventory(service, raw_snapshot)

    def open(self, params: Optional[Mapping[str, Any]] = None, *, language: Any = None) -> dict[str, Any]:
        service = self._require_save_service()
        if len(self._workspaces) >= self._max_open and not any(
            not self._is_protected(existing) for existing in self._workspaces.values()
        ):
            raise StructuredSaveEditWorkspaceLimitError()
        raw = params or {}
        workspace = self._open_workspace(
            service,
            snapshot_id=raw.get("snapshotId"),
            source=raw.get("source"),
            target=raw.get("target"),
        )
        workspace_id = uuid.uuid4().hex
        baseline_generation = uuid.uuid4().hex
        workspace.identifier = workspace_id
        workspace.baseline_generation = baseline_generation
        try:
            if language is not None and self._accepts_kwarg(workspace.summary, "language"):
                summary = workspace.summary(language)
            else:
                summary = workspace.summary()
        except Exception:
            self._close_workspace(workspace)
            raise
        while len(self._workspaces) >= self._max_open:
            evict_id = next(
                (wid for wid, existing in self._workspaces.items() if not self._is_protected(existing)),
                None,
            )
            if evict_id is None:
                self._close_workspace(workspace)
                raise StructuredSaveEditWorkspaceLimitError()
            evicted = self._workspaces.pop(evict_id)
            self._close_workspace(evicted)

        self._workspaces[workspace_id] = workspace
        return summary

    def require(self, identifier: object) -> _Workspace:
        if not isinstance(identifier, str) or not identifier or identifier not in self._workspaces:
            raise self._not_open_error(identifier)
        self._workspaces.move_to_end(identifier)
        return self._workspaces[identifier]

    def require_baseline(self, identifier: object, generation: object) -> _Workspace:
        if not isinstance(identifier, str) or not identifier or identifier not in self._workspaces:
            raise self._not_open_error(identifier)
        workspace = self._workspaces[identifier]
        if generation != workspace.baseline_generation:
            raise self._stale_baseline_error()
        self._workspaces.move_to_end(identifier)
        return workspace

    def rotate_baseline(self, identifier: str) -> str:
        workspace = self.require(identifier)
        new_generation = uuid.uuid4().hex
        workspace.baseline_generation = new_generation
        return new_generation

    def close(self, params: Mapping[str, Any]) -> dict[str, bool]:
        identifier = params.get("workspaceId")
        if not isinstance(identifier, str):
            raise self._not_open_error(identifier)
        self.require(identifier)
        workspace = self._workspaces.pop(identifier)
        self._close_workspace(workspace)
        return {"closed": True}

    @staticmethod
    def _accepts_kwarg(fn: object, name: str) -> bool:
        if not callable(fn):
            return False
        try:
            signature = inspect.signature(fn)
        except (TypeError, ValueError):
            return False
        parameter = signature.parameters.get(name)
        if parameter is not None and parameter.kind in (
            inspect.Parameter.KEYWORD_ONLY,
            inspect.Parameter.POSITIONAL_OR_KEYWORD,
        ):
            return True
        return any(item.kind is inspect.Parameter.VAR_KEYWORD for item in signature.parameters.values())

    @staticmethod
    def _require_param(payload: Mapping[str, Any], key: str) -> Any:
        if key not in payload:
            raise SaveEditorRequestError(
                "invalid_request",
                "host.backend.error.invalidRequest",
                f"Save Editor request is missing required parameter {key!r}.",
            )
        return payload[key]

    @staticmethod
    def _validate_query_params(fn: object, query_params: Mapping[str, Any]) -> None:
        if not callable(fn):
            return
        try:
            signature = inspect.signature(fn)
        except (TypeError, ValueError):
            return
        if any(item.kind is inspect.Parameter.VAR_KEYWORD for item in signature.parameters.values()):
            return
        allowed = {
            param_name
            for param_name, param in signature.parameters.items()
            if param.kind in (inspect.Parameter.KEYWORD_ONLY, inspect.Parameter.POSITIONAL_OR_KEYWORD)
        }
        unknown = sorted(key for key in query_params if key not in allowed)
        if unknown:
            raise SaveEditorRequestError(
                "invalid_request",
                "host.backend.error.invalidRequest",
                "Unexpected Save Editor query parameter(s): " + ", ".join(unknown),
            )

    def target(
        self,
        params: Mapping[str, Any],
        *,
        require_baseline: bool = True,
        language: Any = None,
    ) -> dict[str, Any]:
        identifier = params.get("workspaceId")
        baseline = params.get("baselineGeneration")
        target_value = self._require_param(params, "target")
        if require_baseline:
            workspace = self.require_baseline(identifier, baseline)
        else:
            workspace = self.require(identifier)
        kwargs: dict[str, Any] = {}
        if self._accepts_kwarg(workspace.set_target, "baseline_generation"):
            kwargs["baseline_generation"] = baseline
        if language is not None and self._accepts_kwarg(workspace.set_target, "language"):
            kwargs["language"] = language
        return _as_dict_result(workspace.set_target(target_value, **kwargs), "target")

    def handle(
        self,
        command: str,
        params: Optional[Mapping[str, Any]] = None,
        *,
        language: Any = None,
        require_baseline: bool = True,
    ) -> dict[str, Any]:
        name = command[len("save_editor_") :] if command.startswith("save_editor_") else command
        payload = params or {}
        if name == "inventory":
            return self.inventory(payload)
        if name == "open":
            open_language = language if language is not None else payload.get("language")
            return self.open(payload, language=open_language)
        if name == "close":
            return self.close(payload)
        if name == "target":
            target_language = language if language is not None else payload.get("language")
            return self.target(payload, require_baseline=require_baseline, language=target_language)
        identifier = payload.get("workspaceId")
        baseline = payload.get("baselineGeneration")
        resolved_language = language if language is not None else payload.get("language", "en")
        if name == "query":
            workspace = cast(FullSaveEditorWorkspaceProtocol, self.require(identifier))
            query_params = {k: v for k, v in payload.items() if k not in ("workspaceId", "baselineGeneration")}
            if (
                language is not None
                and "language" not in query_params
                and self._accepts_kwarg(workspace.query, "language")
            ):
                query_params["language"] = language
            self._validate_query_params(workspace.query, query_params)
            return _as_dict_result(workspace.query(**query_params), name)
        if name == "detail":
            workspace = cast(FullSaveEditorWorkspaceProtocol, self.require(identifier))
            entry_id = self._require_param(payload, "entryId")
            return _as_dict_result(workspace.detail(entry_id, resolved_language), name)
        if name == "review":
            workspace = cast(FullSaveEditorWorkspaceProtocol, self.require(identifier))
            return _as_dict_result(workspace.review(resolved_language), name)
        workspace = cast(
            FullSaveEditorWorkspaceProtocol,
            self.require_baseline(identifier, baseline) if require_baseline else self.require(identifier),
        )
        if name == "stage":
            entry_id = self._require_param(payload, "entryId")
            operation = self._require_param(payload, "operation")
            if self._accepts_kwarg(workspace.stage, "baseline_generation"):
                return _as_dict_result(
                    workspace.stage(
                        entry_id,
                        operation,
                        payload.get("value"),
                        resolved_language,
                        baseline_generation=baseline,
                    ),
                    name,
                )
            return _as_dict_result(
                workspace.stage(entry_id, operation, payload.get("value"), resolved_language),
                name,
            )
        if name == "unstage":
            entry_id = self._require_param(payload, "entryId")
            if self._accepts_kwarg(workspace.unstage, "baseline_generation"):
                return _as_dict_result(
                    workspace.unstage(entry_id, resolved_language, baseline_generation=baseline),
                    name,
                )
            return _as_dict_result(workspace.unstage(entry_id, resolved_language), name)
        if name == "cancel":
            if self._accepts_kwarg(workspace.cancel, "baseline_generation"):
                return _as_dict_result(workspace.cancel(resolved_language, baseline_generation=baseline), name)
            return _as_dict_result(workspace.cancel(resolved_language), name)
        if name == "apply":
            apply_kwargs: dict[str, Any] = {}
            allow_running = payload.get("allowRunning", False)
            if type(allow_running) is not bool:
                raise SaveEditorRequestError(
                    "invalid_request",
                    "host.backend.error.invalidRequest",
                    "allowRunning must be boolean.",
                )
            if self._accepts_kwarg(workspace.apply, "allow_running"):
                apply_kwargs["allow_running"] = allow_running
            elif allow_running:
                raise SaveEditorRequestError(
                    "invalid_request",
                    "host.backend.error.invalidRequest",
                    "This Save Editor does not support running-game writes.",
                )
            if self._accepts_kwarg(workspace.apply, "baseline_generation"):
                apply_kwargs["baseline_generation"] = baseline
            if self._accepts_kwarg(workspace.apply, "draft_entry_ids"):
                apply_kwargs["draft_entry_ids"] = payload.get("draftEntryIds", ())
            return _as_dict_result(workspace.apply(**apply_kwargs), name)
        raise SaveEditorRequestError(
            "unknown_command",
            "host.backend.error.invalidRequest",
            "Unknown standard Save Editor operation.",
        )
