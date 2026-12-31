# mgt-test: both
"""Stand-in C runtime tests for Vampire Survivors speed composition and effect state."""

import os
from pathlib import Path
import subprocess
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]


def main() -> None:
    compiler = os.environ.get("CC", "cc")
    with tempfile.TemporaryDirectory(prefix="mgt-vs-native-") as temp:
        binary = Path(temp) / "vs_native_runtime"
        subprocess.run(
            [
                compiler,
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-I",
                str(MODULE / "native"),
                "-I",
                str(ROOT / "Native/CommandMailbox"),
                str(MODULE / "tests/fixtures/vs_native_runtime.c"),
                "-lm",
                "-o",
                str(binary),
            ],
            check=True,
        )
        result = subprocess.run([str(binary)], check=True, capture_output=True, text=True, timeout=15)
        assert "vampire_survivors_native_runtime_ok" in result.stdout, result.stdout
        print(result.stdout, end="")


if __name__ == "__main__":
    main()
