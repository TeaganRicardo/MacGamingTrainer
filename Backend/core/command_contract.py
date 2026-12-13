"""Shared module command-contract descriptors, metadata projection, and budget audits."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, Callable, Iterable, Mapping, Optional, Sequence

if TYPE_CHECKING:
    from .cheats import CheatDefinition


@dataclass(frozen=True)
class CommandSpec:
    """Declarative specification for one Host -> module backend command."""

    name: str
    timeout_seconds: float
    worst_case_inner_seconds: float
    requires_trusted_target: bool = True
    supports_offline_intent: bool = False
    requires_target_ownership: bool = False
    requires_request_id: bool = False
    reply_kind: str = "state"
    validate: Optional[Callable[[Any], Any]] = None
    invoke: Optional[Callable[[Any, Any], Any]] = None


def command_spec(
    name: str,
    *,
    timeout: float,
    inner: float = 0.0,
    trusted: bool = True,
    offline: bool = False,
    owner: bool = False,
    request_id: bool = False,
    reply_kind: str = "state",
    validate: Optional[Callable[[Any], Any]] = None,
    invoke: Optional[Callable[[Any, Any], Any]] = None,
) -> CommandSpec:
    """Build a normalized `CommandSpec` with explicit types.

    `owner` marks a command that only the Host owning the target may send, such
    as launching it. An offline intent always needs that ownership: it writes
    durable settings shared with the owning Host.
    """
    return CommandSpec(
        name=name,
        timeout_seconds=float(timeout),
        worst_case_inner_seconds=float(inner),
        requires_trusted_target=bool(trusted),
        supports_offline_intent=bool(offline),
        requires_target_ownership=bool(owner) or bool(offline),
        requires_request_id=bool(request_id),
        reply_kind=reply_kind,
        validate=validate,
        invoke=invoke,
    )


def command_metadata(
    specs: Sequence[CommandSpec], *, standard_controls: Iterable[CheatDefinition] = ()
) -> tuple[dict[str, object], ...]:
    """Opt catalog entries into code generation, not runtime routing or persistence."""
    controls: dict[str, list[dict[str, Any]]] = {}
    names = {spec.name for spec in specs}
    for entry in standard_controls:
        command = entry.action.command
        if command not in names:
            raise ValueError(f"Unknown control command {command!r} for {entry.id!r}")
        controls.setdefault(command, []).append(
            {
                "id": entry.id,
                "kind": entry.kind,
                "labelKey": entry.label.key,
                "valueParam": entry.action.value_param,
                "fixedParams": dict(entry.action.fixed_params),
                "shortcutId": entry.shortcut_id,
                "default": entry.default_value,
                "bounds": entry.bounds,
            }
        )
    return tuple(
        {
            "name": spec.name,
            "timeoutSeconds": spec.timeout_seconds,
            "requiresTrustedTarget": spec.requires_trusted_target,
            "supportsOfflineIntent": spec.supports_offline_intent,
            "requiresTargetOwnership": spec.requires_target_ownership,
            **({"controls": controls[spec.name]} if spec.name in controls else {}),
        }
        for spec in specs
    )


def command_budget_audit(specs: Sequence[CommandSpec]) -> tuple[dict[str, object], ...]:
    """Return outer-timeout vs worst-case inner-budget rows for `specs`."""
    return tuple(
        {
            "name": spec.name,
            "timeoutSeconds": spec.timeout_seconds,
            "worstCaseInnerSeconds": spec.worst_case_inner_seconds,
        }
        for spec in specs
    )


def save_editor_command_specs(
    *,
    open_timeout: float,
    open_inner: float,
    operation_timeout: float,
    operation_inner: float,
    default_timeout: float,
    default_inner: float = 0.0,
    close_timeout: Optional[float] = None,
    reply_kind: str = "independent",
    validators: Optional[Mapping[str, Callable[[Any], Any]]] = None,
    invokers: Optional[Mapping[str, Callable[[Any, Any], Any]]] = None,
) -> tuple[CommandSpec, ...]:
    """Return standard untrusted `save_editor_*` command specs in canonical order."""
    validator_map = validators or {}
    invoker_map = invokers or {}
    layout = (
        ("save_editor_inventory", operation_timeout, operation_inner),
        ("save_editor_open", open_timeout, open_inner),
        ("save_editor_target", default_timeout, default_inner),
        ("save_editor_query", operation_timeout, operation_inner),
        ("save_editor_detail", operation_timeout, operation_inner),
        ("save_editor_stage", default_timeout, default_inner),
        ("save_editor_unstage", default_timeout, default_inner),
        ("save_editor_review", default_timeout, default_inner),
        ("save_editor_cancel", default_timeout, default_inner),
        ("save_editor_apply", operation_timeout, operation_inner),
        ("save_editor_close", default_timeout if close_timeout is None else close_timeout, default_inner),
    )
    return tuple(
        command_spec(
            name,
            timeout=timeout,
            inner=inner,
            trusted=False,
            reply_kind=reply_kind,
            validate=validator_map.get(name),
            invoke=invoker_map.get(name),
        )
        for name, timeout, inner in layout
    )
