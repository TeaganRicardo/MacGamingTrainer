"""The shared module root and explicit resource layout for a backend process."""

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from typing import Optional


@dataclass(frozen=True)
class ModuleLocation:
    root: Path
    layout: str

    def __post_init__(self):
        object.__setattr__(self, 'root', Path(self.root).resolve())
        if self.layout not in ('source', 'packaged'):
            raise ValueError(f'Unknown module layout: {self.layout!r}')


@lru_cache(maxsize=1)
def _default_location() -> ModuleLocation:
    backend = Path(__file__).resolve().parents[1]
    # Staging writes an explicit layout declaration. A source checkout can
    # itself be named Contents/Resources without becoming a packaged App.
    marker = backend / 'MODULE_LAYOUT'
    if marker.is_symlink():
        raise ValueError(f'Unsafe module layout marker: {marker}')
    layout = 'source'
    if marker.exists():
        if marker.read_bytes() != b'packaged\n':
            raise ValueError(f'Invalid module layout marker: {marker}')
        layout = 'packaged'
    return ModuleLocation(backend.parent / 'Modules', layout)


_active_location: ContextVar[Optional[ModuleLocation]] = ContextVar('module_location', default=None)


def current_module_location() -> ModuleLocation:
    location = _active_location.get()
    return _default_location() if location is None else location


@contextmanager
def use_module_location(location: ModuleLocation):
    """Bind an explicitly supplied root while resolving and constructing an adapter."""
    token = _active_location.set(location)
    try:
        yield
    finally:
        _active_location.reset(token)
