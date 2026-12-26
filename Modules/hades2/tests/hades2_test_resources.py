"""Resolve Hades II module fixtures using the same declared resources as the Worker."""
from pathlib import Path
import sys
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))
from manifest_contract import GameModuleManifest

MODULE = ROOT / "Modules/hades2"

def localization_file(language: str, module: Path = MODULE) -> Path:
    return GameModuleManifest.load(module / "module.json").module_resource_path(f"hades2.{language}.json")

def localization_files(module: Path = MODULE) -> tuple[Path, Path]:
    return tuple(localization_file(language, module) for language in ("en", "zh-CN"))
