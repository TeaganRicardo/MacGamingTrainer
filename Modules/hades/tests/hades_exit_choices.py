"""Existing synthetic door graph, driven through the shipping command router."""

import ast
from pathlib import Path


def exit_fixture():
    tree = ast.parse(Path(__file__).with_name("hades_world_workflows_fixture.py").read_text())
    source = next(ast.literal_eval(node.value) for node in tree.body
                  if isinstance(node, ast.Assign) and any(
                      isinstance(target, ast.Name) and target.id == "harness" for target in node.targets))
    setup, marker, _ = source.partition("\nlocal runtime = assert(loadfile(RUNTIME))()")
    assert marker
    return setup


def exit_journey(game, adapter, step, *, post_effect):
    apply, cancel = "apply_world_exit", "cancel_world_exit"

    def counts():
        # One assignment per reward change, one preview per route change.
        # Neither operation may generate a room before departure.
        return game.value("exitCounts()")

    initial = step("connect", "open")
    world = initial["world"]
    a, b = world["doors"]
    common = dict(target=initial["target"], roomId=world["roomId"])
    selected = dict(common, doorToken=a["doorToken"], room="combat", reward="AthenaUpgrade", requestId="spoof")
    if post_effect:
        game.native("""
            local draw = CreateDoorRewardPreview
            function CreateDoorRewardPreview(door)
              draw(door)
              error("hades.error.staleDoor")
            end
        """)
        step(apply, "reward", selected, error="hades.error.outcomeUnknown", race=True)
        return
    first = step(apply, "reward", selected)
    assert first["world"]["doors"][0]["activeLease"] == dict(room="combat", reward="AthenaUpgrade",
                                                             leaseToken="exit:reward")
    step(apply, "reward", selected, swift_send=False)
    step(apply, "reward", dict(selected, reward="ZeusUpgrade"), swift_send=False, error="host.backend.error.invalidRequest")
    assert counts() == "1:1:0"

    route = dict(common, doorToken=b["doorToken"], room="shop")
    both = step(apply, "route", route)
    left, right = both["world"]["doors"]
    assert right["activeLease"] == dict(room="shop", leaseToken="exit:route")
    assert counts() == "1:2:0"
    clear = dict(common, doorToken=b["doorToken"], leaseToken="exit:route")
    step(cancel, "crossed", dict(clear, leaseToken="exit:reward"), swift_send=False, error="hades.error.staleDoor")
    single = step(cancel, "undo-route", clear)
    restored, empty = single["world"]["doors"]
    assert restored == left and "activeLease" not in empty and counts() == "1:3:0"
    undo = dict(common, doorToken=a["doorToken"], leaseToken="exit:reward")
    cleared = step(cancel, "undo-reward", undo)
    assert cleared["world"]["doors"][0]["reward"] == a["reward"] and counts() == "2:4:0"

    # Same room, same object number. A native reroll changes only door
    # identity between selection and execution, with no intervening poll.
    game.native("OfferedExitDoors[100].Room.ChosenRewardType='StackUpgrade'")
    step(apply, "rerolled", selected, error="hades.error.staleDoor", race=True)
    assert counts() == "2:4:0"
    adapter.dispatch("disconnect", {}, "disconnect")
    fresh = step("connect", "after-reroll")
    changed = fresh["world"]["doors"][0]
    assert fresh["world"]["roomId"] == world["roomId"] and changed["doorToken"] != a["doorToken"]
    assert "activeLease" not in changed and changed["reward"] == "StackUpgrade"
    step(apply, "old-door", selected, swift_send=False, error="hades.error.staleDoor")
    step(apply, "rerolled", selected, swift_send=False, error="hades.error.staleDoor")

    # The next room has the same display name. Even an unchanged offered
    # door cannot carry the old room's selection into it.
    game.native("CurrentRun.CurrentRoom = DeepCopyTable(CurrentRun.CurrentRoom)")
    step(apply, "moved", route, error="hades.error.staleRoom", race=True)
    adapter.dispatch("disconnect", {}, "disconnect-again")
    moved = step("connect", "after-room")
    assert moved["roomName"] == initial["roomName"] and moved["world"]["roomId"] != world["roomId"]
    step(cancel, "old-cancel", undo, swift_send=False, error="hades.error.staleRoom")
    assert counts() == "2:4:0"
