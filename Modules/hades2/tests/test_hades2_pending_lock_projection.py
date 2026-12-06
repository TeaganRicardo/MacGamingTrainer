"""Durable locks stay pending until a resident supplies live observations."""

import copy
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
from games.hades2.preferences import Hades2PreferenceStore
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context


with tempfile.TemporaryDirectory(prefix="mgt-pending-locks-") as temporary:
    context = hades2_adapter_context(temporary)
    desired = Hades2PreferenceStore.defaults()
    desired.update(statLocks={"moveSpeed": 150}, rerollsLock=13, gameSpeed=1.5,
                   vitalLocks={"health": {"current": 40, "max": 100}},
                   resourceLocks={"Money": 33, "Ash": 24}, elementLocks={"Fire": 55}, biomeTimerFrozen=True)
    Hades2PreferenceStore(context.data_dir / "desired-state.json").save(desired)
    resident = FakeResidentSession(pid=None)
    adapter = Hades2Adapter(context=context, resident_session=resident,
                            time_warp_controller=FakeTimeWarpController(), game_path=Path(temporary) / "Absent.app")
    adapter.save_profile("Pending Locks")
    router = JsonlRequestRouter(adapter, save_data_root=Path(temporary) / "saves", target_running_probe=lambda: False)
    host = {}
    sequence = 0

    def send(command, params=None):
        global sequence
        sequence += 1
        reply = router.handle({"id": str(sequence), "command": command, "params": params or {}})
        assert reply["ok"], reply
        host.update(reply["result"])
        return copy.deepcopy(host)

    pending = send("load_profile", {"name": "Pending Locks"})
    assert pending["rerolls"] is None and pending["money"] is None and pending["health"] is None
    assert pending["stats"] == {}
    assert all(pending[key] is False for key in ("rerollsLocked", "moneyLocked", "healthLocked", "biomeTimeLocked"))
    assert pending["gameSpeed"] == 1.5 and pending["runtimeDiagnostics"] is None
    assert pending["desiredLocks"] == {
        "stats": {"moveSpeed": 150}, "vitals": {"health": {"current": 40, "max": 100}},
        "resources": {"Money": 33, "Ash": 24}, "elements": {"Fire": 55}, "rerolls": 13, "biomeTime": True,
    }
    assert resident.calls == [], "reading persisted intent crossed the resident boundary"

    resident.pid = 4242
    resident.payload.update(status="waiting", scene="crossroads", capabilities={"setFeature": False},
                            health=20, maxHealth=80, healthLocked=False, money=5, moneyLocked=False,
                            rerolls=2, rerollsLocked=False, biomeTime=9, biomeTimeLocked=False,
                            stats={"moveSpeed": {"value": 100, "target": None, "locked": False}},
                            resources=[{"id": "Ash", "name": "Ash", "count": 7, "locked": False}],
                            elements=[{"id": "Fire", "name": "Fire", "count": 3, "locked": False}])
    waiting = send("status")
    assert waiting["rerolls"] == 2 and waiting["rerollsLocked"] is False
    assert waiting["stats"]["moveSpeed"] == {"value": 100, "target": None, "locked": False}
    assert waiting["health"] == 20 and waiting["money"] == 5
    assert waiting["resources"][0]["count"] == 7 and waiting["elements"][0]["count"] == 3
    assert waiting["desiredLocks"] == pending["desiredLocks"]

    resident.payload.update(status="ready", scene="run", health=40, maxHealth=100, healthLocked=True,
                            money=33, moneyLocked=True, rerolls=13, rerollsLocked=True, biomeTimeLocked=True,
                            stats={"moveSpeed": {"value": 145, "target": 150, "locked": True}},
                            resources=[{"id": "Ash", "name": "Ash", "count": 24, "locked": True}],
                            elements=[{"id": "Fire", "name": "Fire", "count": 55, "locked": True}])
    confirmed = send("status")
    assert confirmed["rerolls"] == 13 and confirmed["rerollsLocked"] is True
    assert confirmed["stats"]["moveSpeed"] == {"value": 145, "target": 150, "locked": True}
    assert confirmed["desiredLocks"] == pending["desiredLocks"]
    assert all(call["kind"] == "status" for call in resident.calls), resident.calls
    adapter.close()

print("hades2_pending_lock_projection_ok")
