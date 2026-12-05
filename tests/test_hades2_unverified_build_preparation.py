MGT_TEST_OWNER = "hades2"

import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Backend"))
from games.hades2 import preparation
from games.hades2.config import SUPPORTED_BUILD


with tempfile.TemporaryDirectory(prefix="mgt-verified-build-") as directory:
    root = Path(directory)
    game = root / "Hades II.app"
    executable = game / "Contents/MacOS/Hades II"
    executable.parent.mkdir(parents=True)
    executable.write_bytes(b"verified target fixture")
    (game / "Contents/Info.plist").write_bytes(
        b"<?xml version='1.0'?><plist version='1.0'><dict>"
        b"<key>CFBundleVersion</key><string>" + SUPPORTED_BUILD["bundleVersion"].encode() + b"</string>"
        b"</dict></plist>"
    )
    manifest = root / "appmanifest_1145350.acf"
    manifest.write_text(f'"buildid" "{SUPPORTED_BUILD["steamBuildID"]}"', encoding="utf-8")

    old_values = {
        "GAME": preparation.GAME,
        "GAME_EXECUTABLE": preparation.GAME_EXECUTABLE,
        "STEAM_MANIFEST": preparation.STEAM_MANIFEST,
        "_uuid": preparation._uuid,
    }
    preparation.GAME = game
    preparation.GAME_EXECUTABLE = executable
    preparation.STEAM_MANIFEST = manifest
    preparation._uuid = lambda _path: SUPPORTED_BUILD["uuid"]
    try:
        identity = preparation.compatibility()
        assert identity["version"] == SUPPORTED_BUILD["bundleVersion"]
        assert identity["steam_build"] == SUPPORTED_BUILD["steamBuildID"]
        assert identity["uuid"] == SUPPORTED_BUILD["uuid"]
        assert identity["compatible"] is True
        assert identity["warnings"] == []
    finally:
        for name, value in old_values.items():
            setattr(preparation, name, value)

symbols = __import__("json").loads(
    (Path(__file__).resolve().parents[1] / "Modules/hades2/backend/symbols.json").read_text()
)
assert "uuid" not in symbols, "symbols must not duplicate module supportedBuild identity"
assert symbols["symbols"]["_ZN3sgg5World6UpdateEf"]["rva"] == 2463044
assert symbols["symbols"]["_ZN3sgg5World6UpdateEf"]["prefix"] == "ff0307d1ef3b126ded33136deb2b146d"


with tempfile.TemporaryDirectory(prefix="mgt-unverified-build-") as directory:
    root = Path(directory)
    game = root / "Hades II.app"
    executable = game / "Contents/MacOS/Hades II"
    executable.parent.mkdir(parents=True)
    original_bytes = b"unverified but signed game executable"
    executable.write_bytes(original_bytes)
    (game / "Contents/Info.plist").write_bytes(
        b"<?xml version='1.0'?><plist version='1.0'><dict>"
        b"<key>CFBundleVersion</key><string>999999</string>"
        b"</dict></plist>"
    )
    manifest = root / "appmanifest_1145350.acf"
    manifest.write_text('"buildid" "99999999"', encoding="utf-8")

    old_values = {
        "GAME": preparation.GAME,
        "GAME_EXECUTABLE": preparation.GAME_EXECUTABLE,
        "STEAM_MANIFEST": preparation.STEAM_MANIFEST,
        "_require_stopped": preparation._require_stopped,
        "_uuid": preparation._uuid,
        "_entitlements": preparation._entitlements,
        "_command": preparation._command,
    }
    unknown_uuid = "AAAAAAAA-BBBB-3CCC-8DDD-EEEEEEEEEEEE"
    prepared_entitlements = {
        "com.apple.security.get-task-allow": True,
        "com.apple.security.cs.disable-library-validation": True,
    }
    preparation.GAME = game
    data_dir = root / "trainer-data"
    preparation.GAME_EXECUTABLE = executable
    preparation.STEAM_MANIFEST = manifest
    preparation._require_stopped = lambda: None
    preparation._uuid = lambda _path: unknown_uuid

    def entitlements(path):
        prepared = str(path).endswith(".debug") or (
            Path(path) == executable and executable.read_bytes() != original_bytes
        )
        return prepared_entitlements if prepared else {}

    preparation._entitlements = entitlements
    commands = []

    def command(*args, allowed=(0,)):
        commands.append(args)
        if args[1] == "--force":
            staged = Path(args[-1])
            staged.write_bytes(staged.read_bytes() + b"\nadhoc debug signature")
        if args[1] == "--verify" and args[-1] == str(game):
            result = SimpleNamespace(
                returncode=1,
                stdout=b"",
                stderr=b"invalid Info.plist (plist or signature have been modified)",
            )
        else:
            result = SimpleNamespace(returncode=0, stdout=b"", stderr=b"")
        if result.returncode not in allowed:
            raise RuntimeError(result.stderr.decode())
        return result

    preparation._command = command
    try:
        identity = preparation.compatibility()
        assert identity["compatible"] is False
        assert identity["warnings"]

        alternate_game = root / "Other Library/Hades II.app"
        alternate_executable = alternate_game / "Contents/MacOS/Hades II"
        alternate_executable.parent.mkdir(parents=True)
        alternate_executable.write_bytes(b"another installed executable")
        (alternate_game / "Contents/Info.plist").write_bytes((game / "Contents/Info.plist").read_bytes())
        alternate_manifest = root / "Other Library/appmanifest_1145350.acf"
        alternate_manifest.write_text('"buildid" "88888888"', encoding="utf-8")
        selected_paths = (game, executable, manifest)
        alternate_paths = (alternate_game, alternate_executable, alternate_manifest)
        with patch.object(preparation, "resolve_paths", side_effect=[selected_paths, alternate_paths]) as resolve:
            result = preparation.prepare(data_dir)
        assert resolve.call_count == 1, "prepare reselected the installation while validating identity"
        assert result["prepared"] is True
        assert result["manifest"]["compatible"] is False
        assert result["manifest"]["game"] == str(game)
        assert result["manifest"]["steam_build"] == "99999999"
        assert result["manifest"]["uuid"] == unknown_uuid
        assert result["manifest"]["original_signature_baseline"]["bundle_returncode"] == 1
        prepared_bytes = executable.read_bytes()
        assert prepared_bytes != original_bytes

        with patch.object(preparation, "resolve_paths", side_effect=[selected_paths, alternate_paths]) as resolve:
            restored = preparation.restore(data_dir)
        assert resolve.call_count == 1, "restore reselected the installation while validating identity"
        assert restored["restored"] is True
        assert executable.read_bytes() == original_bytes
        assert alternate_executable.read_bytes() == b"another installed executable"
        assert ("/usr/bin/codesign", "--verify", "--strict", str(game)) in commands
    finally:
        for name, value in old_values.items():
            setattr(preparation, name, value)

print("hades2_unverified_build_preparation_ok")
