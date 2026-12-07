"""House/Courtyard transient-action warnings stay bilingual and aligned."""

import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
LOCALIZATION = ROOT / "Modules/hades/frontend/Presentation/Localization"
ENGLISH = json.loads((LOCALIZATION / "hades.en.json").read_text(encoding="utf-8"))["entries"]
CHINESE = json.loads((LOCALIZATION / "hades.zh-CN.json").read_text(encoding="utf-8"))["entries"]

assert set(ENGLISH) == set(CHINESE), "Hades English and Simplified Chinese localization keys diverged"

WARNING_KEYS = (
    "hades.warning.runOwnedReset",
    "hades.warning.spawnedRewardReset",
)

for key in WARNING_KEYS:
    assert ENGLISH.get(key), f"Missing English warning: {key}"
    assert CHINESE.get(key), f"Missing Simplified Chinese warning: {key}"
    assert re.findall(r"\\{[^{}]+\\}", ENGLISH[key]) == re.findall(r"\\{[^{}]+\\}", CHINESE[key]), (
        f"Localization placeholders diverged: {key}"
    )

assert "next run" in ENGLISH["hades.warning.runOwnedReset"]
assert "下一局" in CHINESE["hades.warning.runOwnedReset"]
assert "House of Hades" in ENGLISH["hades.warning.spawnedRewardReset"]
assert "冥王圣殿" in CHINESE["hades.warning.spawnedRewardReset"]
print("hades_house_localization_ok")
