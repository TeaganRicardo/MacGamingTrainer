"""Run the production C collector/registration against temporary Lua fixtures."""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from lua_native_prerequisites import require_lua52_native

_, compiler, lua_flags = require_lua52_native("Native effect-block query", language="c")
with tempfile.TemporaryDirectory(prefix='mgt-native-effect-query-') as temporary:
    executable = Path(temporary) / 'query_fixture'
    subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra',
        '-I', str(ROOT / 'Modules/hades2/native'),
        str(Path(__file__).resolve().parent / 'fixtures/native_effect_query.c'),
        *lua_flags, '-lm', *(['-ldl'] if sys.platform.startswith('linux') else []),
        '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=15)
