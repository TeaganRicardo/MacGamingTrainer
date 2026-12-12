"""Hades II official localization resolution and cache invalidation without preparation state."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError  # noqa: E402
from games.hades2 import catalog, localization  # noqa: E402
from games.hades2.resident_session import Hades2ResidentSession  # noqa: E402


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
            assert localization._OFFICIAL_TEXT_CACHE[key].index.display_names["WeaponUpgrade"] == "月神之锤"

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


def test_catalog_validates_text_once_per_language() -> None:
    try:
        with tempfile.TemporaryDirectory(prefix="mgt-catalog-text-") as directory:
            game = Path(directory) / "Fixture.app"
            text_root = game / "Contents/Resources/Content/Game/Text"
            files = {language: text_root / language / "HelpText.sjson" for language in ("en", "zh-CN")}

            def write_text(language: str, name: str, description: str) -> None:
                path = files[language]
                path.parent.mkdir(parents=True, exist_ok=True)
                replacement = path.with_suffix(".next")
                replacement.write_text(
                    f'{{ Id = "Fixture" DisplayName = "{name}" Description = "{description}" }}',
                    encoding="utf-8",
                )
                replacement.replace(path)

            def classify() -> dict:
                return catalog.localize_catalog({"resources": [{"id": "Fixture"}]}, game)["resources"][0]

            write_text("en", "Root", "A resource.")
            write_text("zh-CN", "树根", "一种资源。")
            original = classify()
            actual_stat = Path.stat
            calls = {file: 0 for file in files.values()}

            def counted_stat(path, *args, **kwargs):
                if path in calls:
                    calls[path] += 1
                return actual_stat(path, *args, **kwargs)

            with patch.object(Path, "stat", counted_stat):
                assert classify() == original
            assert calls == dict.fromkeys(files.values(), 1), calls
            assert original["englishName"] == "Root"
            assert original["name"] == "树根"
            assert original["officialDescription"]["en"]["text"] == "A resource."
            assert original["officialDescription"]["zh-CN"]["text"] == "一种资源。"

            # Replacing one source between requests refreshes both projections
            # together, without disturbing the other language's cached text.
            write_text("en", "New root", "A newly localized resource.")
            changed = classify()
            assert changed["englishName"] == "New root"
            assert changed["officialDescription"]["en"]["text"] == "A newly localized resource."
            assert changed["name"] == original["name"]
            assert changed["officialDescription"]["zh-CN"] == original["officialDescription"]["zh-CN"]
    finally:
        localization.invalidate_display_names()


def test_sjson_field_boundaries_and_label_formatting() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-text-labels-") as directory:
        game = Path(directory)
        text = game / "Contents/Resources/Game/Text/en/HelpText.sjson"
        text.parent.mkdir(parents=True)
        text.write_text(
            r'''
            Id = "Plain" SourceId = "other" 显DisplayName = "wrong" DisplayName = "  Bones  "
            Id = "Parent" DisplayName = "{#Bold}Rock !·Salt" AltDescription = "wrong"
            Description = "First \"quoted\" line
            Second line with a literal \\n and a slash \\."
            Id = "Child" OtherInheritFrom = "Plain" InheritFrom = { "Parent" }
            Id = "Escapes" DisplayName = "Moon\t\tDust ！"
            '''
        )
        ids = ("Plain", "Child", "Escapes", "other")
        names, descriptions = localization.official_text(ids, ["Child"], "en", game)
        assert names == {"Plain": "Bones", "Child": "Rock! · Salt", "Escapes": "Moon Dust！"}
        assert descriptions["Child"]["text"] == 'First "quoted" line\nSecond line with a literal \\n and a slash \\.'
        localization.invalidate_display_names()


def test_installed_text_across_generations() -> None:
    with tempfile.TemporaryDirectory() as directory:
        game = Path(directory) / "Fixture.app"
        content = game / "Contents/Resources/Content"
        names = content / "Game/Text/en/Names.sjson"
        chinese = content / "Game/Text/zh-CN/Extra/Names.sjson"
        garden = content / "Scripts/GardenData.lua"
        for file in (names, chinese, garden):
            file.parent.mkdir(parents=True)
        names.write_text('Id = "Parent" DisplayName = "Root"')
        chinese.write_text('Id = "Fixture" DisplayName = "树根"')
        help_text = names.with_name("HelpText.sjson")
        help_text.write_text(
            'Id = "Fixture" InheritFrom = "Parent"\n'
            'Id = "Parent" Description = "{$ResourceData.Parent.Name}: {$GardenData.Seeds.X.GrowTimeMax}"'
        )
        garden.write_text("\tSeeds = {\n\t\tX = {\n\t\t\tGrowTimeMax = 8,\n\t\t},\n\t}\n")
        transport = Mock(last_duration=0.01, last_expression_duration=0, tainted=False)
        transport.attach.side_effect = lambda pid: setattr(transport, "pid", pid)
        transport.detach.side_effect = lambda: setattr(transport, "pid", None)
        session = Hades2ResidentSession(transport, bootstrap="fixture", game_path=game)

        def status(generation, count, revision=1):
            transport.execute.return_value = json.dumps({
                "__trainerObservation": {"generation": generation, "revision": revision, "retained": []},
                "resources": [{"id": "Fixture", "count": count}],
            })
            reply = session.status()
            row = reply.payload["resources"][0]
            assert row["count"] == count and session.catalog_generation == generation
            return row

        session.attach(101)
        first = status("A", 11)
        assert first["englishName"] == "Root" and first["name"] == "树根"
        assert first["officialDescription"]["en"]["text"] == "Root: 8"
        first["officialDescription"]["en"]["text"] = "caller edit"
        session.detach()
        assert session.catalog_generation is None
        assert session._observation_revision is None and not session._observation_collections
        session.attach(202)
        transport.execute.side_effect = AdapterError("waiting", "fixture loading")
        try:
            session.status()
        except AdapterError as error:
            assert error.code == "waiting"
        else:
            raise AssertionError("failed first status accepted")
        assert session.pid == 202 and session.catalog("A") is None
        session.detach()
        session.attach(202)
        transport.execute.side_effect = None
        with patch.object(localization, "_build_text_index", side_effect=AssertionError("reparsed unchanged text")):
            assert status("B", 12)["officialDescription"]["en"]["text"] == "Root: 8"
            with patch.object(Path, "rglob", side_effect=AssertionError("rescanned on a hot command")):
                status("B", 13, 2)
            session.invalidate_generation()
            status("B", 14)
            status("C", 15)

        # Name-only changes are invisible to the directory and description-file mtimes.
        stamp = names.stat()
        names.write_text('Id = "Parent" DisplayName = "Leaf"')
        os.utime(names, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        changed = status("D", 16)
        assert changed["englishName"] == "Leaf"
        assert changed["officialDescription"]["en"]["text"] == "Leaf: 8"
        garden.write_text(garden.read_text().replace("8", "42"))
        chinese.unlink()
        changed = status("E", 17)
        assert changed["nameSource"] == "official_en_fallback"
        assert changed["officialDescription"]["en"]["text"] == "Leaf: 42"
        chinese.write_text('Id = "Fixture" DisplayName = "叶子"')
        assert status("F", 18)["name"] == "叶子"

        read = Path.open

        def unreadable(path, *args, **kwargs):
            if path == names:
                raise PermissionError("fixture")
            return read(path, *args, **kwargs)

        with patch.object(Path, "open", unreadable):
            assert status("G", 19)["englishNameSource"] == "official_zh_fallback"
            with (
                patch.object(Path, "rglob", side_effect=AssertionError("rescanned while a source stayed unreadable")),
                patch.object(localization, "_build_text_index", side_effect=AssertionError("reparsed readable files")),
            ):
                assert status("G", 20, 2)["englishNameSource"] == "official_zh_fallback"
        # A transient read error can clear without a metadata or generation change.
        recovered = status("G", 21, 3)
        assert recovered["englishName"] == "Leaf"
        assert recovered["officialDescription"]["en"]["text"] == "Leaf: 42"

        other = Path(directory) / "Replacement.app"
        replacement = other / names.relative_to(game)
        replacement.parent.mkdir(parents=True)
        replacement.write_bytes(b'Id = "Fixture" DisplayName = "Replacement\r\nGame"')
        session.set_game_path(other)
        session.attach(303)
        assert status("H", 22)["englishName"] == "Replacement\nGame"
        assert localization.official_display_names(["Fixture"], "en", game_path=game) == {"Fixture": "Leaf"}
        localization.invalidate_display_names()


if __name__ == "__main__":
    test_sjson_field_boundaries_and_label_formatting()
    test_installed_text_across_generations()
    test_localization_cache_and_layouts()
    test_catalog_validates_text_once_per_language()
    print("hades2_localization_cache_ok")
