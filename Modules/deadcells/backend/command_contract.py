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
    _spec('live_launch', timeout=12.0, trusted=False, owner=True),
    _spec('live_state', trusted=False, inner=0.35),
    _spec('live_apply_preferences', inner=2.5),
    _spec('live_set', inner=2.5),
    _spec('live_disable', inner=2.5),
    _spec('live_encounter', inner=2.5),
    _spec('live_mutation', inner=2.5),
    _spec('live_reset_mutations', inner=2.5),
    _spec('live_grant_rune', inner=2.5),
    _spec('live_complete_collector', inner=2.5),
    _spec('live_blueprint_discovery', inner=2.5),
    _spec('live_affix', inner=2.5),
    _spec('live_add_scroll', inner=2.5),
    _spec('live_refill_flasks', inner=2.5),
    _spec('live_refresh_shop', inner=2.5),
    _spec('live_restock_shop', inner=2.5),
    _spec('live_gear_level', inner=2.5),
    _spec('live_gear_quality', inner=2.5),
    _spec('live_reforge', inner=2.5),
    _spec('live_spawn_equipment', inner=2.5),
    _spec('live_outfit', inner=2.5),
    _spec('live_head', inner=2.5),
    _spec('live_make_legendary', inner=2.5),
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
