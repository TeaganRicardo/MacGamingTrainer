
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import catalog, localization, preparation


def localized(payload, zh, en):
    def fake_text(identifiers, description_ids, language="zh-CN", game_path=None):
        source = zh if language == "zh-CN" else en if language == "en" else {}
        return {key: source[key] for key in identifiers if key in source}, {}

    with patch.object(localization, "official_text", fake_text):
        return catalog.localize_catalog(payload)


# The resident/runtime side owns stable resource identity and live values only.
# Presentation resolves after the transport boundary from the current installed
# game's localization identity, never from a resident-authored historical name.
official = localized(
    {
        "resources": [{
            "id": "MetaCurrency",
            "displayId": "MetaCurrency",
            "name": "过期骨头",
            "englishName": "stale bones",
            "sectionId": "InventoryScreen_GardenTab",
            "sectionKind": "plants",
        }]
    },
    {
        "MetaCurrency": "骨骸",
        "InventoryScreen_GardenTab": "花园",
    },
    {
        "MetaCurrency": "Bones",
        "InventoryScreen_GardenTab": "Garden",
    },
)
row = official["resources"][0]
assert row["name"] == "骨骸"
assert row["englishName"] == "Bones"
assert row["nameSource"] == "official_zh"
assert row["englishNameSource"] == "official_en"
assert row["sectionTitle"] == "花园"
assert row["englishSectionTitle"] == "Garden"
assert row["sectionTitleSource"] == "official_zh"
assert row["englishSectionTitleSource"] == "official_en"

# One missing language falls back to the other language resolved from the same
# current-build localization identity instead of reviving a stale historical
# resident table.
english_only = localized(
    {
        "resources": [{
            "id": "MetaCurrency",
            "displayId": "MetaCurrency",
            "name": "过期骨头",
            "sectionKind": "resources",
        }]
    },
    {},
    {"MetaCurrency": "Bones"},
)
row = english_only["resources"][0]
assert row["name"] == "Bones"
assert row["englishName"] == "Bones"
assert row["nameSource"] == "official_en_fallback"
assert row["englishNameSource"] == "official_en"

chinese_only = localized(
    {
        "resources": [{
            "id": "MetaCurrency",
            "displayId": "MetaCurrency",
            "englishName": "stale bones",
            "sectionKind": "resources",
        }]
    },
    {"MetaCurrency": "骨骸"},
    {},
)
row = chinese_only["resources"][0]
assert row["name"] == "骨骸"
assert row["englishName"] == "骨骸"
assert row["nameSource"] == "official_zh"
assert row["englishNameSource"] == "official_zh_fallback"

# If neither installed language can name a future resource, the product fallback
# is explicit, bilingual and keeps the stable id visible for diagnosis.
unknown = localized(
    {
        "resources": [{
            "id": "FutureResource",
            "displayId": "FutureResourceTitle",
            "sectionKind": "fish",
        }]
    },
    {},
    {},
)
row = unknown["resources"][0]
assert row["name"] == "未知资源 · FutureResource"
assert row["englishName"] == "Unknown Resource · FutureResource"
assert row["nameSource"] == "trainer_generic_zh"
assert row["englishNameSource"] == "trainer_generic_en"
assert row["sectionTitle"] == "鱼类"
assert row["englishSectionTitle"] == "Fish"
assert row["sectionTitleSource"] == "trainer_product_zh"
assert row["englishSectionTitleSource"] == "trainer_product_en"

# Exercise the real installed-text parser with an isolated supported-build
# fixture. Only English is installed here: Chinese must deliberately fall back
# to the same current-build localization identity, while an unknown future id
# remains a Trainer-owned bilingual diagnostic fallback.
assert preparation.VERSION == "143476"
assert preparation.STEAM_BUILD == "25481925"
localization._OFFICIAL_TEXT_CACHE.clear()
with tempfile.TemporaryDirectory(
    prefix=f"mgt-hades2-{preparation.VERSION}-{preparation.STEAM_BUILD}-"
) as temporary:
    game = Path(temporary) / "Hades II.app"
    text = game / "Contents/Resources/Content/Game/Text/en/HelpText.en.sjson"
    text.parent.mkdir(parents=True)
    text.write_text(
        """
Resource = { Id = "MetaCurrency" DisplayName = "Bones (fixture)" }
Section = { Id = "InventoryScreen_ResourcesTab" DisplayName = "Resources (fixture)" }
""",
        encoding="utf-8",
    )
    with patch.object(localization, "GAME_APP", game):
        parsed = catalog.localize_catalog({
            "resources": [
                {
                    "id": "MetaCurrency",
                    "displayId": "MetaCurrency",
                    "sectionId": "InventoryScreen_ResourcesTab",
                    "sectionKind": "resources",
                },
                {
                    "id": "FutureResource",
                    "displayId": "FutureResource",
                    "sectionKind": "resources",
                },
            ]
        })

known, future = parsed["resources"]
assert known["name"] == "Bones (fixture)"
assert known["englishName"] == "Bones (fixture)"
assert known["nameSource"] == "official_en_fallback"
assert known["englishNameSource"] == "official_en"
assert known["sectionTitle"] == "资源"
assert known["englishSectionTitle"] == "Resources (fixture)"
assert known["sectionTitleSource"] == "trainer_product_zh"
assert known["englishSectionTitleSource"] == "official_en"
assert future["name"] == "未知资源 · FutureResource"
assert future["englishName"] == "Unknown Resource · FutureResource"
assert future["nameSource"] == "trainer_generic_zh"
assert future["englishNameSource"] == "trainer_generic_en"
localization._OFFICIAL_TEXT_CACHE.clear()

# The resident source must not remain a second resource-name catalog. It emits
# stable presentation identities, while the Swift view selects the localized
# section supplied by the Hades presentation boundary.
lua = (ROOT / "Modules/hades2/backend/runtime/hades.lua").read_text(encoding="utf-8")
assert "Resource DisplayName values from build 1.139672" not in lua
assert "name = names[id] or id" not in lua
assert "displayId =" in lua
assert "sectionId =" in lua
assert "sectionKind =" in lua

view = (ROOT / "Modules/hades2/frontend/Views/Hades2ResourcesSection.swift").read_text(encoding="utf-8")
picker_groups = view[view.index("private func resourceGroups(") : view.index("private var gainMultipliers")]
assert "model.materialDisplay.groups(options, language: localization.language," in picker_groups
display = (ROOT / "Modules/hades2/frontend/Hades2MaterialDisplayCatalog.swift").read_text(encoding="utf-8")
group_projection = display[display.index("func groups(") :]
assert "options.sorted(by: { $0.sortOrder < $1.sortOrder })" in group_projection
assert "language == .en ? item.englishSectionTitle : item.sectionTitle" in group_projection
assert "popupItemLabel: label" in view
assert "itemDescription: { Hades2Presentation.description($0.officialDescription, using: localization) }" in view
assert 'TrainerPopupLabel(primary: primary, mutedSuffixes: suffixes)' in view

print("hades2_resource_presentation_authority_ok")
