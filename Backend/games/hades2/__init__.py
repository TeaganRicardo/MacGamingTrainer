"""Source-import bridge; Hades II implementation lives in Modules/hades2/backend."""

from pathlib import Path

__path__ = [str(Path(__file__).resolve().parents[3] / "Modules" / "hades2" / "backend")]
