"""Synthetic real-format SaveData witnesses for the mounted signed pack parity journey."""

import hashlib
import json
from pathlib import Path
import re

ROOT = "Library/Application Support/Steam/userdata/10001/1794680/remote"


def _signed(template: str) -> bytes:
    assert '"checksum":""' in template
    digest = hashlib.sha256(template.encode("utf-8")).hexdigest()
    return template.replace('"checksum":""', f'"checksum":"{digest}"', 1).encode("utf-8")


SOURCE_TEMPLATE = (
    '{"Coins":1234.0,"LifetimeCoins":5000.0,"TotalCoins":5000.0,"AdventureStars":7.0,'
    '"SelectedMaxWeapons":6,"AlwaysQuickTreasureAnim":false,"CheatCodeUsed":false,'
    '"BoughtPowerups":["POWER","POWER","ARMOR"],'
    '"EggData":{"PEPPINO":{"maxHp":10.0,"total":42.0}},'
    '"UnlockedCharacters":["ANTONIO","PEPPINO"],"BoughtCharacters":["ANTONIO"],'
    '"UnlockedStages":["FOREST"],"UnlockedHypers":[],"UnlockedArcanas":["4"],'
    '"UnlockedWeapons":["WHIP"],"CollectedWeapons":["WHIP"],"CollectedItems":[],'
    '"Secrets":["SECRET_TEST"],"Achievements":["DO_NOT_TOUCH"],'
    '"Opaque":"do not rewrite sibling","checksum":""}'
)

SIBLING_TEMPLATE = (
    '{"Coins":0.0,"LifetimeCoins":0.0,"TotalCoins":0.0,"AdventureStars":0.0,'
    '"SelectedMaxWeapons":6,"AlwaysQuickTreasureAnim":false,"CheatCodeUsed":false,'
    '"BoughtPowerups":[],"EggData":{"total":0.0},'
    '"UnlockedCharacters":["ANTONIO"],"BoughtCharacters":["ANTONIO"],'
    '"UnlockedStages":["FOREST"],"UnlockedHypers":[],"UnlockedArcanas":[],'
    '"UnlockedWeapons":[],"CollectedWeapons":[],"CollectedItems":[],"Secrets":[],'
    '"checksum":""}'
)

SOURCE = _signed(SOURCE_TEMPLATE)
SIBLING = _signed(SIBLING_TEMPLATE)


def prepare(*, home: Path, module: Path, pack: Path) -> None:
    root = home / ROOT
    root.mkdir(parents=True)
    (root / "SaveData").write_bytes(SOURCE)
    (root / "SaveData2").write_bytes(SIBLING)


def verify(*, home: Path, module: Path, pack: Path) -> None:
    root = home / ROOT
    assert {path.name for path in root.iterdir()} == {"SaveData", "SaveData2"}
    updated = (root / "SaveData").read_bytes()
    assert updated != SOURCE
    text = updated.decode("utf-8")
    match = re.search(r'"checksum":"([0-9a-f]{64})"', text)
    assert match, "Missing recomputed SHA-256 checksum"
    stripped = text[:match.start(1)] + text[match.end(1):]
    assert match.group(1) == hashlib.sha256(stripped.encode("utf-8")).hexdigest()
    parsed = json.loads(text)
    assert int(parsed["Coins"]) == 98765
    assert int(parsed["AdventureStars"]) == 7
    assert parsed["Achievements"] == ["DO_NOT_TOUCH"]
    assert parsed["Opaque"] == "do not rewrite sibling"
    assert (root / "SaveData2").read_bytes() == SIBLING
