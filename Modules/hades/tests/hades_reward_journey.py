"""Hero-owned hub rewards and room-owned run pickups, on the disposable Lua graph."""

from copy import deepcopy


SPAWN = "spawn_reward"
REWARD_EFFECTS = """
    local started = 0
    for _, key in ipairs({ "GiveLoot", "CreateWeaponLoot", "CreateStackLoot", "SpawnObstacle" }) do
      local invoke = _G[key]
      _G[key] = function(...)
        started = started + 1
        return invoke(...)
      end
    end
    function exitCounts() return table.concat({started, spawned, #loot}, ':') end
    function pickup()
      return consumable.Name .. ":" .. tostring(consumable.multiplied) .. ":" ..
        tostring(consumable.extracted == CurrentRun.Hero.ObjectId and ActivatedObjects[consumable.ObjectId] == consumable)
    end
"""


def reward_journey(game, step, *, post_effect):
    initial = step("connect", "open")
    selected = dict(target=initial["target"], roomId=initial["world"]["roomId"], reward="GemDrop", requestId="spoof")
    if post_effect:
        game.native('function ExtractValues() error("hades.error.worldUnavailable") end')
        step(SPAWN, "after-allocation", selected, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == ["0:0:0", "1:1:0"]
        return

    step(SPAWN, "run-gem", selected)
    step(SPAWN, "run-gem", selected, swift_send=False)
    step(SPAWN, "run-gem", dict(selected, reward="ZeusUpgrade"), swift_send=False, error="host.backend.error.invalidRequest")
    assert game.value("pickup()") == "GemDrop:true:true"
    step(SPAWN, "bad-reward", dict(selected, reward="not-in-catalog"), swift_send=False, error="hades.error.invalidValue")
    step(SPAWN, "bad-room", dict(selected, roomId=1), swift_send=False, error="hades.error.staleRoom")
    step(SPAWN, "no-room", dict(selected, roomId=None), swift_send=False, error="hades.error.staleRoom")
    step(SPAWN, "locked", dict(selected, reward="HermesUpgrade"), race=True, error="hades.error.worldUnavailable")
    assert game.effects == ["1:1:0"] * 2
    step("connect", "reset", detach=True)
    # The House retains the ended run, room and Hero. It must not accept
    # the room token, even when the room changed after the last poll.
    game.native('CurrentDeathAreaRoom = { Name = "DeathArea" }')
    step(SPAWN, "ended", selected, race=True, error="hades.error.staleRoom")
    assert game.effects == ["1:1:0"] * 2
    house = step("connect", "house", detach=True)
    assert house["scene"] == "house" and house["target"] == initial["target"] and "world" not in house
    step(SPAWN, "old-room", selected, swift_send=False, error="hades.error.staleRoom")
    hub = dict(target=house["target"], reward="GemDrop")
    step(SPAWN, "old-hero", dict(hub, target={"heroId": "prior"}), swift_send=False, error="hades.error.staleTarget")
    step(SPAWN, "no-pickup", dict(hub, reward="RoomRewardMoneyDrop"), race=True, error="hades.error.worldUnavailable")
    assert game.effects == ["1:1:0"] * 2
    step("connect", "house-retry", detach=True)
    step(SPAWN, "house-gem", hub)
    assert game.value("pickup()") == "GemDrop:nil:true"
    step(SPAWN, "house-loot", dict(hub, reward="HermesUpgrade"))
    assert game.value("exitCounts()") == "3:2:1"
    # No poll: the same Hero owns a roomless pickup across both hubs.
    for name, scene in (("RoomPreRun", "courtyard"), ("DeathArea", "house")):
        game.native('CurrentDeathAreaRoom = { Name = "' + name + '" }')
        moved = step(SPAWN, "to-" + scene, hub)
        assert moved["target"] == house["target"] and moved["scene"] == scene and "world" not in moved
        assert game.value("pickup()") == "GemDrop:nil:true"
    assert game.value("exitCounts()") == "5:4:1"
    game.native('CurrentDeathAreaRoom = { Name = "RoomPreRun" }')
    court = step("status", "courtyard")
    assert court["scene"] == "courtyard" and "world" not in court
    step(SPAWN, "court-loot", dict(hub, reward="ZeusUpgrade", roomId=None))
    assert game.value("exitCounts()") == "6:4:2"
    step("connect", "reconnect", detach=True)
    step(SPAWN, "court-loot", dict(hub, reward="ZeusUpgrade", roomId=None), swift_send=False)
    assert game.value("exitCounts()") == "6:4:2"
    # The inverse race: a hub request must not inherit a newly active room.
    game.native("CurrentDeathAreaRoom = nil")
    step(SPAWN, "returned", hub, race=True, error="hades.error.staleRoom")
    assert game.effects == ["6:4:2"] * 2
    resumed = step("connect", "run-again", detach=True)
    assert resumed["scene"] == "run" and resumed["target"] == house["target"]
    assert game.value("exitCounts()") == "6:4:2"


def reward_faults(steps):
    for action in ("run-gem", "house-gem", "court-loot"):
        index = next(i for i, row in enumerate(steps) if row["request"]["id"] == action)
        for fault in ("otherScope", "wrongHero", "wrongOwner", "lost", "ack", "lostPoll"):
            path = deepcopy(steps[:index + 1])
            state = path[-1]["raw"]["result"]
            if fault == "otherScope":
                destination = "house" if action == "run-gem" else "open"
                observed = next(row for row in steps if row["request"]["id"] == destination)
                path[-1]["raw"]["result"] = deepcopy(observed["raw"]["result"])
                assert path[-1]["raw"]["result"]["heroId"] == state["heroId"]
            elif fault == "wrongHero":
                state["heroId"] = "next"
            elif fault == "wrongOwner":
                if action == "run-gem":
                    state["world"]["roomId"] = "another-room"
                else:
                    state["world"] = path[0]["raw"]["result"]["world"]
            elif fault == "lostPoll":
                path.append(dict(request=dict(command="status", id="lost-poll"), fault="lost"))
            else:
                path[-1]["fault"] = fault
            yield action + "-" + fault, path
