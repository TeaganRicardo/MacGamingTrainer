"""Select Hades I's developer debugger override, else the shared LLDB selection."""

from __future__ import annotations
from collections.abc import Mapping
import importlib
import os
from pathlib import Path
import subprocess
import sys
from types import ModuleType

from core.adapter import AdapterError
from debugger.lldb_python import bundled_lldb_packages, import_sidecar_lldb

_HADES_LLDB_PYTHON = 'MGT_HADES_LLDB_PYTHON'


def hades_debugger_python(environment: Mapping[str, str]) -> str | None:
    """An explicit local interpreter may supply its own LLDB bindings."""
    executable = environment.get(_HADES_LLDB_PYTHON)
    if not executable or sys.platform != 'darwin':
        return None
    return executable


def validate_hades_debugger_python(executable: str) -> None:
    # Keep venv executables as named.
    if not Path(executable).is_absolute():
        raise OSError(f'{_HADES_LLDB_PYTHON} must be an absolute path to a Python executable')


def launch_hades_debugger_worker(command, **options):
    validate_hades_debugger_python(command[0])
    return subprocess.Popen(command, **options)


def import_hades_lldb(timeout: float) -> ModuleType:
    if hades_debugger_python(os.environ) is None and bundled_lldb_packages() is None:
        return import_sidecar_lldb(timeout)
    # The explicitly selected interpreter owns the version and ABI of this binding.
    try:
        binding = importlib.import_module('lldb')
        if not hasattr(binding, 'SBDebugger'):
            raise ImportError('the selected lldb module has no SBDebugger')
    except Exception as error:
        raise AdapterError(
            'debugger_configuration',
            'hades.error.debuggerStart',
            diagnostic=f'Hades I LLDB binding: {error}',
        ) from error
    return binding
