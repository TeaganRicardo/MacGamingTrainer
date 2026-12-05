"""Source-import bridge; the Hades implementation lives in Modules/hades/backend."""

from pathlib import Path

__path__ = [str(Path(__file__).resolve().parents[3] / "Modules" / "hades" / "backend")]
