"""Typed command metadata for the Dead Cells module."""

from __future__ import annotations

from core.command_contract import (
    CommandSpec as DeadCellsCommandSpec,
    command_budget_audit as _core_command_budget_audit,
    command_metadata as _core_command_metadata,
    command_spec as _core_spec,
)


def _spec(
    name: str,
    *,
    timeout: float = 6.0,
    trusted: bool = True,
    offline: bool = False,
) -> DeadCellsCommandSpec:
    # Every command runs in the backend alone: none waits on the game.
    return _core_spec(name, timeout=timeout, inner=0.0, trusted=trusted, offline=offline)


_COMMAND_SPECS = (
    _spec('status'),
    _spec('set_desired', offline=True),
    _spec('disable_all', offline=True),
    _spec('list_profiles', trusted=False),
    _spec('save_profile', trusted=False),
    _spec('load_profile', offline=True),
    _spec('delete_profile', trusted=False),
    _spec('diagnostics', trusted=False),
    _spec('export_workshop', timeout=30.0, trusted=False),
)

COMMAND_SPECS = {spec.name: spec for spec in _COMMAND_SPECS}


def command_metadata() -> tuple[dict[str, object], ...]:
    """Stable build metadata for the generated Swift command binding."""
    return _core_command_metadata(_COMMAND_SPECS)


def command_budget_audit() -> tuple[dict[str, object], ...]:
    """Per-command outer timeout vs worst-case inner budget table."""
    return _core_command_budget_audit(_COMMAND_SPECS)
