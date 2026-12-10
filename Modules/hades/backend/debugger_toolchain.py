"""Select the Hades I debugger Python without changing the default Xcode route."""

from __future__ import annotations
from collections.abc import Mapping
import importlib
import os
from pathlib import Path
import sys
from types import ModuleType

from debugger.lldb_python import import_sidecar_lldb

_HADES_LLDB_PYTHON = 'MGT_HADES_LLDB_PYTHON'


def hades_debugger_python(environment: Mapping[str, str]) -> str | None:
    """An explicit local interpreter may supply its own LLDB bindings."""
    executable = environment.get(_HADES_LLDB_PYTHON)
    if not executable or sys.platform != 'darwin':
        return None
    if not Path(executable).is_absolute():
        raise ValueError(f'{_HADES_LLDB_PYTHON} must be an absolute path to a Python executable')
    # Keep venv executables as named: resolving symlinks can leave their venv.
    return executable


def import_hades_lldb(timeout: float) -> ModuleType:
    if hades_debugger_python(os.environ) is None:
        return import_sidecar_lldb(timeout)
    # The explicitly selected interpreter owns the version and ABI of this binding.
    return importlib.import_module('lldb')
