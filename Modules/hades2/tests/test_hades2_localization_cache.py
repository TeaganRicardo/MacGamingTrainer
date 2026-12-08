"""Hades II official localization resolution and cache invalidation without preparation state."""

from __future__ import annotations

from pathlib import Path
import shutil
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import localization  # noqa: E402


def test_localization_cache_and_layouts() -> None:
    try:
        with tempfile.TemporaryDirectory(prefix="mgt-localization-cache-") as directory:
            base = Path(directory)

            # Localization works directly from Content/Game/Text or Game/Text without preparation state.
            game_layout = base / "Game.app"
            text_en = game_layout / "Contents/Resources/Content/Game/Text/en/TraitText.sjson"
            text_en.parent.mkdir(parents=True)
            text_en.write_text('{ Id = "TraitX"\n DisplayName = "Trait X"\n }', encoding="utf-8")
            localization._OFFICIAL_TEXT_CACHE.clear()
            assert localization.official_display_names({"TraitX"}, "en", game_path=game_layout) == {"TraitX": "Trait X"}

            dir_game = base / "DirGame.app"
            dir_text = dir_game / "Contents/Resources/Game/Text/zh-CN/TraitText.sjson"
            dir_text.parent.mkdir(parents=True)
            dir_text.write_text('{ Id = "TraitY"\n DisplayName = "目录布局"\n }', encoding="utf-8")
            localization._OFFICIAL_TEXT_CACHE.clear()
            assert localization.official_display_names({"TraitY"}, "zh-CN", game_path=dir_game) == {"TraitY": "目录布局"}

            # Failed lookup is not cached negatively; once text appears and across root moves, cache recovers.
            game = base / "LateGame.app"
            key = (str(game), "zh-CN")
            localization._OFFICIAL_TEXT_CACHE.clear()
            assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN", game_path=game) == {}
            assert key not in localization._OFFICIAL_TEXT_CACHE

            text = game / "Contents/Resources/Content/Game/Text/zh-CN/RewardText.zh-CN.sjson"
            text.parent.mkdir(parents=True)
            text.write_text('{ Id = "WeaponUpgrade"\n DisplayName = "月神之锤"\n }', encoding="utf-8")

            assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN", game_path=game) == {
                "WeaponUpgrade": "月神之锤"
            }
            assert localization._OFFICIAL_TEXT_CACHE[key]["WeaponUpgrade"] == "月神之锤"

            replacement = base / "ReplacementGame.app"
            replacement_text = replacement / "Contents/Resources/Content/Game/Text/zh-CN/RewardText.zh-CN.sjson"
            replacement_text.parent.mkdir(parents=True)
            replacement_text.write_text('{ Id = "WeaponUpgrade"\n DisplayName = "替换目录名称"\n }', encoding="utf-8")
            localization.invalidate_display_names()
            with patch(
                "games.hades2.preparation.resolve_paths", side_effect=[(game, None, None), (replacement, None, None)]
            ) as resolve:
                assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN") == {"WeaponUpgrade": "月神之锤"}
                shutil.rmtree(game)
                assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN") == {
                    "WeaponUpgrade": "替换目录名称"
                }
                assert resolve.call_count == 2
                assert key not in localization._OFFICIAL_TEXT_CACHE
            with patch(
                "games.hades2.preparation.resolve_paths",
                side_effect=AssertionError("explicit path must not resolve"),
            ):
                assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN", game_path=replacement) == {
                    "WeaponUpgrade": "替换目录名称"
                }
    finally:
        localization._OFFICIAL_TEXT_CACHE.clear()


if __name__ == "__main__":
    test_localization_cache_and_layouts()
    print("hades2_localization_cache_ok")
