import copy
from pathlib import Path
from typing import Union

from core.adapter import AdapterError, GameAdapterContext
from games.hades2.resident_session import ResidentMetrics, ResidentReply


def hades2_adapter_context(home: Union[str, Path]) -> GameAdapterContext:
    from games.hades2.config import MODULE_MANIFEST

    return GameAdapterContext.from_manifest(MODULE_MANIFEST, home=Path(home))


class FakeResidentSession:
    """Semantic test adapter for the Hades resident-session seam."""

    def __init__(self, payload=None, handler=None, pid=4242):
        self.payload = copy.deepcopy(payload or {
            "status": "ready",
            "scene": "run",
            "capabilities": {},
            "desiredFeatures": {},
            "activeFeatures": {},
            "dormantFeatures": {},
            "featureSupport": {},
            "featureErrors": {},
            "resources": [],
            "elements": [],
            "stats": {},
            "boonRarity": {},
            "gatheringProbabilities": {},
            "chaosGateProbability": None,
        })
        self.handler = handler
        self.pid = pid
        self.live = True
        self.calls = []
        self.invalidations = 0
        self.process_time_warp_allowed = True
        self.last_attach_profile = {}
        self.catalog_generation = "fixture-catalog"
        self.transport_tainted = False
        self.catalog_payload = None

    def alive(self):
        return self.live

    @property
    def has_attachment(self):
        return self.pid is not None

    def allows_process_time_warp(self):
        return self.process_time_warp_allowed

    def attach(self, pid):
        self.pid = pid
        self.live = True
        self.invalidations += 1
        self.process_time_warp_allowed = False

    def detach(self):
        self.live = False
        self.pid = None

    def close(self):
        self.detach()

    def invalidate_generation(self):
        self.invalidations += 1
        self.process_time_warp_allowed = False

    def status(self, params=None):
        return self._reply("status", "status", params or {}, None)

    def catalog(self, generation):
        return copy.deepcopy(self.catalog_payload) if generation == self.catalog_generation else None

    def observe_status(self, params=None):
        return self._reply("observe", "status", params or {}, None)

    def mutate(self, command, params=None):
        return self._reply("mutate", command, params or {}, None)

    def reconcile(self, calls):
        return self._reply("reconcile", "replay_preferences", {}, list(calls))

    def _reply(self, kind, command, params, batch):
        if not self.live:
            raise AdapterError("disconnected", "test resident is disconnected")
        record = {
            "kind": kind,
            "command": command,
            "params": copy.deepcopy(params),
            "batch": copy.deepcopy(batch),
        }
        self.calls.append(record)
        result = None
        if self.handler is not None:
            result = self.handler(self, record)
        if isinstance(result, BaseException):
            raise result
        if isinstance(result, ResidentReply):
            return result
        payload = copy.deepcopy(self.payload if result is None else result)
        self.process_time_warp_allowed = True
        return ResidentReply(
            payload=payload,
            metrics=ResidentMetrics(boundary_duration=0.001),
        )


class FakeTimeWarpController:
    def __init__(self):
        self.speed = 1.0
        self.calls = []
        self.error = None

    def current_speed(self):
        if self.error is not None:
            raise self.error
        return self.speed

    def set_speed(self, value):
        self.calls.append(("set", float(value)))
        if self.error is not None:
            raise self.error
        self.speed = float(value)
        return self.speed

    def reset(self):
        self.calls.append(("reset", 1.0))
        if self.error is not None:
            raise self.error
        self.speed = 1.0
        return self.speed
