"""Hades I Save Editor errors use typed presentation keys."""
import json
from pathlib import Path

MODULE = Path(__file__).resolve().parents[1]

# Hades I Save Editor no longer wraps raw English prose in "hades.saveEditor.error".
hades1_en = json.loads((MODULE / "frontend/Presentation/Localization/hades.en.json").read_text(encoding="utf-8"))["entries"]
assert "hades.saveEditor.error" not in hades1_en
for path in [
    *sorted((MODULE / "backend").glob("*.py")),
    *sorted((MODULE / "frontend").rglob("*.swift")),
]:
    text = path.read_text(encoding="utf-8")
    assert '"hades.saveEditor.error"' not in text and "'hades.saveEditor.error'" not in text, path

print("hades_save_error_presentation_ok")
