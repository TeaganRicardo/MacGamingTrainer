"""One-shot generation through the ordinary Python router and disposable room graph."""

from copy import deepcopy


FISH, CHAOS = "generate_fishing", "generate_chaos_gate"
# The resident writes ForceFishing before calling any fixture function.
# Count entry into activation and allocation, not just successful callbacks.
COUNTERS = """
    local activate, spawn = Activate, SpawnObstacle
    local activations, allocations = 0, 0
    function Activate(...)
      activations = activations + 1
      return activate(...)
    end
    function SpawnObstacle(...)
      allocations = allocations + 1
      return spawn(...)
    end
    function exitCounts()
      local room = CurrentRun.CurrentRoom
      local gate
      for _, door in pairs(OfferedExitDoors) do
        if door.Name == "SecretDoor" then gate = door.ObjectId end
      end
      return table.concat({traitUses, activations, activated, allocations, spawned, assigned, roomGenerationCalls,
          tostring(room.ForceFishing), tostring(room.FishingPointId), tostring(CurrentRun.LastFishingPointDepth),
          tostring(room.ForceSecretDoor), tostring(gate), tostring(CurrentRun.LastSecretDepth)}, ':')
    end
"""
EMPTY = "0:0:0:0:0:0:0:nil:nil:nil:nil:nil:nil"
FISHING = "1:1:501:0:0:0:0:true:501:8:nil:nil:nil"
BOTH = "2:1:501:1:1:1:1:true:501:8:true:701:8"


def generate_journey(game, step, *, post_effect):
    original = step("connect", "open")
    selected = dict(target=original["target"], roomId=original["world"]["roomId"], requestId="spoof")
    assert original["world"]["canFish"] and original["world"]["canChaos"]

    if post_effect == "fish":
        # No callback has completed, but the resident already owns a forced point.
        game.native('function UseHeroTraitsWithValue() error("hades.error.worldUnavailable") end')
        step(FISH, "fishing-fault", selected, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == [EMPTY, "0:0:0:0:0:0:0:true:nil:nil:nil:nil:nil"]
        return
    if post_effect == "owner":
        game.native("""
            function ChooseNextRoomData()
              CurrentRun.CurrentRoom = DeepCopyTable(CurrentRun.CurrentRoom)
              error("hades.error.worldUnavailable")
            end
        """)
        step(CHAOS, "lost-owner", selected, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == [EMPTY, "owner-lost"]
        return
    if post_effect == "gate":
        game.native('function SetupObstacle() error("hades.error.worldUnavailable") end')
        step(CHAOS, "gate-fault", selected, error="hades.error.outcomeUnknown", race=True)
        assert game.effects == [EMPTY, "0:0:0:1:1:0:0:nil:nil:nil:nil:nil:nil"]
        return

    # A known refusal with exactly the same text, before the first write.
    game.native("CurrentRun.CurrentRoom.rodUnlocked = false")
    step(FISH, "no-rod", selected, error="hades.error.worldUnavailable", race=True)
    assert game.effects == [EMPTY, EMPTY]
    game.native("CurrentRun.CurrentRoom.rodUnlocked = true")
    assert step("connect", "restored-rod", detach=True)["world"]["canFish"]

    # Same display name, new room between selection and execution; no poll.
    game.native("CurrentRun.CurrentRoom = DeepCopyTable(CurrentRun.CurrentRoom)")
    step(FISH, "moved", selected, error="hades.error.staleRoom", race=True)
    assert game.effects == [EMPTY] * 2
    fresh = step("connect", "new-room", detach=True)
    assert fresh["roomName"] == original["roomName"] and fresh["world"]["roomId"] != selected["roomId"]
    step(CHAOS, "old-room", selected, swift_send=False, error="hades.error.staleRoom")

    current = dict(selected, roomId=fresh["world"]["roomId"])
    fishing = step(FISH, "point", current)["world"]
    assert fishing["canFish"] is False and fishing["fishingReason"] == "existing" and fishing["canChaos"]
    step(FISH, "point", current, swift_send=False)
    step(CHAOS, "point", current, swift_send=False, error="host.backend.error.invalidRequest")
    step(FISH, "another-point", current, swift_send=False, error="hades.error.worldUnavailable")
    assert game.effects == [FISHING] * 2

    # The only placement becomes occupied by an Erebus gate before dispatch.
    game.native('OfferedExitDoors[850] = { Name = "ShrinePointDoor", ObjectId = 850 }')
    step(CHAOS, "occupied", current, error="hades.error.worldUnavailable", race=True)
    assert game.effects == [FISHING] * 2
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
    assert game.effects == [BOTH] * 2
    assert step("connect", "reconnect", detach=True)["world"] == opened
    for hub, room in (("house", "DeathArea"), ("courtyard", "RoomPreRun")):
        game.native("CurrentDeathAreaRoom = { Name = '" + room + "' }")
        observed = step("status", hub)
        assert observed["scene"] == hub and "world" not in observed
        for method in (FISH, CHAOS):
            step(method, hub + method, dict(current, target=observed["target"]), swift_send=False,
                 error="hades.error.staleRoom")
    assert game.value("exitCounts()") == BOTH


def generation_faults(steps):
    missing = deepcopy(steps[:2])
    assert missing[-1]["request"]["id"] == "no-rod"
    del missing[-1]["effects"]
    yield "missingEvidence", missing
    partial = deepcopy(missing)
    partial[-1]["effects"] = ["0:0:0:0:0"] * 2  # Callback counters without room ownership.
    yield "incompleteEvidence", partial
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
