"""Resource staging for offline fixtures using the product's native tool."""

from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def package_app_resources(manifest_path: Path, root: Path, resources_dir: Path) -> None:
    subprocess.run(["bash", ROOT / "Tools/BuildSupport/run.sh", "package-app-resources",
                    Path(manifest_path).resolve(), Path(root).resolve(), Path(resources_dir).resolve()],
                   cwd=ROOT, check=True)
