"""The native collector locates the supplied main image with a startup dylib."""

MGT_PLATFORM = "macos"

import os
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from lua_native_prerequisites import require_lua52_native
from macos_fixture_policy import launch_fixture
from hades2_native_effect_query_journey_budgets import JOURNEY_BUDGETS

if sys.platform != "darwin":
    raise SystemExit("macOS-only native effect-query image test")
assert platform.machine() == "arm64", "the supported native-query fixture requires arm64"
_, compiler, lua_flags = require_lua52_native("Native effect-block query", language="c")
with tempfile.TemporaryDirectory(prefix="mgt-native-effect-query-image-") as temporary:
    executable = Path(temporary) / "query_fixture"
    subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra",
        "-I", str(ROOT / "Modules/hades2/native"),
        str(Path(__file__).resolve().parent / "fixtures/native_effect_query.c"),
        *lua_flags, "-lm", "-o", str(executable)], check=True)
    source = Path(temporary) / "startup_insertion.c"
    source.write_text("int mgt_startup_insertion_fixture(void) { return 1; }\n")
    insertion = Path(temporary) / "libStartupInsertion.dylib"
    subprocess.run([compiler, "-dynamiclib", str(source), "-o", str(insertion)], check=True)
    environment = {**os.environ, "DYLD_INSERT_LIBRARIES": str(insertion), "MGT_EXPECT_STARTUP_IMAGE": "1"}
    launch_fixture([str(executable)], journey="native_effect_query.image_identity", budgets=JOURNEY_BUDGETS, check=True, env=environment)
