"""Select Hades I's packaged debugger, developer override, or Xcode."""

from __future__ import annotations
from collections.abc import Mapping
import importlib
import os
from pathlib import Path
import subprocess
import sys
from types import ModuleType

from core.adapter import AdapterError
from debugger.lldb_python import import_sidecar_lldb

_HADES_LLDB_PYTHON = 'MGT_HADES_LLDB_PYTHON'


def packaged_hades_lldb() -> Path | None:
    if sys.platform != 'darwin':
        return None
    # The app's Python owns the in-bundle ABI and stays valid after a move.
    root = Path(sys.prefix) / 'HadesLLDB'
    if not root.is_dir():
        return None
    version = f'python{sys.version_info.major}.{sys.version_info.minor}'
    return root / 'lib' / version / 'site-packages'


def hades_debugger_python(environment: Mapping[str, str]) -> str | None:
    """An explicit local interpreter may supply its own LLDB bindings."""
    executable = environment.get(_HADES_LLDB_PYTHON)
    if not executable or sys.platform != 'darwin':
        return None
    return executable


def launch_hades_debugger_worker(command, **options):
    # Validate only when a worker is needed. Keep venv executables as named.
    if not Path(command[0]).is_absolute():
        raise OSError(f'{_HADES_LLDB_PYTHON} must be an absolute path to a Python executable')
    return subprocess.Popen(command, **options)


def import_hades_lldb(timeout: float) -> ModuleType:
    if hades_debugger_python(os.environ) is None and packaged_hades_lldb() is None:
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
