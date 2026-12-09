"""Load the active Xcode's LLDB Python module inside a debugger sidecar."""

from __future__ import annotations

import importlib
from importlib.machinery import EXTENSION_SUFFIXES
from pathlib import Path
from platform import machine
import subprocess
from subprocess import TimeoutExpired
import sys
from time import monotonic
from types import ModuleType

from core.macho import MH_DYLIB, macho_uuid_or_none


def _framework_python(tool: str) -> Path | None:
    path = Path(tool)
    if not path.is_absolute():
        return None
    path = path.resolve()
    if path.parts[-5:] != ('Contents', 'Developer', 'usr', 'bin', 'lldb'):
        return None
    contents = path.parents[3]
    python_framework = (contents / 'Developer/Library/Frameworks/Python3.framework').resolve()
    if not python_framework.is_relative_to(contents) or not Path(sys.base_prefix).resolve().is_relative_to(
        python_framework
    ):
        return None
    # Only recognize Xcode's tagged extension for this interpreter, backed
    # by the same LLDB framework as the selected tool. Anything else asks LLDB.
    framework = (contents / 'SharedFrameworks/LLDB.framework').resolve()
    if not framework.is_relative_to(contents):
        return None
    python = framework / 'Resources/Python'
    package = python / 'lldb'
    extension = package / ('_lldb' + EXTENSION_SUFFIXES[0])
    binary = framework / 'LLDB'
    if (
        (package / '__init__.py').is_file()
        and extension.is_file()
        and extension.resolve() == binary.resolve()
        and macho_uuid_or_none(binary, architecture=machine(), require_filetype=MH_DYLIB) is not None
    ):
        return python
    return None


def _import_from(path: str) -> ModuleType:
    previous_modules = set(sys.modules)
    sys.path.insert(0, path)
    try:
        return importlib.import_module('lldb')
    except (ImportError, OSError):
        # Do not leave an incompatible path or partially imported package
        # ahead of whatever the next lookup selects.
        sys.path.remove(path)
        for name in sys.modules.keys() - previous_modules:
            if name in ('lldb', '_lldb') or name.startswith('lldb.'):
                sys.modules.pop(name, None)
        raise


def import_sidecar_lldb(timeout: float) -> ModuleType:
    """Try the selected Xcode framework, then retain the authoritative lldb -P lookup."""
    # Match normal import semantics: an established binding in this sidecar
    # already owns the ABI. Do not run a lookup just to re-import it.
    if 'lldb' in sys.modules:
        return importlib.import_module('lldb')

    deadline = monotonic() + timeout
    try:
        tool = subprocess.check_output(
            ['/usr/bin/xcrun', '--find', 'lldb'], text=True, shell=False, timeout=timeout
        ).strip()
        directory = _framework_python(tool)
    except (OSError, subprocess.CalledProcessError):
        directory = None

    if directory is not None:
        try:
            return _import_from(str(directory))
        except (ImportError, OSError):
            pass

    remaining = deadline - monotonic()
    if remaining <= 0:
        raise TimeoutExpired(['/usr/bin/xcrun', 'lldb', '-P'], timeout)
    path = subprocess.check_output(['/usr/bin/xcrun', 'lldb', '-P'], text=True, shell=False, timeout=remaining).strip()
    return _import_from(path)
