"""Typed command metadata for the Dead Cells module."""

from __future__ import annotations

from core.command_contract import (
    CommandSpec as DeadCellsCommandSpec,
    command_budget_audit as _core_command_budget_audit,
    command_metadata as _core_command_metadata,
    command_spec as _core_spec,
    save_editor_command_specs,
)


def _spec(
    name: str,
    *,
    timeout: float = 6.0,
    trusted: bool = True,
    offline: bool = False,
    owner: bool = False,
    inner: float = 0.0,
) -> DeadCellsCommandSpec:
    return _core_spec(name, timeout=timeout, inner=inner, trusted=trusted, offline=offline, owner=owner)


_COMMAND_SPECS = (
    _spec('status', trusted=False),
    _spec('set_desired', offline=True),
    _spec('restore_desired', offline=True),
    _spec('disable_all', offline=True),
    _spec('list_profiles', trusted=False),
    _spec('save_profile', trusted=False),
    _spec('load_profile', offline=True),
    _spec('delete_profile', trusted=False),
    _spec('diagnostics', trusted=False),
    _spec('export_workshop', timeout=30.0, trusted=False),
    _spec('workshop_catalog', timeout=15.0, trusted=False),
    _spec('item_description_catalog', trusted=False),
    _spec('live_launch', timeout=35.0, trusted=False, owner=True, inner=10.0),
    _spec('live_state', timeout=120.0, trusted=False, inner=95.0),
    _spec('live_apply_preferences', timeout=15.0, inner=5.0),
    _spec('live_set', timeout=15.0, inner=5.0),
    _spec('live_disable', timeout=15.0, inner=5.0),
    _spec('live_encounter', timeout=15.0, inner=5.0),
    _spec('live_mutation', timeout=15.0, inner=5.0),
    _spec('live_reset_mutations', timeout=15.0, inner=5.0),
    _spec('live_grant_rune', timeout=15.0, inner=5.0),
    _spec('live_complete_collector', timeout=15.0, inner=5.0),
    _spec('live_blueprint_discovery', timeout=15.0, inner=5.0),
    _spec('live_affix', timeout=15.0, inner=5.0),
    _spec('live_add_scroll', timeout=15.0, inner=5.0),
    _spec('live_refill_flasks', timeout=15.0, inner=5.0),
    _spec('live_refresh_shop', timeout=15.0, inner=5.0),
    _spec('live_restock_shop', timeout=15.0, inner=5.0),
    _spec('live_gear_level', timeout=15.0, inner=5.0),
    _spec('live_gear_quality', timeout=15.0, inner=5.0),
    _spec('live_reforge', timeout=15.0, inner=5.0),
    _spec('live_spawn_equipment', timeout=15.0, inner=5.0),
    _spec('live_outfit', timeout=15.0, inner=5.0),
    _spec('live_head', timeout=15.0, inner=5.0),
    _spec('live_make_legendary', timeout=15.0, inner=5.0),
    # Local files only. Match TrainerSaveEditorModel and the client's workspace release.
    *save_editor_command_specs(
        open_timeout=35.0,
        open_inner=0.0,
        operation_timeout=30.0,
        operation_inner=0.0,
        default_timeout=30.0,
        close_timeout=10.0,
    ),
)

COMMAND_SPECS = {spec.name: spec for spec in _COMMAND_SPECS}


def command_metadata() -> tuple[dict[str, object], ...]:
    """Stable build metadata for the generated Swift command binding."""
    return _core_command_metadata(_COMMAND_SPECS)


def command_budget_audit() -> tuple[dict[str, object], ...]:
    """Per-command outer timeout vs worst-case inner budget table."""
    return _core_command_budget_audit(_COMMAND_SPECS)
