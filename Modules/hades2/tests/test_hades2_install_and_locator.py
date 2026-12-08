"""Hades II Steam library discovery, compatibility caching, preparation guards, and not-installed errors."""

import os
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapterContext  # noqa: E402
from core.errors import PresentableError  # noqa: E402
from core.module_manifest import GameModuleManifest  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.target_probe import AmbiguousTargetError, BoundedCommandTimeoutError, LocatedTarget  # noqa: E402
from games.hades2 import diagnostics, localization, preparation, save_investigation  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from games.hades2.config import SUPPORTED_BUILD, resolve_game_install  # noqa: E402

HADES2_MANIFEST = GameModuleManifest.load(ROOT / "Modules/hades2/module.json")


def _write_hades2_install(
    steamapps: Path,
    *,
    install_dir: str = "Hades II",
    bundle_version: str = SUPPORTED_BUILD["bundleVersion"],
    steam_build: str = SUPPORTED_BUILD["steamBuildID"],
    locale_name: str = "WeaponUpgrade",
    locale_zh: str = "外置赐福",
) -> tuple[Path, Path, Path]:
    app = steamapps / "common" / install_dir / "Hades II.app"
    exe = app / "Contents/MacOS/Hades II"
    exe.parent.mkdir(parents=True)
    exe.write_bytes(b"hades2-binary")
    (app / "Contents/Info.plist").write_text(
        "<plist version='1.0'><dict>"
        "<key>CFBundleIdentifier</key><string>com.supergiantgames.macos.hades2</string>"
        f"<key>CFBundleVersion</key><string>{bundle_version}</string>"
        "<key>CFBundleExecutable</key><string>Hades II</string>"
        "</dict></plist>",
        encoding="utf-8",
    )
    text_dir = app / "Contents/Resources/Content/Game/Text/zh-CN"
    text_dir.mkdir(parents=True)
    (text_dir / "TestText.zh-CN.sjson").write_text(
        f'{{ Id = "{locale_name}" DisplayName = "{locale_zh}" }}\n',
        encoding="utf-8",
    )
    scripts_dir = app / "Contents/Resources/Content/Scripts"
    scripts_dir.mkdir(parents=True)
    (scripts_dir / "StoryResetData.lua").write_text("-- external library script\n", encoding="utf-8")

    manifest = steamapps / "appmanifest_1145350.acf"
    manifest.write_text(
        f'"AppState"\n{{\n\t"appid"\t\t"1145350"\n\t"installdir"\t\t"{install_dir}"\n\t"buildid"\t\t"{steam_build}"\n}}\n',
        encoding="utf-8",
    )
    return app, exe, manifest


# 1. Incomplete higher-priority Steam install does not hide complete external install.
with tempfile.TemporaryDirectory(prefix="mgt-wp33-steam-incomplete-") as tmp:
    base = Path(tmp)
    home = base / "home"
    default_root = home / "Library/Application Support/Steam"
    default_steamapps = default_root / "steamapps"
    default_steamapps.mkdir(parents=True)
    partial = default_steamapps / "common/Hades II/Hades II.app"
    (partial / "Contents/MacOS").mkdir(parents=True)
    (partial / "Contents/Info.plist").write_text("<plist><dict></dict></plist>", encoding="utf-8")
    (default_steamapps / "appmanifest_1145350.acf").write_text(
        '"AppState" { "installdir" "Hades II" }\n', encoding="utf-8"
    )
    external_root = base / "External/SteamLibrary"
    valid_app, _, _ = _write_hades2_install(external_root / "steamapps")
    (default_steamapps / "libraryfolders.vdf").write_text(
        '"libraryfolders" {\n'
        f'  "0" {{ "path" "{default_root}" "apps" {{ "1145350" "1" }} }}\n'
        f'  "1" {{ "path" "{external_root}" "apps" {{ "1145350" "1" }} }}\n'
        "}\n",
        encoding="utf-8",
    )
    resolved, executable, _ = resolve_game_install(home=home)
    assert resolved.resolve() == valid_app.resolve(), (resolved, valid_app)
    assert executable.is_file()

    (partial / "Contents/MacOS/Hades II").write_bytes(b"partial-binary")
    (partial / "Contents/Info.plist").write_text(
        '<?xml version="1.0"?><plist><dict><key>broken</dict></plist>', encoding="utf-8"
    )
    resolved, executable, _ = resolve_game_install(home=home)
    assert resolved.resolve() == valid_app.resolve(), (resolved, valid_app)
    assert executable.is_file()

# 2. Non-default Steam libraries resolve, cache per (path, mtime), and running process overrides.
with tempfile.TemporaryDirectory(prefix="mgt-wp33-steam-") as tmp:
    base = Path(tmp)
    home = base / "home"
    default_steamapps = home / "Library/Application Support/Steam/steamapps"
    default_steamapps.mkdir(parents=True)
    external_root = base / "Volumes/ExternalSSD/SteamLibrary"
    ext_app, ext_exe, ext_manifest = _write_hades2_install(
        external_root / "steamapps",
        install_dir="Hades II Custom",
    )
    (default_steamapps / "libraryfolders.vdf").write_text(
        '"libraryfolders"\n'
        "{\n"
        f'\t"0"\t{{ "path" "{default_steamapps.parent}" "apps" {{ "228980" "1" }} }}\n'
        f'\t"1"\t{{ "path" "{external_root}" "apps" {{ "1145350" "1" }} }}\n'
        "}\n",
        encoding="utf-8",
    )
    run_app, _run_exe, _run_manifest = _write_hades2_install(
        base / "RunningLib/steamapps",
        install_dir="Hades II Running",
        bundle_version="999999",
        steam_build="88888888",
        locale_zh="运行中目录赐福",
    )

    uuid_calls = []

    def fake_uuid(exe):
        uuid_calls.append(Path(exe))
        return SUPPORTED_BUILD["uuid"]

    localization.invalidate_display_names()
    preparation.invalidate_compatibility_cache()
    with patch.dict(os.environ, {"HOME": str(home)}), patch.object(preparation, "_uuid", side_effect=fake_uuid), patch(
        "games.hades2.preparation.locate_target", return_value=None
    ), patch("games.hades2.adapter.locate_target", return_value=None):
        assert not (default_steamapps / "common/Hades II/Hades II.app").exists()
        compat_first = preparation.compatibility()
        assert compat_first["compatible"] is True
        assert Path(compat_first["game"]).resolve() == ext_app.resolve()
        assert len(uuid_calls) == 1

        compat_first["warnings"].append("mutated-by-caller")
        compat_second = preparation.compatibility()
        assert compat_second["warnings"] == []
        assert len(uuid_calls) == 1

        stat = ext_exe.stat()
        os.utime(ext_exe, ns=(stat.st_atime_ns, stat.st_mtime_ns + 10_000_000))
        preparation.compatibility()
        assert len(uuid_calls) == 2

        ext_manifest.write_text('"AppState" { "installdir" "Hades II Custom" "buildid" "111" }\n', encoding="utf-8")
        stat_acf = ext_manifest.stat()
        os.utime(ext_manifest, ns=(stat_acf.st_atime_ns, stat_acf.st_mtime_ns + 10_000_000))
        bad_compat = preparation.compatibility(strict=False)
        assert bad_compat["compatible"] is False and len(uuid_calls) == 3
        try:
            preparation.compatibility(strict=True)
        except RuntimeError:
            assert len(uuid_calls) == 3
        else:
            raise AssertionError("cached incompatible result did not raise under strict=True")

        names = localization.official_display_names({"WeaponUpgrade"}, "zh-CN")
        assert names == {"WeaponUpgrade": "外置赐福"}, names
        inv_scripts, _inv_text = save_investigation._original_roots(None)
        assert inv_scripts is not None and ext_app.resolve() in inv_scripts.resolve().parents

        class _Controller:
            pass

        class _Session:
            pid = None

            def alive(self):
                return False

            def invalidate_generation(self):
                pass

        context = GameAdapterContext.from_manifest(HADES2_MANIFEST, home=home)
        adapter = Hades2Adapter(context=context, resident_session=_Session(), time_warp_controller=_Controller())
        scan_state = adapter.scan()
        assert scan_state["status"] == "not_running"
        assert adapter.save_provider_context().game_path.resolve() == ext_app.resolve()
        diag = diagnostics.build_diagnostics(adapter)
        install_check = next(row for row in diag["checks"] if row["id"] == "install")
        assert install_check["ok"] is True and Path(install_check["detail"]).resolve() == ext_app.resolve()

    meta_home = base / "meta_home"
    (meta_home / "Library/Application Support/Steam/steamapps").mkdir(parents=True)
    (meta_home / "Library/Application Support/Steam/config").mkdir(parents=True)
    meta_ext_lib = base / "ConfigLibrary"
    meta_ext_app, _, _ = _write_hades2_install(meta_ext_lib / "steamapps")
    (meta_home / "Library/Application Support/Steam/steamapps/libraryfolders.vdf").write_text(
        '"libraryfolders"\n{\n\t"TimeNextStatsReport"\t\t"1700000000"\n\t"ContentStatsID"\t\t"-1"\n}\n',
        encoding="utf-8",
    )
    (meta_home / "Library/Application Support/Steam/config/libraryfolders.vdf").write_text(
        f'"libraryfolders"\n{{\n\t"1"\n\t{{\n\t\t"path"\t\t"{meta_ext_lib}"\n\t\t"apps"\n\t\t{{\n\t\t\t"1145350"\t\t"1"\n\t\t}}\n\t}}\n}}\n',
        encoding="utf-8",
    )
    resolved_meta_app, _, _ = resolve_game_install(home=meta_home)
    assert resolved_meta_app.resolve() == meta_ext_app.resolve(), resolved_meta_app

    localization.invalidate_display_names()
    preparation.invalidate_compatibility_cache()
    live_located = LocatedTarget(7777, run_app / "Contents/MacOS/Hades II", run_app)
    with patch.dict(os.environ, {"HOME": str(home)}), patch.object(preparation, "_uuid", side_effect=fake_uuid), patch(
        "games.hades2.preparation.locate_target", return_value=live_located
    ), patch("games.hades2.adapter.locate_target", return_value=live_located):

        class _LiveSession:
            pid = None
            pending_resume_pid = None
            cleanup_pending = False

            def alive(self):
                return False

            def invalidate_generation(self):
                pass

        context = GameAdapterContext.from_manifest(HADES2_MANIFEST, home=home)
        adapter = Hades2Adapter(context=context, resident_session=_LiveSession(), time_warp_controller=_Controller())
        with patch(
            "games.hades2.preparation.locate_target",
            side_effect=AssertionError("compatibility must reuse adapter running_bundle"),
        ):
            state = adapter.scan()
        assert state["pid"] == 7777 and state["version"] == "1.999999" and state["steamBuild"] == "88888888"
        assert adapter.install_path().resolve() == run_app.resolve()
        assert adapter.save_provider_context().game_path.resolve() == run_app.resolve()
        assert localization.official_display_names({"WeaponUpgrade"}, "zh-CN") == {"WeaponUpgrade": "运行中目录赐福"}
        assert preparation.official_display_names({"WeaponUpgrade"}, "zh-CN", ext_app) == {
            "WeaponUpgrade": "外置赐福"
        }

        localization.invalidate_display_names()
        resolve_calls = []
        original_resolve = preparation.resolve_paths

        def counting_resolve(*args, **kwargs):
            resolve_calls.append((args, kwargs))
            return original_resolve(*args, **kwargs)

        with patch("games.hades2.preparation.resolve_paths", side_effect=counting_resolve):
            from games.hades2 import catalog
            from games.hades2.resident_session import Hades2ResidentSession

            first_cat = catalog.localize_catalog({"rewards": [{"id": "WeaponUpgrade"}]})
            second_cat = catalog.localize_catalog({"rewards": [{"id": "WeaponUpgrade"}]})
            assert first_cat["rewards"][0]["name"] == "运行中目录赐福"
            assert second_cat["rewards"][0]["name"] == "运行中目录赐福"
            assert len(resolve_calls) == 1, f"expected 1 resolve_paths call, got {len(resolve_calls)}"

            localization.invalidate_display_names()
            resolve_calls.clear()

            class _FakeLuaTransport:
                def __init__(self):
                    self.pid = 7777
                    self.tainted = False
                    self.last_duration = 0.01
                    self.last_expression_duration = 0.005

                def alive(self):
                    return True

                def attach(self, pid, **_kwargs):
                    self.pid = pid

                def detach(self):
                    self.pid = None

                def close(self):
                    self.pid = None

                def execute(self, _source, **_kwargs):
                    return (
                        '{"status":"ready","scene":"run","capabilities":{},'
                        '"desiredFeatures":{},"activeFeatures":{},"dormantFeatures":{},'
                        '"featureErrors":{},"rewards":[{"id":"WeaponUpgrade"}]}'
                    )

            class _TimeWarpStub:
                def current_speed(self):
                    return 1.0

                def set_speed(self, value):
                    return float(value)

                def reset(self):
                    return 1.0

            session = Hades2ResidentSession(_FakeLuaTransport(), bootstrap="")
            session_adapter = Hades2Adapter(
                context=context,
                resident_session=session,
                time_warp_controller=_TimeWarpStub(),
            )
            session_adapter.scan()
            assert [c[1] for c in resolve_calls] == [{"game_path": run_app, "query_running": True}], resolve_calls
            resolve_calls.clear()
            obs_one = session_adapter.observe_runtime()
            obs_two = session_adapter.observe_runtime()
            assert obs_one["rewards"][0]["name"] == "运行中目录赐福"
            assert obs_two["rewards"][0]["name"] == "运行中目录赐福"
            assert len(resolve_calls) == 0, f"adapter observations called resolve_paths: {resolve_calls}"

            ext_located = LocatedTarget(7778, ext_exe, ext_app)
            with patch("games.hades2.adapter.locate_target", return_value=ext_located), patch(
                "games.hades2.preparation.locate_target",
                side_effect=AssertionError("connect scan must reuse adapter running_bundle"),
            ):
                session_adapter.connect()
                assert [c[1] for c in resolve_calls] == [{"game_path": ext_app, "query_running": True}], resolve_calls
                resolve_calls.clear()
                obs_ext = session_adapter.observe_runtime()
                assert obs_ext["rewards"][0]["name"] == "外置赐福"
                assert len(resolve_calls) == 0, f"reconnected observation called resolve_paths: {resolve_calls}"

        guard_data = base / "guard_data"
        with patch(
            "games.hades2.preparation.resolve_paths",
            side_effect=AssertionError("running-game guard must block before resolve_paths"),
        ), patch(
            "games.hades2.preparation._command",
            side_effect=AssertionError("running-game guard must block before external commands"),
        ):
            for op in (preparation.prepare, preparation.restore):
                with patch("games.hades2.preparation.locate_target", return_value=live_located):
                    try:
                        op(guard_data)
                    except RuntimeError as error:
                        assert isinstance(error, PresentableError)
                        assert (error.presentation, tuple(error.arguments)) == (
                            "hades2.error.prepareWhileRunning",
                            ("Hades II",),
                        ), error
                    else:
                        raise AssertionError(f"preparation.{op.__name__} ran while game was running")
                with patch("games.hades2.preparation.locate_target", side_effect=AmbiguousTargetError("multiple")):
                    try:
                        op(guard_data)
                    except RuntimeError as error:
                        assert isinstance(error, PresentableError)
                        assert (error.presentation, tuple(error.arguments)) == (
                            "hades2.error.multipleProcesses",
                            ("Hades II",),
                        ), error
                    else:
                        raise AssertionError(f"preparation.{op.__name__} ignored AmbiguousTargetError")
                with patch(
                    "games.hades2.preparation.locate_target",
                    side_effect=BoundedCommandTimeoutError(["/bin/ps"], 5.0),
                ):
                    try:
                        op(guard_data)
                    except RuntimeError as error:
                        assert isinstance(error, PresentableError)
                        assert (error.presentation, tuple(error.arguments)) == (
                            "hades2.error.timeout",
                            ("/bin/ps", "5"),
                        ), error
                    else:
                        raise AssertionError(f"preparation.{op.__name__} ignored BoundedCommandTimeoutError")
        assert not guard_data.exists()

        with patch("games.hades2.preparation.locate_target", return_value=None):
            try:
                preparation.restore(guard_data)
            except RuntimeError as error:
                assert isinstance(error, PresentableError)
                assert error.presentation == "hades2.error.noOriginalBackup"
                assert "没有与当前文件匹配的原始签名备份" in str(error), error
            else:
                raise AssertionError("preparation.restore unexpectedly succeeded without backup")

        with patch("games.hades2.adapter.locate_target", side_effect=BoundedCommandTimeoutError(["/bin/ps"], 2.0)):
            try:
                adapter.scan()
            except RuntimeError as error:
                assert isinstance(error, PresentableError)
                assert (error.presentation, tuple(error.arguments)) == (
                    "hades2.error.timeout",
                    ("/bin/ps", "2"),
                ), error
            else:
                raise AssertionError("Hades2Adapter.scan() did not raise on timeout")

        with patch(
            "games.hades2.adapter.locate_target",
            side_effect=subprocess.CalledProcessError(2, ["/bin/ps"], output=b"", stderr=b""),
        ):
            try:
                adapter.scan()
            except RuntimeError as error:
                assert isinstance(error, PresentableError)
                assert error.presentation == "hades2.error.processQueryFailed"
                assert len(error.arguments) == 3 and error.arguments[2] == "exit 2", error.arguments
            else:
                raise AssertionError("Hades2Adapter.scan() did not raise on CalledProcessError")

        empty_fail = subprocess.CalledProcessError(2, ["/bin/ps"], output=b"", stderr=b"")
        with patch("games.hades2.preparation.bounded_run", side_effect=empty_fail):
            try:
                preparation._command("/bin/ps")
            except RuntimeError as error:
                assert isinstance(error, PresentableError)
                assert (error.presentation, tuple(error.arguments)) == (
                    "hades2.error.commandFailed",
                    ("/bin/ps", "2", "exit 2"),
                ), error
            else:
                raise AssertionError("preparation._command did not raise on CalledProcessError")


# 3. Cold scan single process query & missing install surfacing.
class _MissingInstallController:
    pass


class _MissingInstallSession:
    pid = None
    pending_resume_pid = None
    cleanup_pending = False

    def alive(self):
        return False

    def close(self):
        pass

    def invalidate_generation(self):
        pass


with tempfile.TemporaryDirectory(prefix="mgt-wp33-cold-scan-") as tmp:
    home = Path(tmp)
    _write_hades2_install(home / "Library/Application Support/Steam/steamapps")
    cold_context = GameAdapterContext.from_manifest(HADES2_MANIFEST, home=home)
    cold_adapter = Hades2Adapter(
        context=cold_context,
        resident_session=_MissingInstallSession(),
        time_warp_controller=_MissingInstallController(),
    )
    preparation_process_queries = []
    with patch.dict(os.environ, {"HOME": str(home)}), patch(
        "games.hades2.adapter.locate_target", return_value=None
    ) as process_probe, patch(
        "games.hades2.preparation.locate_target",
        side_effect=lambda *args, **kwargs: preparation_process_queries.append(1) or None,
    ), patch("games.hades2.preparation._uuid", return_value=SUPPORTED_BUILD["uuid"]):
        cold_state = cold_adapter.scan()
    assert process_probe.call_count == 1
    assert preparation_process_queries == [], "cold scan performed a second process query"
    assert cold_state["status"] == "not_running"
    cold_adapter.close()

preparation.invalidate_compatibility_cache()
with tempfile.TemporaryDirectory(prefix="mgt-821-not-installed-") as tmp:
    empty_home = Path(tmp)
    empty_context = GameAdapterContext.from_manifest(HADES2_MANIFEST, home=empty_home)
    not_installed_adapter = Hades2Adapter(
        context=empty_context,
        resident_session=_MissingInstallSession(),
        time_warp_controller=_MissingInstallController(),
    )
    not_installed_router = JsonlRequestRouter(
        not_installed_adapter,
        save_data_root=empty_home / "data",
        target_running_probe=lambda: False,
    )
    try:
        with patch.dict(os.environ, {"HOME": str(empty_home)}), patch(
            "games.hades2.preparation.locate_target", return_value=None
        ), patch("games.hades2.adapter.locate_target", return_value=None):
            reply = not_installed_router.handle({"id": "scan-not-installed", "command": "scan", "params": {}})
            diag = diagnostics.build_diagnostics(not_installed_adapter)
    finally:
        not_installed_router.close()

    assert reply["ok"] is False, reply
    error = reply["error"]
    assert error["code"] == "not_installed", error
    assert error["presentation"] == "hades2.error.gameNotInstalled", error
    assert error.get("arguments") == ["Hades II"], error
    assert "FileNotFoundError" not in error.get("diagnostic", ""), error
    assert "Info.plist" not in error.get("diagnostic", ""), error
    assert reply["state"]["status"] == "not_installed", reply["state"]
    game_build = next(row for row in diag["checks"] if row["id"] == "gameBuild")
    assert game_build["ok"] is False, game_build
    assert game_build["detail"] == "hades2.error.gameNotInstalled", game_build
    assert game_build.get("detailArguments") == ["Hades II"], game_build

print("hades2_install_and_locator_ok")
