"""Observation provenance carried beside a module reply, never send admission."""

from __future__ import annotations

from typing import Any, Literal


def observation_target(pid: Any) -> dict[str, Any]:
    return {"kind": "process", "pid": pid if type(pid) is int else None}


def reply_target(
    payload: dict[str, Any], *, fallback: Literal["independent", "observation"] = "independent"
) -> dict[str, Any]:
    if isinstance(payload, ScopedReply):
        return payload.target
    if type(payload.get("pid")) is int:
        return observation_target(payload["pid"])
    connected = payload.get("connected")
    if connected is True or "lastRuntimeObservation" in payload:
        return observation_target(payload.get("pid"))
    if connected is False:
        return {"kind": "observation"}
    if "recovery" in payload:
        recovery = payload["recovery"]
        pid = recovery.get("pid") if isinstance(recovery, dict) else None
        return observation_target(pid) if type(pid) is int else {"kind": "observation"}
    return {"kind": fallback}


class ScopedReply(dict[str, Any]):
    """Keep provenance outside the public payload, including across sparse projection."""

    def __init__(self, payload: dict[str, Any], target: dict[str, Any]):
        super().__init__(payload)
        self.target = target
