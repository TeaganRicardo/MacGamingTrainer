"""Selection tests; no LLDB, game, or external interpreter is started."""

import io
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import ModuleType
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'Modules/hades/tools'))

from hades_lldb_runtime import APP_DIR, LIBRARIES, LICENSES, PYTHON_ABI, stage  # noqa: E402
from core.sidecar import SidecarStartError  # noqa: E402
from games.hades import debugger_toolchain, time_warp_worker  # noqa: E402
from games.hades.client import HadesRuntimeClient  # noqa: E402

variable = 'MGT_HADES_LLDB_PYTHON'
configured_python = '/tools/LLDB Preview/bin/python3'
with patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {}, clear=True):
    default = HadesRuntimeClient._new_sidecar()
    assert list(default.command[:2]) == ['/usr/bin/xcrun', 'python3']
    with patch.object(debugger_toolchain, 'import_sidecar_lldb') as system_loader:
        assert debugger_toolchain.import_hades_lldb(4) is system_loader.return_value
        system_loader.assert_called_once_with(4)

with patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {
    variable: configured_python, 'PYTHONHOME': '/other/stdlib', 'PYTHONPATH': '/other/packages',
}):
    selected = HadesRuntimeClient._new_sidecar()
    assert list(selected.command) == [configured_python, '-u', '-m', 'games.hades.time_warp_worker']
    assert selected.env['PYTHONPATH'] == str(ROOT / 'Backend')
    assert selected.env['PYTHONNOUSERSITE'] == '1'
    assert 'PYTHONHOME' not in selected.env
    custom_lldb = ModuleType('lldb')
    custom_lldb.SBDebugger = object()
    with patch.object(debugger_toolchain.importlib, 'import_module', return_value=custom_lldb) as load:
        assert debugger_toolchain.import_hades_lldb(4) is custom_lldb
        load.assert_called_once_with('lldb')

with TemporaryDirectory() as prefix, patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {}, clear=True):
    bundled = Path(prefix) / 'HadesLLDB'
    bundled.mkdir()
    with patch.object(sys, 'prefix', prefix):
        packages = debugger_toolchain.packaged_hades_lldb()
        selected = HadesRuntimeClient._new_sidecar()
        assert selected.command[0] == sys.executable
        assert selected.env['PYTHONPATH'] == os.pathsep.join((str(packages), str(ROOT / 'Backend')))
        custom_lldb = ModuleType('lldb')
        custom_lldb.SBDebugger = object()
        with patch.object(debugger_toolchain.importlib, 'import_module', return_value=custom_lldb) as load:
            assert debugger_toolchain.import_hades_lldb(4) is custom_lldb
            load.assert_called_once_with('lldb')

with patch.object(sys, 'platform', 'linux'):
    assert debugger_toolchain.hades_debugger_python({variable: configured_python}) is None

with (
    patch.object(sys, 'platform', 'darwin'),
    patch.dict(os.environ, {variable: 'bin/python3', 'MGT_MAILBOX_RENDEZVOUS': '0'}),
    patch.object(debugger_toolchain.subprocess, 'Popen') as launch,
):
    # Legacy mode constructs the sidecar during adapter startup for offline tools.
    runtime = HadesRuntimeClient(recovery=None)
    try:
        runtime.sidecar.start()
    except SidecarStartError as error:
        assert 'absolute path' in str(error)
    else:
        raise AssertionError('an ambiguous relative interpreter was accepted')
    launch.assert_not_called()

for method in ('bootstrap_mailbox', 'connect'):
    request = io.StringIO(json.dumps({'id': method, 'method': method}) + '\n')
    reply = io.StringIO()
    with (
        patch.object(sys, 'platform', 'darwin'),
        patch.dict(os.environ, {variable: configured_python}),
        patch.object(sys, 'stdin', request),
        patch.object(sys, 'stdout', reply),
        patch.object(debugger_toolchain.importlib, 'import_module', side_effect=ModuleNotFoundError('lldb')),
        patch.object(debugger_toolchain, 'import_sidecar_lldb') as stock_loader,
    ):
        assert time_warp_worker.main() == 0
        stock_loader.assert_not_called()
    rejected = json.loads(reply.getvalue())
    assert rejected['id'] == method
    assert rejected['error']['code'] == 'debugger_configuration'
    assert rejected['error']['presentation'] == 'hades.error.debuggerStart'
    assert rejected['state'] == {}

with TemporaryDirectory() as directory:
    root = Path(directory)
    cache = root / 'toolchain'
    python_root = root / 'Python'
    assert not stage(cache, python_root)
    files = [
        *(f'lib/{name}' for name in LIBRARIES),
        'bin/lldb-argdumper', f'{PYTHON_ABI}/lldb/__init__.py',
        *(f'licenses/{name}/{filename}' for name, filenames in LICENSES.items() for filename in filenames),
    ]
    for relative in files:
        source = cache / relative
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_text(relative)
    extension = cache / PYTHON_ABI / 'lldb/native/_lldb.abi3.so'
    extension.parent.mkdir()
    extension.symlink_to('../../../../liblldbPluginScriptInterpreterPython.23.1.dylib')
    assert stage(cache, python_root)
    staged = python_root / APP_DIR / extension.relative_to(cache)
    assert staged.is_symlink() and staged.read_text().endswith('Python.23.1.dylib')

print('hades_debugger_toolchain_ok')
