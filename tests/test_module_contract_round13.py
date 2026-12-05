import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
fixture = root / 'ContractFixtures/reference_module'
game_id = 'reference_fixture'
checkout_backend_module = root / 'Backend/games' / game_id
checkout_frontend = root / 'Sources/ReferenceFixture'

assert fixture.is_dir()
assert not checkout_backend_module.exists() and not checkout_frontend.exists()

with tempfile.TemporaryDirectory(prefix='mgt-module-contract-') as td:
    project = Path(td) / 'project'
    backend_module = project / 'Backend/games' / game_id
    frontend = project / 'Sources/ReferenceFixture'
    tools = project / 'Tools'

    (project / 'Backend/games').mkdir(parents=True)
    (project / 'Sources').mkdir(parents=True)
    tools.mkdir(parents=True)

    # Install the reference fixture and the minimum shared project surface into
    # an isolated temporary project. The repository checkout is never mutated.
    shutil.copytree(fixture / 'backend', backend_module)
    shutil.copytree(fixture / 'frontend', frontend)
    shutil.copytree(root / 'Backend/core', project / 'Backend/core')
    shutil.copytree(root / 'Sources/Core', project / 'Sources/Core')
    shutil.copy2(root / 'Sources/App.swift', project / 'Sources/App.swift')
    shutil.copy2(root / 'Info.plist', project / 'Info.plist')
    for name in (
        'module_inventory.py',
        'module_support.py',
        'supported_build.py',
        'validate_game_module.py',
        'generate_game_binding.py',
        'swift_module_layout.py',
        'product_support.py',
    ):
        shutil.copy2(root / 'Tools' / name, tools / name)

    env = os.environ.copy()
    env['PYTHONDONTWRITEBYTECODE'] = '1'

    all_output = subprocess.check_output([
        'python3', str(tools / 'validate_game_module.py'), '--all'
    ], text=True, cwd=project, env=env)
    assert all_output.strip() == f'{game_id}: ok', all_output

    normalized = json.loads(subprocess.check_output([
        'python3', str(tools / 'validate_game_module.py'), game_id, '--json'
    ], text=True, cwd=project, env=env))
    assert normalized['id'] == game_id
    assert normalized['frontend']['moduleType'] == 'ReferenceFixtureGameModule'
    assert normalized['appResources'] == [
        {
            'source': 'Sources/ReferenceFixture/Presentation/Localization/reference_fixture.zh-CN.json',
            'destination': 'reference_fixture.zh-CN.json',
        },
        {
            'source': 'Sources/ReferenceFixture/Presentation/Localization/reference_fixture.en.json',
            'destination': 'reference_fixture.en.json',
        },
    ]
    assert normalized['commandContract'] == {
        'metadata': 'games.reference_fixture.command_contract:command_metadata',
        'enumName': 'ReferenceFixtureCommand',
        'defaultTimeoutSeconds': 6.0,
    }
    assert normalized['nativeLibraries'] == []
    assert normalized['buildRequirements'] == {
        'lldbPython': False,
        'processTimeWarp': False,
        'debuggerEntitlement': False,
        'entitlements': '',
    }
    assert normalized['saveManagement'] == {
        'supported': True, 'hotBackup': True, 'restorePolicy': 'hotPreferred', 'stagedRestore': True,
    }

    # Removing optional capabilities leaves a minimal valid module.
    manifest_path = backend_module / 'module.json'
    base_manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    minimal = dict(base_manifest)
    minimal.pop('appResources', None)
    minimal.pop('commandContract', None)
    minimal.pop('saveManagement', None)
    manifest_path.write_text(json.dumps(minimal), encoding='utf-8')
    minimal_normalized = json.loads(subprocess.check_output([
        'python3', str(tools / 'validate_game_module.py'), game_id, '--json'
    ], text=True, cwd=project, env=env))
    assert minimal_normalized['appResources'] == []
    assert 'commandContract' not in minimal_normalized
    assert 'saveManagement' not in minimal_normalized
    manifest_path.write_text(json.dumps(base_manifest), encoding='utf-8')

    # Modules that return full observations need no replay callback override.
    # Cached delivery must remain byte-identical and must not execute a prior
    # action again, even after a newer command changed the live module state.
    subprocess.run(['python3', '-c', '''
import sys
sys.path.insert(0, 'Backend')
from core.registry import create_adapter
from core.protocol import JsonlRequestRouter
adapter = create_adapter('reference_fixture')
router = JsonlRequestRouter(adapter)
request = {'id': 'enable', 'command': 'set_enabled', 'params': {'value': True}}
first = router.handle_encoded(request)
router.handle({'id': 'disable', 'command': 'set_enabled', 'params': {'value': False}})
assert router.handle_encoded(request) == first
assert adapter.enabled is False
assert router.handle({'id': 'observe', 'command': 'status', 'params': {}})['result']['enabled'] is False
router.close()
'''], check=True, cwd=project, env=env)

    # Native code is an optional selected-module build input. Validate real
    # declarations in this isolated module; Core/reference need no Hades code.
    manifest = backend_module / 'module.json'
    original_manifest = manifest.read_text()
    manifest.write_text(json.dumps({**json.loads(original_manifest), 'steamAppId': '42/invalid'}))
    refused = subprocess.run([
        'python3', str(tools / 'validate_game_module.py'), game_id
    ], text=True, capture_output=True, cwd=project, env=env)
    assert refused.returncode == 2 and 'steamAppId' in refused.stderr, refused

    native_source = backend_module / 'native/Query.c'
    native_source.parent.mkdir(exist_ok=True)
    native_source.write_text('int fixture_query(void) { return 1; }\n')
    declaration = {'source': 'native/Query.c', 'filename': 'libFixtureQuery.dylib'}
    declared = json.loads(original_manifest)
    declared['nativeLibraries'] = [declaration]
    manifest.write_text(json.dumps(declared))
    built = json.loads(subprocess.check_output([
        'python3', str(tools / 'validate_game_module.py'), game_id, '--json'
    ], text=True, cwd=project, env=env))
    assert built['nativeLibraries'] == [declaration]
    for invalid in (
        [{'source': '../outside.c', 'filename': 'libFixtureQuery.dylib'}],
        [{'source': 'native/missing.c', 'filename': 'libFixtureQuery.dylib'}],
        [{'source': 'native/Query.c', 'filename': '../outside.dylib'}],
        [declaration, declaration],
    ):
        declared['nativeLibraries'] = invalid
        manifest.write_text(json.dumps(declared))
        refused = subprocess.run([
            'python3', str(tools / 'validate_game_module.py'), game_id
        ], text=True, capture_output=True, cwd=project, env=env)
        assert refused.returncode != 0 and 'nativeLibraries' in refused.stderr, refused
    manifest.write_text(original_manifest)

    # Both declaration orders must reject a file occupying another resource's
    # parent directory, before package staging can fail partway through.
    for destinations in (('assets', 'assets/entry.json'), ('assets/entry.json', 'assets')):
        declared = json.loads(original_manifest)
        for resource, destination in zip(declared['appResources'], destinations):
            resource['destination'] = destination
        manifest.write_text(json.dumps(declared))
        refused = subprocess.run([
            'python3', str(tools / 'validate_game_module.py'), game_id,
        ], text=True, capture_output=True, cwd=project, env=env)
        assert refused.returncode == 2 and 'overlapping' in refused.stderr, refused
    manifest.write_text(original_manifest)

    subprocess.run(['python3', '-c', '''
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
sys.path.insert(0, 'Tools')
import product_support as product
from module_support import ManifestError

def rejected(callback):
    try:
        callback()
    except ManifestError:
        return
    raise AssertionError('ambiguous Swift module ownership was accepted')

def module(name, source):
    return {'name': name, 'role': 'game', 'sources': [source], 'dependencies': []}

for pair in (
    [module('First', 'Sources/Core'), module('Second', 'Sources/Core/Nested')],
    [module('First', 'Sources/Core/Nested'), module('Second', 'Sources/Core')],
    [module('Duplicate', 'Sources/Core'), module('Duplicate', 'Sources/ReferenceFixture')],
    [module('Duplicate', 'Sources/Core'), module('duplicate', 'Sources/ReferenceFixture')],
):
    rejected(lambda: product.swift_module_sources(pair, Path.cwd(), Path('Generated')))

frontends = [SimpleNamespace(id=str(i), frontend=SimpleNamespace(
    swift_module='Duplicate', source_directory=source,
)) for i, source in enumerate(('Sources/ReferenceFixture', 'Sources/Other'))]
with patch.object(product, 'load_manifest', side_effect=frontends), patch.object(product, 'generate_module_sources') as generate:
    rejected(lambda: product.swift_library_modules(('first', 'second'), Path('Generated')))
    generate.assert_not_called()
'''], check=True, cwd=project, env=env)

    generated = project / 'Generated'
    subprocess.run([
        'python3', str(tools / 'generate_game_binding.py'), game_id, '--module-sources', str(generated)
    ], check=True, cwd=project, env=env)
    binding = generated / 'ReferenceFixture/GameBinding.generated.swift'
    catalog = generated / 'TrainerApp/TrainerGameCatalog.generated.swift'
    text = binding.read_text()
    assert 'import TrainerCore\n' in text
    assert 'package enum ReferenceFixtureGameModuleBinding' in text
    assert 'expectedHostProtocolVersion: 6' in text
    assert 'expectedModuleProtocolVersion: 1' in text
    assert 'supportsSaveManagement: true' in text
    assert 'import ReferenceFixture\n' in catalog.read_text()

    core = sorted((project / 'Sources/Core').rglob('*.swift'))
    frontend_sources = sorted(frontend.rglob('*.swift'))
    sources = [project / 'Sources/App.swift'] + core + frontend_sources + [
        binding,
        catalog,
    ]
    swiftc = shutil.which('swiftc')
    if not swiftc:
        raise SystemExit('swiftc required for module contract test')
    subprocess.run(
        [swiftc, '-frontend', '-parse', *map(str, sources)],
        check=True,
        cwd=project,
    )

    generic = (
        (project / 'Sources/App.swift').read_text()
        + '\n'
        + '\n'.join(path.read_text() for path in (project / 'Sources/Core').rglob('*.swift'))
        + '\n'
        + '\n'.join(path.read_text() for path in (project / 'Backend/core').rglob('*.py'))
        + '\n'
        + (root / 'build.sh').read_text()
        + '\n'
        + (root / 'Tools/module_support.py').read_text()
        + '\n'
        + (root / 'Tools/module_inventory.py').read_text()
    )
    assert 'ReferenceFixture' not in generic
    assert 'reference_fixture' not in generic
    assert 'hades2' not in generic
    assert 'ui_terminology.json' not in generic
    # Comments count: Core must not name a module even to explain a decision.
    assert 'Hades' not in generic

# Even successful execution must leave the source checkout untouched.
assert not checkout_backend_module.exists()
assert not checkout_frontend.exists()

print('module_contract_round13_ok')
