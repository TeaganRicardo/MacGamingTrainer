"""Present native settings in Core's generic Save Editor."""

from __future__ import annotations

import json
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Any, Optional, Union, cast

from core.save_editor import CatalogSaveWorkspace, SaveDomainSpec, SaveEditorSpec, SaveFieldCatalog, SaveFieldSpec
from core.structured_save_edit import (
    SaveEditorWorkspaceRegistry,
    StructuredSaveCodec,
    StructuredSaveEditSession,
    StructuredSaveEligibility,
)

from ..config import MODULE_MANIFEST
from .binary import SlotCodec, SlotDocument, supports_slot
from .binary.slot import SlotEntry
from .settings import Entry, JsonScalar, SettingsCodec, SettingsDocument, SettingsFormatError, supports_settings

if TYPE_CHECKING:
    from core.save_resolution import ResolvedSaveFile
    from core.save_service import CoreSaveService

EditorDocument = Union[SettingsDocument, SlotDocument]

_LABELS = json.loads(MODULE_MANIFEST.module_resource_path('data/editor/labels.json').read_bytes())
_NAMES = {key: (row['en'], row['zh']) for key, row in _LABELS['names'].items()}
_DOMAINS = {key: _NAMES[key] for key in _LABELS['domains']}


def _localized(pair: tuple[str, str]) -> dict[str, str]:
    return {'en': pair[0], 'zh-CN': pair[1]}


def _file_kind(path: str) -> str:
    if supports_slot(path):
        return 'slot'
    if supports_settings(path):
        return 'options' if Path(path).name == 'dc_options.json' else 'custom'
    return ''


def _supports_editor(path: str) -> bool:
    return bool(_file_kind(path))


def _editor_files(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
    return [
        {'rootId': item.root_id, 'relativePath': item.relative_path}
        for item in files
        if _supports_editor(item.relative_path)
    ]


def _default_source(files: Sequence[ResolvedSaveFile]) -> Optional[dict[str, str]]:
    choices = _editor_files(files)
    slots = [choice for choice in choices if supports_slot(choice['relativePath'])]
    if len(slots) == 1:
        return slots[0]
    options = [choice for choice in choices if Path(choice['relativePath']).name == 'dc_options.json']
    if len(options) == 1:
        return options[0]
    return choices[0] if len(choices) == 1 else None


_INVENTORY_ELIGIBILITY = StructuredSaveEligibility(_editor_files, _supports_editor, _default_source)


def _inventory(service: CoreSaveService, snapshot_id: Optional[str]) -> dict[str, Any]:
    return CatalogSaveWorkspace.inventory(service, _INVENTORY_ELIGIBILITY, snapshot_id)


def _field_spec(identifier: str, entry: Union[Entry, SlotEntry]) -> SaveFieldSpec:
    domain = identifier.partition('.')[0]
    group_id = owner_id = domain
    group_names = owner_names = _localized(_DOMAINS[domain])
    if isinstance(entry, SlotEntry) and len(entry.path) > 2:
        group = entry.path[1]
        group_id = f'{domain}.{group}'
        group_names = _localized(_NAMES[group])
        owner_id = f'{group_id}.{entry.path[2]}' if entry.native_name else group_id
        owner_names = _localized((entry.native_name, entry.native_name)) if entry.native_name else group_names

    def read(document: EditorDocument) -> tuple[bool, Any]:
        return True, document.entries[identifier].value

    def write(document: EditorDocument, value: JsonScalar) -> None:
        document.draft[identifier] = value

    return SaveFieldSpec(
        identifier,
        domain,
        entry.path,
        _localized(_NAMES[entry.field.name]),
        group_id,
        group_names,
        owner_id,
        owner_names,
        entry.field.kind,
        min_value=entry.field.minimum if entry.field.kind != 'boolean' else None,
        max_value=entry.field.maximum if entry.field.kind != 'boolean' else None,
        read=read,
        write=write,
    )


def _open(
    service: CoreSaveService,
    *,
    snapshot_id: Optional[str] = None,
    source: Optional[Mapping[str, Any]] = None,
    target: Optional[Mapping[str, Any]] = None,
) -> CatalogSaveWorkspace[EditorDocument]:
    selected = source if source is not None else _default_source(service.source_files(snapshot_id))
    if not isinstance(selected, Mapping) or not isinstance(path := selected.get('relativePath'), str):
        raise SettingsFormatError('Select one Dead Cells save or settings document.')
    kind = _file_kind(path)
    if not kind:
        raise SettingsFormatError('Select one supported Dead Cells save or settings document.')
    codec = cast(StructuredSaveCodec[EditorDocument], SlotCodec(path) if kind == 'slot' else SettingsCodec(path))

    def same_kind(raw: str) -> bool:
        return _file_kind(raw) == kind

    def targets(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
        return [item for item in _editor_files(files) if same_kind(item['relativePath'])]

    eligibility = StructuredSaveEligibility(_editor_files, _supports_editor, target_files=targets)
    # On source selection the generic client can still include the old target.
    # Carry it over only when it belongs to the newly selected native format.
    if isinstance(target, Mapping) and isinstance(target_path := target.get('relativePath'), str):
        if not same_kind(target_path):
            target = None
    session = StructuredSaveEditSession.open_selected(
        service,
        codec,
        eligibility,
        source=selected,
        snapshot_id=snapshot_id,
        target=target,
        default_target=snapshot_id is None,
    )
    fields = tuple(_field_spec(key, entry) for key, entry in session.document.entries.items())
    active_domains = {field.domain for field in fields}
    domains = tuple(
        SaveDomainSpec(key, _localized(names), 'gearshape') for key, names in _DOMAINS.items() if key in active_domains
    )
    spec = SaveEditorSpec(
        codec,
        eligibility,
        SaveFieldCatalog(domains, fields),
        finalize_candidate=lambda document: document.stage(document.draft),
    )
    return CatalogSaveWorkspace(session, spec)


def make_settings_editor(
    get_save_service: Callable[[], Optional[CoreSaveService]],
) -> SaveEditorWorkspaceRegistry[CatalogSaveWorkspace[EditorDocument]]:
    return SaveEditorWorkspaceRegistry(get_save_service, inventory=_inventory, open_workspace=_open)
