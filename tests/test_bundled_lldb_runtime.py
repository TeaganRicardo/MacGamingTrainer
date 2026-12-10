"""Build staging of the optional bundled LLDB runtime; no toolchain or debugger is started."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Tools'))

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

print('bundled_lldb_runtime_ok')
