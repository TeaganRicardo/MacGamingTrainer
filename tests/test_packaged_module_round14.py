import json
import os
import shutil
import subprocess
import sys
import tempfile
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

root = Path(__file__).resolve().parents[1]
fixture = root / 'ContractFixtures/reference_module'
sys.path.insert(0, str(root / 'Tools'))
from package_app import build_python_runtime_metadata, smoke_packaged_adapters, verify_python_runtime_metadata

runtime_source = json.loads((root / 'Tools/python_runtime.json').read_text())
architecture = next(iter(runtime_source['distributions']))
runtime_metadata = build_python_runtime_metadata(runtime_source, [architecture])
assert verify_python_runtime_metadata(runtime_source, runtime_metadata) == runtime_metadata
for field in ('schemaVersion', 'provider', 'release', 'version'):
    invalid = deepcopy(runtime_source)
    del invalid[field]
    try:
        build_python_runtime_metadata(invalid, [architecture])
    except ValueError:
        pass
    else:
        raise AssertionError(f'missing runtime {field} was accepted')
for field, value in (('target', ''), ('url', ''), ('sha256', 'invalid')):
    invalid = deepcopy(runtime_source)
    invalid['distributions'][architecture][field] = value
    copied_invalid = {**runtime_metadata, 'distributions': {architecture: invalid['distributions'][architecture]}}
    try:
        verify_python_runtime_metadata(invalid, copied_invalid)
    except ValueError:
        pass
    else:
        raise AssertionError(f'invalid matching runtime {field} was accepted')

with tempfile.TemporaryDirectory(prefix='mgt-packaged-module-') as temporary:
    package = Path(temporary) / 'MacGamingTrainer.app/Contents/Resources'
    backend = package / 'Backend'
    reference = package / 'Modules/reference_fixture'

    (backend / 'games').mkdir(parents=True)
    shutil.copytree(root / 'Backend/core', backend / 'core')
    shutil.copy2(root / 'Backend/games/__init__.py', backend / 'games/__init__.py')
    (backend / 'MODULE_LAYOUT').write_bytes(b'packaged\n')
    shutil.copytree(fixture / 'backend', reference / 'backend')
    shutil.copy2(fixture / 'module.json', reference / 'module.json')

    # Repeated importable calls must validate each requested tree. The second
    # call cannot reuse the first call's registry/adapter module cache.
    empty_backend = Path(temporary) / 'empty-backend'
    empty_backend.mkdir()
    with patch.dict(os.environ, {'HOME': str(Path(temporary) / 'smoke-home')}):
        smoke_packaged_adapters(backend, False, ['reference_fixture'])
        try:
            smoke_packaged_adapters(empty_backend, False, ['reference_fixture'])
        except ValueError as error:
            assert 'core' in str(error)
        else:
            raise AssertionError('empty staged backend reused the preceding adapter imports')

    # An inherited checkout must not win merely because the correct backend
    # already occurs later on PYTHONPATH.
    shadow = Path(temporary) / 'shadow/core'
    shadow.mkdir(parents=True)
    (shadow / '__init__.py').write_text('raise RuntimeError("unexpected shadow core")\n')
    proc = subprocess.Popen(
        [sys.executable, '-u', str(backend / 'core/server.py'), '--game', 'reference_fixture'],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env={**os.environ, 'HOME': str(package.parent.parent.parent / 'home'),
             'PYTHONPATH': os.pathsep.join((str(shadow.parent), str(backend.resolve())))},
    )
    try:
        assert proc.stdin and proc.stdout

        def request(request_id, command, params=None):
            proc.stdin.write(json.dumps({
                'id': request_id,
                'command': command,
                'params': params or {},
            }) + '\n')
            proc.stdin.flush()
            return json.loads(proc.stdout.readline())

        hello = request('hello', 'hello')
        assert hello['ok'] is True
        assert hello['gameID'] == 'reference_fixture'
        assert hello['moduleProtocolVersion'] == 1
        assert hello['result']['game']['displayName'] == 'Reference Fixture'
        assert 'saveManagement' in hello['result']['game']

        save_list = request('save-list', 'core.save.list')
        assert save_list['ok'] is True, save_list
        assert save_list['result']['snapshots'] == []

        connect = request('connect', 'connect')
        assert connect['ok'] is True
        assert connect['result'] == {'connected': True, 'enabled': False}

        enabled = request('enable', 'set_enabled', {'value': True})
        assert enabled['ok'] is True
        assert enabled['result'] == {'connected': True, 'enabled': True}

        disabled = request('disable', 'disable_all')
        assert disabled['ok'] is True
        assert disabled['result'] == {'connected': True, 'enabled': False}

        profiles = request('profiles-list', 'list_profiles')
        assert profiles['ok'] is True
        assert profiles['result'] == {'profiles': []}

        saved = request('profiles-save', 'save_profile', {
            'name': 'default',
            'shortcuts': {'_layoutVersion': 1, 'toggleFeature': {'keyCode': 18, 'modifiers': 2304, 'keyLabel': '1'}},
        })
        assert saved['ok'] is True
        assert [row['name'] for row in saved['result']['profiles']] == ['default']

        assert request('enable-before-load', 'set_enabled', {'value': True})['result']['enabled'] is True
        loaded = request('profiles-load', 'load_profile', {'name': 'default'})
        assert loaded['ok'] is True
        assert loaded['result']['enabled'] is False
        assert loaded['result']['shortcuts'] == {
            '_layoutVersion': 1,
            'toggleFeature': {'keyCode': 18, 'modifiers': 2304, 'keyLabel': '1'},
        }

        diagnostics = request('diag', 'diagnostics')
        assert diagnostics['ok'] is True
        assert [check['id'] for check in diagnostics['result']['diagnostics']['checks']] == [
            'backend_session',
            'profile_store',
        ]
        assert diagnostics['result']['diagnostics']['checks'][1]['detailArguments'] == ['1']

        deleted = request('profiles-delete', 'delete_profile', {'name': 'default'})
        assert deleted['ok'] is True
        assert deleted['result'] == {'profiles': []}

        status = request('status', 'status')
        assert status['ok'] is True
        assert status['result'] == {'connected': True, 'enabled': False}
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)

from reference_module_project import MODULE_ID, create_project
with tempfile.TemporaryDirectory(prefix='mgt-packaged-debugger-') as temporary:
    project = Path(temporary) / 'project'
    create_project(project)
    shutil.copytree(root / 'Backend/debugger', project / 'Backend/debugger', ignore=shutil.ignore_patterns('__pycache__'))
    app_data = json.loads((root / 'app.json').read_text(encoding='utf-8'))
    app_data['modules'] = [MODULE_ID]
    (project / 'app.json').write_text(json.dumps(app_data), encoding='utf-8')
    manifest_path = project / 'Modules' / MODULE_ID / 'module.json'
    manifest_data = json.loads(manifest_path.read_text(encoding='utf-8'))
    manifest_data['buildRequirements']['lldbPython'] = True
    manifest_data['buildRequirements']['processTimeWarp'] = True
    manifest_path.write_text(json.dumps(manifest_data), encoding='utf-8')
    contents = Path(temporary) / 'Contents'
    backend = contents / 'Resources/Backend'
    source = (root / 'build.sh').read_text()
    stage_line = '"$PYTHON" "$PACKAGE_APP" stage-runtime "$NORMALIZED_MANIFEST" "$ROOT" "${CONTENTS}/Resources"'
    assert stage_line in source, 'build.sh must stage backend through Tools/package_app.py stage-runtime'
    selection_manifest = Path(temporary) / 'selection.json'
    selection_json = subprocess.check_output(
        [sys.executable, str(project / 'Tools/product_support.py'), MODULE_ID],
        cwd=project,
        text=True,
    )
    selection_manifest.write_text(selection_json, encoding='utf-8')
    subprocess.run(
        ['bash', '-eu', '-c', stage_line],
        env={
            **os.environ,
            'PYTHON': sys.executable,
            'PACKAGE_APP': str(project / 'Tools/package_app.py'),
            'NORMALIZED_MANIFEST': str(selection_manifest),
            'ROOT': str(project),
            'CONTENTS': str(contents),
        },
        check=True,
    )
    imported = subprocess.run([sys.executable, '-I', '-c', '''
import pathlib,sys
backend=pathlib.Path(sys.argv[1]).resolve()
sys.path.insert(0,str(backend))
import debugger.lldb_time_warp as driver
assert pathlib.Path(driver.__file__).resolve()==backend/'debugger/lldb_time_warp.py'
assert 'lldb' not in sys.modules, 'Importing a packaged driver should not attach or load LLDB'
''', str(backend)], cwd=temporary, text=True, capture_output=True)
    assert imported.returncode == 0, imported.stdout + '\n' + imported.stderr

print('packaged_module_round14_and_debugger_imports_ok')
