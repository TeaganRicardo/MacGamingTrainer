"""One-shot generation through the ordinary Python router and disposable room graph."""

from copy import deepcopy


FISH, CHAOS = "generate_fishing", "generate_chaos_gate"
COUNTERS = """
    function exitCounts()
      return table.concat({traitUses, activated, spawned, assigned, roomGenerationCalls}, ':')
    end
"""


def generate_journey(game, step, *, post_effect):
    original = step("connect", "open")
    selected = dict(target=original["target"], roomId=original["world"]["roomId"], requestId="spoof")
    assert original["world"]["canFish"] and original["world"]["canChaos"]

    if post_effect:
        # The game has already created the object when setup raises exactly
        # the same text as an unavailable placement. Never downgrade this.
        game.native('function SetupObstacle() error("hades.error.worldUnavailable") end')
        step(CHAOS, "gate-fault", selected, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == ["0:0:0:0:0", "0:0:1:0:0"]
        return

    # Same display name, new room between selection and execution; no poll.
    game.native("CurrentRun.CurrentRoom = DeepCopyTable(CurrentRun.CurrentRoom)")
    step(FISH, "moved", selected, error="hades.error.staleRoom", race=True)
    assert game.effects == ["0:0:0:0:0"] * 2
    fresh = step("connect", "new-room", detach=True)
    assert fresh["roomName"] == original["roomName"] and fresh["world"]["roomId"] != selected["roomId"]
    step(CHAOS, "old-room", selected, swift_send=False, error="hades.error.staleRoom")

    current = dict(selected, roomId=fresh["world"]["roomId"])
    fishing = step(FISH, "point", current)["world"]
    assert fishing["canFish"] is False and fishing["fishingReason"] == "existing" and fishing["canChaos"]
    step(FISH, "point", current, swift_send=False)
    step(CHAOS, "point", current, swift_send=False, error="host.backend.error.invalidRequest")
    step(FISH, "another-point", current, swift_send=False, error="hades.error.worldUnavailable")
    assert game.effects == ["1:501:0:0:0"] * 2

    # The only placement becomes occupied by an Erebus gate before dispatch.
    game.native('OfferedExitDoors[850] = { Name = "ShrinePointDoor", ObjectId = 850 }')
    step(CHAOS, "occupied", current, error="hades.error.worldUnavailable", race=True)
    assert game.effects == ["1:501:0:0:0"] * 2
    occupied = step("connect", "occupied-room", detach=True)["world"]
    assert occupied["canChaos"] is False and occupied["chaosReason"] == "occupied"
    step(CHAOS, "blocked", current, swift_send=False, error="hades.error.worldUnavailable")
    game.native("OfferedExitDoors[850] = nil")
    assert step("status", "available")["world"]["canChaos"] is True
    opened = step(CHAOS, "gate", current)["world"]
    assert opened["canChaos"] is False and opened["chaosReason"] == "existing"
    assert opened["canFish"] is False and opened["fishingReason"] == "existing"
    step(CHAOS, "gate", current, swift_send=False)
    step(CHAOS, "another-gate", current, swift_send=False, error="hades.error.worldUnavailable")
    assert game.effects == ["2:501:1:1:1"] * 2
    assert step("connect", "reconnect", detach=True)["world"] == opened
    for hub, room in (("house", "DeathArea"), ("courtyard", "RoomPreRun")):
        game.native("CurrentDeathAreaRoom = { Name = '" + room + "' }")
        observed = step("status", hub)
        assert observed["scene"] == hub and "world" not in observed
        for method in (FISH, CHAOS):
            step(method, hub + method, dict(current, target=observed["target"]), swift_send=False,
                 error="hades.error.staleRoom")
    assert game.value("exitCounts()") == "2:501:1:1:1"


def generation_faults(steps):
    for action, flag, reason in (("point", "canFish", "fishingReason"), ("gate", "canChaos", "chaosReason")):
        index = next(i for i, row in enumerate(steps) if row["request"]["id"] == action)
        for fault in ("missing", "numeric", "stillReady", "wrongReason", "wrongRoom", "lost", "ack", "lostPoll"):
            path = deepcopy(steps[:index + 1])
            world = path[-1]["raw"]["result"]["world"]
            if fault == "missing":
                del world[reason]
            elif fault == "numeric":
                world[flag] = 0
            elif fault == "stillReady":
                world[flag] = True
            elif fault == "wrongReason":
                world[reason] = "placement"
            elif fault == "wrongRoom":
                world["roomId"] = "unrelated"
            elif fault == "lostPoll":
                path.append(dict(request=dict(command="status", id="lost-poll"), fault="lost"))
            else:
                path[-1]["fault"] = fault
            yield action + "-" + fault, path
