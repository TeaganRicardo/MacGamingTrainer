"""Synthetic Hades II adapter setup for shared and module contracts."""

from pathlib import Path
from typing import Union

from core.adapter import GameAdapterContext


def hades2_adapter_context(home: Union[str, Path]) -> GameAdapterContext:
    from games.hades2.config import MODULE_MANIFEST

    return GameAdapterContext.from_manifest(MODULE_MANIFEST, home=Path(home))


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
