"""Selection tests; no LLDB, game, or external interpreter is started."""

import io
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import ModuleType, SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.sidecar import SidecarStartError  # noqa: E402
from debugger.lldb_python import bundled_lldb_packages  # noqa: E402
from games.hades import config, debugger_toolchain, time_warp_worker  # noqa: E402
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
    bundled = Path(prefix) / 'BundledLLDB'
    bundled.mkdir()
    with patch.object(sys, 'prefix', prefix):
        packages = bundled_lldb_packages()
        selected = HadesRuntimeClient._new_sidecar()
        assert selected.command[0] == sys.executable
        assert selected.env['PYTHONPATH'] == os.pathsep.join((str(packages), str(ROOT / 'Backend')))
        custom_lldb = ModuleType('lldb')
        custom_lldb.SBDebugger = object()
        with patch.object(debugger_toolchain.importlib, 'import_module', return_value=custom_lldb) as load:
            assert debugger_toolchain.import_hades_lldb(4) is custom_lldb
            load.assert_called_once_with('lldb')

# Diagnostics must report its own worker, even when the stock CLI and the
# selected binding disagree. Neither check starts the debugger worker.
with TemporaryDirectory() as prefix, patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {}, clear=True):
    (Path(prefix) / 'BundledLLDB').mkdir()
    with patch.object(sys, 'prefix', prefix):
        worker = HadesRuntimeClient._new_sidecar()
        with patch('subprocess.run') as run:
            def bundled_check(command, **kwargs):
                if command[:1] == [sys.executable]:
                    return SimpleNamespace(returncode=0, stdout='bundled binding', stderr='')
                return SimpleNamespace(returncode=1, stdout='', stderr='stock CLI unavailable')
            run.side_effect = bundled_check
            assert config.probe_lldb_python() == (True, 'bundled binding')
            command = run.call_args.args[0]
            assert command[:2] == [worker.command[0], '-c']
            assert run.call_args.kwargs['env'] == worker.env
            assert str(run.call_args.kwargs['cwd']) == worker.cwd
            assert command[-3:-1] == ['games.hades.debugger_toolchain', 'import_hades_lldb']
            assert config.probe_lldb() == (False, 'stock CLI unavailable')

with patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {variable: configured_python}, clear=True):
    with patch('subprocess.run') as run:
        def override_failure(command, **kwargs):
            if command[0] == configured_python:
                return SimpleNamespace(returncode=1, stdout='', stderr='selected binding is broken')
            return SimpleNamespace(returncode=0, stdout='healthy stock CLI', stderr='')
        run.side_effect = override_failure
        assert config.probe_lldb() == (True, 'healthy stock CLI')
        assert config.probe_lldb_python() == (False, 'selected binding is broken')
        assert run.call_args.args[0][:2] == [configured_python, '-c']

with patch.object(sys, 'platform', 'darwin'), patch.dict(os.environ, {variable: 'bin/python3'}, clear=True):
    with patch('subprocess.run') as run:
        ok, detail = config.probe_lldb_python()
        assert not ok and 'absolute path' in detail
        run.assert_not_called()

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

print('hades_debugger_toolchain_ok')
