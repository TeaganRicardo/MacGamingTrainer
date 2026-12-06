
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades2.adapter import Hades2Adapter
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context


# Regression: the resident is attached and compatible in Hero-less Crossroads,
# but its aggregate combat 'ready' predicate is false. Stored session intent
# must replay without trying to write the missing Hero's stats/vitals or a
# future-room one-shot in that scene.
with tempfile.TemporaryDirectory(prefix="mgt-scene-owner-replay-") as temporary:
    context = hades2_adapter_context(Path(temporary))
    waiting = {
        "status": "waiting",
        "scene": "crossroads",
        "capabilities": {
            "setFeature": True,
            "setHealth": False,
            "setMana": False,
            "setArmor": False,
            "setResource": True,
            "setRerolls": False,
            "setSpellCharge": False,
            "setStats": True,
            "setElements": False,
        },
        "statAvailable": {"moveSpeed": False},
        "desiredFeatures": {},
        "activeFeatures": {},
        "dormantFeatures": {},
        "featureErrors": {},
        "stats": {},
        "resources": [],
        "elements": [],
    }
    resident = FakeResidentSession(payload=waiting)
    adapter = Hades2Adapter(
        context=context,
        resident_session=resident,
        time_warp_controller=FakeTimeWarpController(),
    )
    adapter.preferences = adapter._default_preferences()
    adapter.preferences.update(
        damageMultiplier=2.0,
        infiniteAmmo=True,
        statLocks={"moveSpeed": 150},
        vitalLocks={"health": {"current": 40, "max": 100}},
        rerollsLock=2,
    )
    adapter.preference_initialized = True
    adapter.preference_dirty = True
    observed = adapter.execute("status", {})
    batches = [call["batch"] for call in resident.calls if call["kind"] == "reconcile"]
    assert len(batches) == 1, "Hero-less Crossroads skipped durable resident replay"
    batch = batches[0]
    assert ("set_feature", {"feature": "damageMultiplier", "value": 2.0}) in batch
    assert not any(
        params.get("feature") == "damageEnabled" for command, params in batch
    ), "the retired damage toggle must not replay as an independent intent"
    assert ("set_feature", {"feature": "infiniteAmmo", "value": True}) in batch
    assert any(command == "stage_desired_locks" for command, _ in batch), (
        "cold attach failed to give ownerless locks to the resident"
    )
    unsafe = {"set_stat", "set_vital", "lock_vital", "set_rerolls", "lock_rerolls",
              "set_element", "lock_element"}
    assert not (unsafe & {command for command, _ in batch}), (
        "missing owner sent unsafe replay mutations to the resident"
    )
    assert adapter.preference_dirty, "unavailable Hero-owned locks were discarded"
    assert observed["healthLocked"] is False and observed["rerollsLocked"] is False
    assert observed["rerolls"] is None and observed["stats"] == {}
    assert observed["desiredLocks"]["vitals"] == {"health": {"current": 40, "max": 100}}
    assert observed["desiredLocks"]["rerolls"] == 2
    assert observed["desiredLocks"]["stats"] == {"moveSpeed": 150}
    assert adapter.preferences["statLocks"]["moveSpeed"] == 150
    assert observed["status"] == "waiting"

    # Durable session intent must cross the resident boundary whenever the
    # resident advertises its session owner. Presentation "ready" is not an
    # execution authority for boon/gathering/Chaos desired state.
    before_direct = len(resident.calls)
    adapter.set_boon_rarity_desired({
        "target": "Rare", "multiplier": 125,
        "forceLegendary": False, "forceDuo": False,
    })
    adapter.set_gathering_desired("flora", 35)
    adapter.set_chaos_gate_desired(20)
    direct = resident.calls[before_direct:]
    assert [call["command"] for call in direct if call["kind"] == "mutate"] == [
        "set_boon_rarity",
        "set_gathering_probabilities",
        "set_chaos_gate_probability",
    ], f"waiting session owner was blocked by presentation readiness: {direct!r}"

    # The same resident later enters an owned run: pending durable locks may
    # cross the resident boundary without a new click. World one-shots are
    # intentionally absent because reconnect must never re-arm them.
    resident.payload.update({
        "status": "ready",
        "scene": "run",
        "capabilities": {
            **waiting["capabilities"],
            "setHealth": True, "setMana": True, "setArmor": True,
            "setRerolls": True, "setSpellCharge": True, "setElements": True,
        },
        "statAvailable": {"moveSpeed": True},
        "stats": {"moveSpeed": {"locked": False, "target": None, "value": 100}},
        "health": 20, "maxHealth": 80, "rerolls": 1,
    })
    adapter.execute("status", {})
    batches = [call["batch"] for call in resident.calls if call["kind"] == "reconcile"]
    assert len(batches) == 2, "owner recovery did not attempt deferred replay"
    available_commands = {command for command, _ in batches[-1]}
    required = {"set_stat", "set_vital", "lock_vital", "set_rerolls",
                "lock_rerolls"}
    assert required <= available_commands, (
        f"missing {sorted(required - available_commands)} from recovery batch "
        f"{batches[-1]!r}; observation {adapter.state!r}"
    )

print("hades2_scene_owner_replay_ok")
