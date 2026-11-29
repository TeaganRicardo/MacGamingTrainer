"""Use Core's verified replacement for Dead Cells saves and native settings."""

from __future__ import annotations

import re
import uuid
from pathlib import Path
from typing import Any

from core.adapter import AdapterError
from core.save_resolution import DefaultSaveProvider
from core.structured_save_edit import StructuredSaveEditSession, StructuredSaveEligibility

from .save_container import SaveFormatError
from .save_document import SlotCodec

_NAME = re.compile(r"(?:user_[0-9]+\.dat|customGameData_[0-9]+(?:_customPreset_[0-9]+)?\.json|dc_options\.json)")


def _is_source(relative_path: str) -> bool:
    return _NAME.fullmatch(Path(relative_path).name) is not None


def _editor_files(files):
    return [
        {
            "rootId": row.root_id,
            "relativePath": row.relative_path,
            "fileName": Path(row.relative_path).name,
        }
        for row in files
        if _is_source(row.relative_path)
    ]


_ELIGIBILITY = StructuredSaveEligibility(_editor_files, _is_source)


class DeadCellsSaveProvider(DefaultSaveProvider):
    def resolve(self, roots, declared):
        return [(row.root_id, row.relative_path) for row in declared if _is_source(row.relative_path)]


def inventory(service, snapshot_id):
    return {"sources": _editor_files(service.source_files(snapshot_id))}


class DeadCellsWorkspace:
    def __init__(self, session: StructuredSaveEditSession) -> None:
        self.identifier = ""
        self.baseline_generation = ""
        self.session = session
        self.pending: dict[str, Any] = {}

    def summary(self):
        document = self.session.document
        return {
            "workspaceId": self.identifier,
            "baselineGeneration": self.baseline_generation,
            "source": self.session.source_identity,
            "rows": document.rows(self.pending),
            "warnings": document.warnings,
            "pendingCount": len(self.pending),
        }

    def set_target(self, _identity):
        raise ValueError("Dead Cells edits are applied to the selected source file.")

    def stage(self, entry_id, operation, value, _language):
        entry = self.session.document.entries.get(entry_id)
        if entry is None or operation != "set":
            raise SaveFormatError("Unknown Dead Cells field or operation.")
        entry.field.validate(value)
        if entry.value == value:
            self.pending.pop(entry_id, None)
        else:
            self.pending[entry_id] = value
        return self.summary()

    def cancel(self, _language):
        self.pending.clear()
        return self.summary()

    def apply(self):
        if not self.pending:
            raise SaveFormatError("There are no staged changes.")
        source = self.session.document
        encoded = source.changed(self.pending)
        codec = SlotCodec(Path(self.session.relative_path).name)
        candidate = codec.decode(encoded)
        for identifier, value in self.pending.items():
            actual = candidate.entries.get(identifier)
            if actual is None:
                raise SaveFormatError("The changed field could not be read back.")
            if type(value) is float:
                if abs(actual.value - value) > max(1e-6, abs(value) * 1e-7):
                    raise SaveFormatError("The changed number could not be read back.")
            elif actual.value != value:
                raise SaveFormatError("The changed value could not be read back.")
        receipt = self.session.apply(candidate)
        self.pending.clear()
        self.baseline_generation = uuid.uuid4().hex
        return {**self.summary(), "receipt": receipt}


def open_workspace(service, *, snapshot_id=None, source=None, target=None):
    if snapshot_id is not None or target is not None or not isinstance(source, dict):
        raise SaveFormatError("Select one current Dead Cells file as the edit target.")
    name = source.get("relativePath")
    if not isinstance(name, str) or not _is_source(name):
        raise SaveFormatError("Select a Dead Cells save or native settings file.")
    session = StructuredSaveEditSession.open_selected(
        service, SlotCodec(Path(name).name), _ELIGIBILITY, source=source, default_target=True
    )
    return DeadCellsWorkspace(session)


def present_save_error(error: ValueError) -> AdapterError:
    if isinstance(error, SaveFormatError):
        return AdapterError("save_editor_invalid", "deadcells.error.saveFormat", diagnostic=str(error))
    return AdapterError("invalid_request", "host.backend.error.invalidRequest", diagnostic=str(error))
