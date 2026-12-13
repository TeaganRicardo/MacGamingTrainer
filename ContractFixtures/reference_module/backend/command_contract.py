"""Typed command metadata for the Reference Fixture template module."""

from __future__ import annotations

from core.command_contract import (
    CommandSpec as ReferenceFixtureCommandSpec,
    command_budget_audit as _core_command_budget_audit,
    command_metadata as _core_command_metadata,
    command_spec as _core_spec,
    save_editor_command_specs,
)

# Mirror Core's Save Editor request budgets for the backend audit. The
# workspace runs on local files, so no inner game budget applies.
SAVE_EDITOR_OPEN_TIMEOUT_SECONDS = 35.0
SAVE_EDITOR_COMMAND_TIMEOUT_SECONDS = 30.0
SAVE_EDITOR_CLOSE_TIMEOUT_SECONDS = 10.0


def _spec(
    name: str,
    *,
    timeout: float = 6.0,
    inner: float = 0.0,
    trusted: bool = True,
    offline: bool = False,
) -> ReferenceFixtureCommandSpec:
    return _core_spec(
        name,
        timeout=timeout,
        inner=inner,
        trusted=trusted,
        offline=offline,
    )


_COMMAND_SPECS = (
    _spec('status', trusted=False),
    _spec('connect'),
    _spec('disconnect'),
    _spec('set_enabled', offline=True),
    _spec('set_gold'),
    _spec('disable_all', offline=True),
    _spec('list_profiles', trusted=False),
    _spec('save_profile', trusted=False),
    _spec('load_profile', offline=True),
    _spec('delete_profile', trusted=False),
    _spec('diagnostics', trusted=False),
    _spec('fail', trusted=False),
    *save_editor_command_specs(
        open_timeout=SAVE_EDITOR_OPEN_TIMEOUT_SECONDS,
        open_inner=0.0,
        operation_timeout=SAVE_EDITOR_COMMAND_TIMEOUT_SECONDS,
        operation_inner=0.0,
        default_timeout=SAVE_EDITOR_COMMAND_TIMEOUT_SECONDS,
        close_timeout=SAVE_EDITOR_CLOSE_TIMEOUT_SECONDS,
    ),
)

COMMAND_SPECS = {spec.name: spec for spec in _COMMAND_SPECS}


def command_metadata() -> tuple[dict[str, object], ...]:
    """Stable build metadata for the generated Swift command binding."""
    from .cheats import REFERENCE_FIXTURE_CHEAT_CATALOG

    return _core_command_metadata(_COMMAND_SPECS, standard_controls=REFERENCE_FIXTURE_CHEAT_CATALOG)


def command_budget_audit() -> tuple[dict[str, object], ...]:
    """Per-command outer timeout vs worst-case inner budget table."""
    return _core_command_budget_audit(_COMMAND_SPECS)
