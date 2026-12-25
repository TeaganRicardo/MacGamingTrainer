# mgt-test: macos
"""Compile and test the MGT_DEVELOPMENT_WORKER Host and disposable Worker restart path."""

from pathlib import Path
import subprocess
import sys
import tempfile

if sys.platform != "darwin":
    print("development_worker_macos_only")
    raise SystemExit(0)

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests/dev"))

from check_development_worker_restart import run  # noqa: E402


def main() -> None:
    subprocess.run(
        ["bash", str(ROOT / "build.sh"), "--typecheck", "--development-worker", "--core-only"],
        cwd=ROOT,
        check=True,
    )
    with tempfile.TemporaryDirectory(prefix="mgt-development-worker-") as directory:
        run(Path(directory).resolve())
    print("development_worker_macos_ok")


if __name__ == "__main__":
    main()
