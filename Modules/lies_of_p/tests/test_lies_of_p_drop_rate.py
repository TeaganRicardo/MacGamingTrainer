# mgt-test: both
"""Test the native loot gates. Optionally verify the pinned code against a local game image."""

from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    source = Path(__file__).parent / "fixtures/drop_rate_hooks.c"
    with tempfile.TemporaryDirectory() as directory:
        binary = Path(directory) / source.stem
        subprocess.run([
            "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Os",
            source, "-o", binary,
        ], check=True, timeout=60)
        subprocess.run([binary, *sys.argv[1:]], check=True, timeout=10)


if __name__ == "__main__":
    main()
