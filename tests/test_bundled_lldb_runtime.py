"""Stage the optional runtime and check the native pilot without a toolchain or debugger."""

from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / 'Tools'), str(ROOT / 'tests/fixtures/lldb_worker')]

import measure  # noqa: E402
import module_support  # noqa: E402
from bundled_lldb_runtime import APP_DIR, LIBRARIES, LICENSES, PYTHON_ABI, stage  # noqa: E402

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


def deployment_probe(versions, *, platform='MACOS'):
    # No debugger lookup, child launch or architecture inferred from the test machine.
    def prepare(root, build, python, native_build, *, extra_flags):
        assert extra_flags == ('-mmacosx-version-min=13.2',)
        moved = root / 'extracted elsewhere'
        for relative, version in versions.items():
            path = moved / relative
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_text(version)
        return moved / 'bin/worker'

    def run(command, **options):
        if command[0] == 'codesign':
            return subprocess.CompletedProcess(command, 0)
        assert command[:-1] == ['xcrun', 'vtool', '-arch', measure.WORKER_ARCH, '-show-build'], command
        value = Path(command[-1]).read_text()
        result = f'cmd LC_BUILD_VERSION\n cmdsize 32\n platform {platform}\n minos {value}\n sdk 16.0\n'
        return subprocess.CompletedProcess(command, 0, result)

    output = StringIO()
    argv = ['measure.py', 'App', 'build', '--native-build', 'native', '--check-deployment']
    with (
        patch.object(sys, 'argv', argv),
        patch.object(measure, 'prepare', prepare),
        patch.object(module_support, 'load_product_declaration', return_value={'minimumMacOS': '13.2'}),
        patch.object(subprocess, 'run', side_effect=run),
        redirect_stdout(output),
    ):
        try:
            measure.main()
        except SystemExit as error:
            assert error.code and 'require newer' in str(error), error
            failed = True
        else:
            failed = False
    report = json.loads(output.getvalue())
    assert failed == bool(report['incompatibleImages'])
    assert report['imageMinimumMacOS'] == versions
    return report['incompatibleImages']


images = {'bin/worker': '13.2.0', 'lib/runtime.dylib': '12.6', 'lib/dependency.dylib': '13.2'}
assert deployment_probe(images) == []
images.update({'bin/worker': '13.2.1', 'lib/dependency.dylib': '13.10'})
assert deployment_probe(images) == ['bin/worker', 'lib/dependency.dylib']
try:
    deployment_probe(images, platform='IOS')
except ValueError as error:
    assert 'Missing macOS build version' in str(error)
else:
    raise AssertionError('accepted a non-macOS image')

print('bundled_lldb_runtime_ok')
