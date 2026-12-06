import sys
import tempfile
import json
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import diagnostics, schema
from games.hades2.config import DISPLAY_NAME
from games.hades2.adapter import Hades2Adapter
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context


STALE_STATE = {
    "connected": True,
    "pid": 7331,
    "status": "ready",
    "scene": "run",
    "runtimeDiagnostics": {"revision": 49, "heroObjectId": 123},
    "runCount": 7,
    "featureSupport": {"invincibility": True},
    "statSupport": {"health": True},
}


def make_adapter(refresh_result=None, refresh_error=None):
    context = hades2_adapter_context(Path(tempfile.mkdtemp(prefix="mgt-diagnostic-adapter-")))
    session = FakeResidentSession(refresh_result, handler=lambda *args: refresh_error)
    adapter = Hades2Adapter(context=context, resident_session=session, time_warp_controller=FakeTimeWarpController())
    adapter.state.update(STALE_STATE)
    return adapter


def build(adapter, identity, command="diagnostics"):
    with tempfile.TemporaryDirectory(prefix="mgt-diagnostics-live-status-") as directory:
        root = Path(directory)
        game = root / "Hades II.app"
        saves = root / "Saves"
        game.mkdir()
        saves.mkdir()
        completed = SimpleNamespace(returncode=1, stdout="", stderr="not available")
        with (
            patch.object(diagnostics.preparation, "GAME", game),
            patch.object(diagnostics.preparation, "SAVES", saves),
            patch.object(diagnostics.preparation, "compatibility", return_value=identity),
            patch.object(diagnostics.localization, "official_display_names", return_value={"WeaponUpgrade": "测试"}),
            patch("core.target_probe.subprocess.run", return_value=completed),
        ):
            return adapter.dispatch(command, {}, "diagnostics-test")


def test_failed_live_refresh_does_not_report_stale_runtime_state_as_ok():
    adapter = make_adapter(refresh_error=RuntimeError("status refresh failed"))
    result = build(adapter, {
        "version": "143476",
        "steam_build": "25481925",
        "compatible": True,
        "warnings": [],
    })

    checks = {item["id"]: item for item in result["checks"]}
    assert checks["runtimeRefresh"]["name"] == "hades2.diagnostics.check.runtimeRefresh"
    assert checks["runtimeRefresh"]["ok"] is False
    assert "status refresh failed" in checks["runtimeRefresh"]["detail"]
    for check_id in (
        "process",
        "luaConnection",
        "luaRevision",
        "currentScene",
        "heroObjectId",
        "runCount",
    ):
        assert checks[check_id]["ok"] is False, check_id
        assert checks[check_id]["status"] == "unknown", check_id
    process_check = checks["process"]
    assert process_check["nameArguments"] == [DISPLAY_NAME]
    assert process_check["detail"] == "hades2.diagnostics.detail.unavailableLastPid"
    assert process_check["detailArguments"] == [str(STALE_STATE["pid"])]
    assert result["state"] == {}
    assert [call['kind'] for call in adapter.runtime.calls] == ["observe"]


def test_feature_support_inventory_tracks_schema_without_a_mirror():
    synthetic = "syntheticDiagnosticToggle"
    assert synthetic not in schema.TOGGLES
    fresh_state = {
        "connected": True,
        "pid": 7331,
        "status": "ready",
        "scene": "run",
        "runtimeDiagnostics": {"revision": 51, "heroObjectId": 123},
        "runCount": 7,
        "featureSupport": {synthetic: True, "gameSpeed": True},
        "statSupport": {},
    }
    adapter = make_adapter(refresh_result=fresh_state)
    with patch.object(schema, "TOGGLES", schema.TOGGLES + (synthetic,)):
        result = build(adapter, {
            "version": "143476",
            "steam_build": "25481925",
            "compatible": True,
            "warnings": [],
        })

    feature_checks = [
        item for item in result["checks"]
        if item["id"].startswith("featureSupport.")
    ]
    feature_ids = [item["id"].removeprefix("featureSupport.") for item in feature_checks]
    assert feature_ids == [*schema.TOGGLES, synthetic, "damageMultiplier", "gameSpeed"], feature_ids
    assert next(item for item in feature_checks if item["id"].endswith(synthetic))["ok"] is True
    rarity = next(item for item in feature_checks if item["id"] == "featureSupport.boonRarityEnabled")
    assert rarity["nameArguments"] == ["hades2.feature.boonRarity"]
    assert rarity["status"] == "unknown"


def test_incompatible_game_identity_reports_localizable_warning():
    fresh_state = {"connected": False, "pid": None, "status": "not_running"}
    adapter = make_adapter(refresh_result=fresh_state)
    result = build(adapter, {
        "version": "199999",
        "steam_build": "99999999",
        "compatible": False,
        "uuid": "test-executable",
    })

    checks = {item["id"]: item for item in result["checks"]}
    identity_check = checks["gameBuild"]
    assert identity_check["name"] == "hades2.diagnostics.check.gameBuild"
    assert identity_check["ok"] is False
    assert identity_check["status"] == "warning"
    assert identity_check["detail"] == "hades2.error.unverifiedBuildWarning"
    assert identity_check["detailArguments"] == ["199999", "99999999", "test-executable"]
    assert result["state"]["status"] == fresh_state["status"]
    assert result["passed"] < result["total"]


def test_public_diagnostics_read_is_read_only_for_each_connection_outcome():
    identity = {"version": "143476", "steam_build": "25481925", "compatible": True}
    for mode in ("connected", "disconnected", "observation_failure", "alive_failure"):
        adapter = make_adapter(refresh_result=STALE_STATE)
        if mode == "disconnected": adapter.runtime.live = False
        if mode == "observation_failure":
            adapter.runtime.handler = lambda *args: RuntimeError("observation unavailable")
        if mode == "alive_failure":
            def failed_alive(): raise RuntimeError("liveness unavailable")
            adapter.runtime.alive = failed_alive
        adapter.preferences['invincibility'] = True
        before = json.dumps(adapter.preferences, sort_keys=True)
        result = build(adapter, identity, "diagnostics")
        refresh = next(row for row in result['checks'] if row['id'] == 'runtimeRefresh')
        assert refresh['ok'] is (mode == 'connected'), mode
        if mode == 'disconnected':
            assert refresh['status'] == 'unknown'
            assert next(row for row in result['checks'] if row['id'] == 'luaConnection')['status'] == 'unknown'
        assert json.dumps(adapter.preferences, sort_keys=True) == before
        assert not adapter.preference_store.path.exists()
        assert all(call['kind'] == 'observe' for call in adapter.runtime.calls)


if __name__ == "__main__":
    test_failed_live_refresh_does_not_report_stale_runtime_state_as_ok()
    test_feature_support_inventory_tracks_schema_without_a_mirror()
    test_incompatible_game_identity_reports_localizable_warning()
    test_public_diagnostics_read_is_read_only_for_each_connection_outcome()
    print("diagnostics_live_status_ok")
