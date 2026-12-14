"""Disposable chamber facilities, using the ordinary room commands and resident."""

from copy import deepcopy
import json
from pathlib import Path


GENERATE = "generate_chamber_object"
EXISTS = "hades.error.chamberObjectExists"
DATA = "hades.error.chamberObjectData"
PLACEMENT = "hades.error.chamberObjectPlacement"
CHAMBER_EFFECTS = """
    local starts, handle, spots = 0, HandleSecretSpawns, pedestalIds
    function HandleSecretSpawns(...)
      starts = starts + 1
      return handle(...)
    end
    function setSpots(free) pedestalIds = free and spots or {801} end
    function exitCounts()
      local room = CurrentRun.CurrentRoom
      local function spot(item) return item and item.ObjectId or 0 end
      return table.concat({starts, spot(room.WellShop), spot(room.SellTraitShop), spot(room.ChallengeSwitch)}, ':')
    end
"""


def chamber_journey(game, step, *, post_effect):
    state = step("connect", "open")
    world = state["world"]
    assert world["objects"] == ["trove", "well", "purge"]
    pick = dict(target=state["target"], roomId=world["roomId"], object="well", requestId="spoof")
    if post_effect:
        # The well is already assigned before the presentation callback fails.
        game.native('function RefreshUseButton() error("hades.error.chamberObjectExists") end')
        step(GENERATE, "placed", pick, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == ["0:0:0:0", "1:801:0:0"]
        return
    game.native("CurrentRun.CurrentRoom = DeepCopyTable(CurrentRun.CurrentRoom)")
    step(GENERATE, "moved", pick, error="hades.error.staleRoom", race=True)
    assert game.effects == ["0:0:0:0"] * 2
    current = step("connect", "new-room", detach=True)
    assert current["roomName"] == state["roomName"] and current["world"]["roomId"] != pick["roomId"]
    step(GENERATE, "old-room", pick, error="hades.error.staleRoom", swift_send=False)
    pick = dict(pick, roomId=current["world"]["roomId"])
    step(GENERATE, "bad-kind", dict(pick, object="invalid"), error="hades.error.invalidValue", swift_send=False)
    first = step(GENERATE, "well", pick)["world"]
    assert first["objectReasons"] == {"well": EXISTS}
    step(GENERATE, "well", pick, swift_send=False)
    step(GENERATE, "well", dict(pick, object="purge"), error="host.backend.error.invalidRequest", swift_send=False)
    step(GENERATE, "again", pick, error=EXISTS, swift_send=False)
    assert game.effects == ["1:801:0:0"] * 2

    # Change the room graph without polling. A correlated refusal may retire
    # the old observation but cannot consume a pedestal or authorize a retry.
    purge = dict(pick, object="purge")
    for key, cause, restore, reason in (
        ("missing", "ObstacleData.SellTraitShop = nil", "ObstacleData.SellTraitShop = {}", DATA),
        ("full", "setSpots(false)", "setSpots(true)", PLACEMENT),
        ("taken", "CurrentRun.CurrentRoom.SellTraitShop = {ObjectId=802}",
         "CurrentRun.CurrentRoom.SellTraitShop = nil", EXISTS),
    ):
        game.native(cause)
        step(GENERATE, key, purge, error=reason, race=True)
        assert game.effects == (["1:801:802:0"] if key == "taken" else ["1:801:0:0"]) * 2
        blocked = step("connect", "read-" + key, detach=True)["world"]
        assert blocked["objectReasons"]["purge"] == reason and "purge" not in blocked["objects"]
        step(GENERATE, "blocked-" + key, purge, error=reason, swift_send=False)
        game.native(restore)
        assert "purge" in step("status", "free-" + key)["world"]["objects"]
    step(GENERATE, "purge", purge)
    all_placed = step(GENERATE, "trove", dict(pick, object="trove"))["world"]
    assert all_placed["objects"] == [] and all_placed["objectReasons"] == dict.fromkeys(world["objects"], EXISTS)
    assert game.value("exitCounts()") == "3:801:802:803"
    for owner in ("WellShop", "SellTraitShop", "ChallengeSwitch"):
        assert game.value("CurrentRun.CurrentRoom." + owner + ".ReadyToUse") == "true"
    assert step("connect", "reconnect", detach=True)["world"] == all_placed
    for hub, name in (("house", "DeathArea"), ("courtyard", "RoomPreRun")):
        game.native("CurrentDeathAreaRoom = { Name = '" + name + "' }")
        observed = step("status", hub)
        assert observed["scene"] == hub and "world" not in observed
        step(GENERATE, "ended-" + hub, dict(pick, target=observed["target"]), error="hades.error.staleRoom", swift_send=False)
    assert game.value("exitCounts()") == "3:801:802:803"
    for language in ("en", "zh-CN"):
        path = Path(__file__).resolve().parents[1] / "frontend/Presentation/Localization" / f"hades.{language}.json"
        terms = json.loads(path.read_text())["entries"]
        assert all(terms[key].strip() for key in (DATA, PLACEMENT, EXISTS, "hades.error.staleRoom"))


def chamber_faults(steps):
    denied = next(i for i, row in enumerate(steps) if row["request"]["id"] == "full")
    for fault in ("unproven", "mismatched"):
        path = deepcopy(steps[:denied + 1])
        if fault == "unproven":
            del path[-1]["effects"]
        else:
            path[-1]["wrongNonce"] = True
        yield "chamber-" + fault, path
    for action in ("well", "trove"):
        index = next(i for i, row in enumerate(steps) if row["request"]["id"] == action)
        for fault in ("stillOffered", "notPlaced", "missing", "contradictory", "room", "lost", "ack", "lostPoll"):
            path = deepcopy(steps[:index + 1])
            world = path[-1]["raw"]["result"]["world"]
            if fault == "stillOffered":
                world["objects"].append(action)
            elif fault == "notPlaced":
                world["objectReasons"][action] = PLACEMENT
            elif fault == "missing":
                del world["objectReasons"][action]
            elif fault == "contradictory":
                # A sibling cannot be both offered and occupied, or it
                # becomes an invalid next selection after this ACK.
                if "purge" not in world["objects"]:
                    world["objects"].append("purge")
                world["objectReasons"]["purge"] = EXISTS
            elif fault == "room":
                world["roomId"] = "same-name-successor"
            elif fault == "lostPoll":
                path.append(dict(request=dict(command="status", id="lost-poll"), fault="lost"))
            else:
                path[-1]["fault"] = fault
            yield action + "-" + fault, path
