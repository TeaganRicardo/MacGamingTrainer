"""Selection tests; no LLDB, game, or external interpreter is started."""

import os
from pathlib import Path
import sys
from types import ModuleType
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from games.hades import debugger_toolchain  # noqa: E402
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
    with patch.object(debugger_toolchain.importlib, 'import_module', return_value=custom_lldb) as load:
        assert debugger_toolchain.import_hades_lldb(4) is custom_lldb
        load.assert_called_once_with('lldb')

with patch.object(sys, 'platform', 'linux'):
    assert debugger_toolchain.hades_debugger_python({variable: configured_python}) is None

with patch.object(sys, 'platform', 'darwin'):
    try:
        debugger_toolchain.hades_debugger_python({variable: 'bin/python3'})
    except ValueError as error:
        assert 'absolute path' in str(error)
    else:
        raise AssertionError('an ambiguous relative interpreter was accepted')

print('hades_debugger_toolchain_ok')
