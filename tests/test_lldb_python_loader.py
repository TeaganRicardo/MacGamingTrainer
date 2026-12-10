"""Xcode-selected LLDB resolution, ABI/layout fallback, and a shared lookup budget."""

from __future__ import annotations

from contextlib import contextmanager
from importlib.machinery import EXTENSION_SUFFIXES
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.macho import CPU_TYPE_ARM64, LC_UUID, MH_DYLIB, MH_MAGIC_64  # noqa: E402
from debugger import lldb_python as loader  # noqa: E402

FIND = ['/usr/bin/xcrun', '--find', 'lldb']
FALLBACK = ['/usr/bin/xcrun', 'lldb', '-P']


@contextmanager
def isolated_imports():
    with patch.dict(sys.modules), patch.object(sys, 'path', sys.path.copy()):
        for name in tuple(sys.modules):
            if name in ('_lldb', 'lldb') or name.startswith('lldb.'):
                sys.modules.pop(name)
        yield


def xcode(root: Path, source: str) -> tuple[Path, Path, Path]:
    contents = root / 'Contents'
    tool = contents / 'Developer/usr/bin/lldb'
    tool.parent.mkdir(parents=True)
    tool.touch()
    framework = contents / 'SharedFrameworks/LLDB.framework'
    python = framework / 'Resources/Python'
    package = python / 'lldb'
    package.mkdir(parents=True)
    dylib = framework / 'LLDB'
    dylib.write_bytes(struct.pack('<8I2I16s', MH_MAGIC_64, CPU_TYPE_ARM64, 0, MH_DYLIB, 1, 24, 0, 0,
                                  LC_UUID, 24, bytes(16)))
    (package / ('_lldb' + EXTENSION_SUFFIXES[0])).symlink_to(dylib)
    (package / '__init__.py').write_text(source)
    return tool, contents / 'Developer/Library/Frameworks/Python3.framework/Versions/test', python


def get_module(tool, fallback, *, budget=3):
    def run(command, *, timeout, shell, text):
        assert 0 < timeout <= budget and shell is False and text
        if command == FIND:
            return str(tool)
        assert command == FALLBACK
        return str(fallback)

    with patch.object(subprocess, 'check_output', side_effect=run) as command:
        loaded = loader.import_sidecar_lldb(budget)
        return loaded, [call.args[0] for call in command.call_args_list]


with tempfile.TemporaryDirectory() as temp, patch.object(loader, 'machine', return_value='arm64'):
    root = Path(temp)
    default, default_python, default_modules = xcode(root / 'Default Xcode.app', 'selected = "default"')
    selected, selected_python, selected_modules = xcode(root / 'Selected Xcode.app', 'selected = "override"')
    fallback = root / 'lldb-reported-python'
    fallback_package = fallback / 'lldb'
    fallback_package.mkdir(parents=True)
    (fallback_package / '__init__.py').write_text('selected = "fallback"')

    developer_dir = selected.parents[2]
    with patch.dict(os.environ, {'DEVELOPER_DIR': str(developer_dir)}):
        for tool, python, modules, marker in (
            (default, default_python, default_modules, 'default'),
            (selected, selected_python, selected_modules, 'override'),
        ):
            with isolated_imports(), patch.object(sys, 'base_prefix', str(python)):
                loaded, calls = get_module(tool, fallback)
                assert loaded.selected == marker and Path(loaded.__file__).resolve().parent == (modules / 'lldb').resolve()
                assert calls == [FIND], calls

    alternate_toolchain = selected.parents[2] / 'Toolchains/Alternative.xctoolchain/usr/bin/lldb'
    for tool, python in ((selected, default_python), (alternate_toolchain, selected_python)):
        with isolated_imports(), patch.object(sys, 'base_prefix', str(python)):
            loaded, calls = get_module(tool, fallback)
            assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]

    selected.unlink()
    selected.symlink_to(default)
    with isolated_imports(), patch.object(sys, 'base_prefix', str(selected_python)):
        loaded, calls = get_module(selected, fallback)
        assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]
    selected.unlink()
    selected.touch()

    with (
        isolated_imports(),
        patch.object(sys, 'base_prefix', str(selected_python)),
        patch.object(loader, 'machine', return_value='x86_64'),
    ):
        loaded, calls = get_module(selected, fallback)
        assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]

    selected_ext = selected_modules / 'lldb' / ('_lldb' + EXTENSION_SUFFIXES[0])
    selected_ext.unlink()
    selected_ext.with_name('_lldb.wrong-python-abi.so').touch()
    with isolated_imports(), patch.object(sys, 'base_prefix', str(selected_python)):
        loaded, calls = get_module(selected, fallback)
        assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]
    # A same-ABI extension pointing at another Xcode does not pin this Xcode.
    selected_ext.symlink_to(default_modules.parents[1] / 'LLDB')
    with isolated_imports(), patch.object(sys, 'base_prefix', str(selected_python)):
        loaded, calls = get_module(selected, fallback)
        assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]

    selected_ext.unlink()
    selected_ext.symlink_to(selected_modules.parents[1] / 'LLDB')
    selected_package = selected_modules / 'lldb'
    (selected_package / 'partial.py').touch()
    for error in (ImportError, OSError):
        (selected_package / '__init__.py').write_text(f'from . import partial\nraise {error.__name__}("fixture failure")')
        with isolated_imports(), patch.object(sys, 'base_prefix', str(selected_python)):
            loaded, calls = get_module(selected, fallback)
            assert loaded.selected == 'fallback' and calls == [FIND, FALLBACK]
            assert str(selected_modules.resolve()) not in sys.path and 'lldb.partial' not in sys.modules

    (fallback_package / '__init__.py').write_text('raise ImportError("LLDB -P fixture failure")')
    with isolated_imports(), patch.object(sys, 'base_prefix', str(selected_python)):
        try:
            get_module(selected, fallback)
        except ImportError as error:
            assert 'LLDB -P fixture failure' in str(error)
        else:
            raise AssertionError('the authoritative import error was lost')
        assert str(selected_modules.resolve()) not in sys.path and str(fallback) not in sys.path
        assert 'lldb.partial' not in sys.modules
    (fallback_package / '__init__.py').write_text('selected = "fallback"')

    find_error = subprocess.CalledProcessError(1, FIND)
    with (
        isolated_imports(),
        patch.object(subprocess, 'check_output', side_effect=[find_error, str(fallback)]) as run,
        patch.object(loader, 'monotonic', side_effect=[0, 2]),
    ):
        assert loader.import_sidecar_lldb(3).selected == 'fallback'
        assert run.call_args_list[0].kwargs['timeout'] == 3
        assert run.call_args_list[1].kwargs['timeout'] == 1

    with (
        isolated_imports(),
        patch.object(subprocess, 'check_output', side_effect=find_error) as run,
        patch.object(loader, 'monotonic', side_effect=[0, 3]),
    ):
        try:
            loader.import_sidecar_lldb(3)
        except subprocess.TimeoutExpired as error:
            assert error.cmd == FALLBACK and run.call_count == 1
        else:
            raise AssertionError('fallback received a new timeout after the lookup deadline')

# A build's bundled binding belongs to the App's Python and wins over Xcode's.
with tempfile.TemporaryDirectory() as temp, patch.object(sys, 'platform', 'darwin'):
    root = Path(temp)
    tool, _, _ = xcode(root / 'Xcode.app', 'selected = "xcode"')
    prefix = root / 'Python'
    packages = prefix / f'BundledLLDB/lib/python{sys.version_info.major}.{sys.version_info.minor}/site-packages'
    (packages / 'lldb').mkdir(parents=True)
    (packages / 'lldb/__init__.py').write_text('selected = "bundled"')
    backend = root / 'Backend'
    debugserver = root / 'Xcode.app/Contents/SharedFrameworks/LLDB.framework/Resources/debugserver'

    environment = {'PYTHONPATH': '/other', 'PYTHONHOME': '/other/home'}
    assert loader.lldb_worker_interpreter(environment, backend) == ['/usr/bin/xcrun', 'python3']
    assert environment == {'PYTHONPATH': '/other', 'PYTHONHOME': '/other/home'}

    with patch.object(sys, 'prefix', str(prefix)):
        assert loader.bundled_lldb_packages() == packages
        assert loader.lldb_worker_interpreter(environment, backend) == [sys.executable]
        assert environment == {'PYTHONPATH': os.pathsep.join((str(packages), str(backend))), 'PYTHONNOUSERSITE': '1'}

        with isolated_imports(), patch.dict(os.environ, clear=True):
            loaded, calls = get_module(tool, None)
            assert loaded.selected == 'bundled' and calls == [FIND]
            assert os.environ['LLDB_DEBUGSERVER_PATH'] == str(debugserver.resolve())
        with isolated_imports(), patch.dict(os.environ, {'LLDB_DEBUGSERVER_PATH': '/selected/debugserver'}, clear=True):
            loaded, calls = get_module(tool, None)
            assert loaded.selected == 'bundled' and calls == []
            assert os.environ['LLDB_DEBUGSERVER_PATH'] == '/selected/debugserver'

        with patch.object(sys, 'platform', 'linux'):
            assert loader.bundled_lldb_packages() is None

print('lldb_python_loader_ok')
