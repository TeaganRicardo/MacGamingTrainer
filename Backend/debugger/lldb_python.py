"""Select a debugger sidecar's LLDB: the App's bundled build when present, else the active Xcode's."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
import importlib
from importlib.machinery import EXTENSION_SUFFIXES
import os
from pathlib import Path
from platform import machine
import subprocess
from subprocess import TimeoutExpired
import sys
from time import monotonic
from types import ModuleType

from core.macho import MH_DYLIB, macho_uuid_or_none
from core.target_probe import BoundedCommandTimeoutError, bounded_run


def bundled_lldb_packages() -> Path | None:
    """Return the LLDB binding a build bundled with this Python, if any."""
    if sys.platform != 'darwin':
        return None
    # The App's Python owns the in-bundle ABI and stays valid after a move.
    root = Path(sys.prefix) / 'BundledLLDB'
    if not root.is_dir():
        return None
    return root / 'lib' / f'python{sys.version_info.major}.{sys.version_info.minor}' / 'site-packages'


def lldb_worker_interpreter(environment: dict[str, str], backend: Path) -> list[str]:
    """Return the interpreter that owns a worker's LLDB binding, adjusting its environment."""
    bundled = bundled_lldb_packages()
    if bundled is None:
        return ['/usr/bin/xcrun', 'python3']
    environment['PYTHONPATH'] = os.pathsep.join((str(bundled), str(backend)))
    environment.pop('PYTHONHOME', None)
    environment['PYTHONNOUSERSITE'] = '1'
    return [sys.executable]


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


def _active_lldb(timeout: float) -> str:
    return subprocess.check_output(
        ['/usr/bin/xcrun', '--find', 'lldb'], text=True, shell=False, timeout=timeout
    ).strip()


def import_sidecar_lldb(timeout: float) -> ModuleType:
    """Use the bundled binding, else try the selected Xcode framework, then the authoritative lldb -P lookup."""
    # Match normal import semantics: an established binding in this sidecar
    # already owns the ABI. Do not run a lookup just to re-import it.
    if 'lldb' in sys.modules:
        return importlib.import_module('lldb')
    bundled = bundled_lldb_packages()
    if bundled is not None:
        # The bundled build has no debugserver. Native targets use the active
        # Xcode's; LLDB still selects Rosetta's for a translated process.
        if 'LLDB_DEBUGSERVER_PATH' not in os.environ:
            contents = Path(_active_lldb(timeout)).resolve().parents[3]
            os.environ['LLDB_DEBUGSERVER_PATH'] = str(
                contents / 'SharedFrameworks/LLDB.framework/Resources/debugserver'
            )
        return _import_from(str(bundled))

    deadline = monotonic() + timeout
    try:
        directory = _framework_python(_active_lldb(timeout))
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


def probe_worker_lldb(
    interpreter: Sequence[str],
    backend: Path,
    environment: Mapping[str, str],
    loader: tuple[str, str],
    timeout: float,
) -> tuple[bool, str]:
    """Import the worker's binding without creating a debugger, target, or attachment."""
    probe = (
        'import importlib,sys; '
        'lldb = getattr(importlib.import_module(sys.argv[1]), sys.argv[2])(float(sys.argv[3])); '
        'print(lldb.SBDebugger.GetVersionString()); print(lldb.__file__); print(sys.executable)'
    )
    try:
        result = bounded_run(
            [*interpreter, '-c', probe, *loader, str(timeout)],
            timeout,
            cwd=backend,
            env=environment,
            text=True,
        )
    except (OSError, BoundedCommandTimeoutError) as error:
        return False, str(error)
    detail = result.stdout.strip() if result.returncode == 0 else result.stderr.strip() or result.stdout.strip()
    return result.returncode == 0, detail
