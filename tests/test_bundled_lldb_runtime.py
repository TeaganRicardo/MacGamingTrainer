"""Stage the optional runtime and check the native pilot without a toolchain or debugger."""

from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / 'Tools'), str(ROOT / 'tests/fixtures/lldb_worker')]

import measure  # noqa: E402
import native_lldb_candidate as candidate  # noqa: E402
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
    def prepare(root, build, python, native_build, *, extra_flags, include_clang_notice):
        assert not include_clang_notice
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


def check_candidate(root):
    # Replace only the large upstream archive inputs and the original license texts.
    lock = json.loads(candidate.LOCK.read_text())
    source = root / 'source'
    source.write_bytes(b'Source')
    for entry in lock['archives'].values():
        entry.update(url='https://example.invalid/source', sha256=candidate.digest(source))
    notices = root / 'licenses'
    for name in lock['licenses']:
        notice = notices / name
        notice.parent.mkdir(parents=True, exist_ok=True)
        notice.write_text(name)
        lock['licenses'][name] = candidate.digest(notice)
    inputs = root / 'inputs.json'
    inputs.write_text(json.dumps(lock))
    destination = root / 'retained'
    archive = root / 'worker.zip'
    compiler = root / 'clang++'
    compiler.write_bytes(b'fixture')
    cache = root / 'CMakeCache.txt'
    cache.write_text(f'CMAKE_CXX_COMPILER:FILEPATH={compiler}\n')
    with patch.object(measure, 'output', side_effect=[str(compiler), 'test clang', 'Xcode', 'SDK']):
        toolchain = measure.compiler_record(root)
    assert toolchain['clangSHA256'] == candidate.digest(compiler)
    reject = TestCase().assertRaises
    with patch.object(measure, 'output', return_value=str(source)), reject(ValueError):
        measure.compiler_record(root)
    with patch.object(candidate, 'LOCK', inputs):
        verified = candidate.inputs(root)
        source.write_bytes(b'mismatched')
        with reject(ValueError):
            candidate.inputs(root)
        source.write_bytes(b'Source')
        images = ['bin/worker', *(f'lib/{name}' for name in LIBRARIES if 'Python' not in name)]
        versions = {name: (verified['minimumMacOS'], '27.2') for name in images}
        for name in images:
            path = root / name
            path.parent.mkdir(exist_ok=True)
            path.write_text(name)
        with ZipFile(archive, 'w') as output:
            for name in images:
                output.write(root / name, name)
            for name in lock['licenses']:
                output.write(notices / name, 'licenses/' + name)
        with reject(ValueError):
            candidate.export_candidate(destination, archive, root, verified, {}, toolchain)
        notice = notices / 'clang/LICENSE.TXT'
        notice.write_text('wrong')
        with reject(ValueError):
            candidate.export_candidate(destination, archive, root, verified, versions, toolchain)
        assert not destination.exists()
        notice.write_text('clang/LICENSE.TXT')
        (root / 'bin/worker').write_text('not the archived worker')
        with reject(ValueError):
            candidate.export_candidate(destination, archive, root, verified, versions, toolchain)
        (root / 'bin/worker').write_text('bin/worker')
        selector = candidate.export_candidate(destination, archive, root, verified, versions, toolchain)
        with reject(ValueError):
            candidate.export_candidate(destination, archive, root, verified, versions, toolchain)
        moved = destination.rename(root / 'moved candidate')
        selected = candidate.select(moved, selector)
        assert selected.read_bytes() == archive.read_bytes()
        receipt = moved / 'candidate.json'
        record = json.loads(receipt.read_text())
        assert set(record['images']) == set(images) and record['compiler'] == toolchain
        assert record['images']['bin/worker']['sha256'] == candidate.digest(root / 'bin/worker')
        with patch.object(candidate, 'load_product_declaration', return_value={'minimumMacOS': '13.2'}), reject(ValueError):
            candidate.select(moved, selector)
        with reject(ValueError):
            candidate.select(moved, 'untrusted')
        selected.write_bytes(b'swapped')
        with reject(ValueError):
            candidate.select(moved, selector)
        selected.unlink()
        with reject(ValueError):
            candidate.select(moved, selector)
        receipt.write_text('not json')
        with TestCase().assertRaisesRegex(ValueError, 'digest mismatch'):
            candidate.select(moved, selector)


with TemporaryDirectory() as directory:
    check_candidate(Path(directory))

print('bundled_lldb_runtime_ok')
