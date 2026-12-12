"""Execute traversal edits at the stock cell, door and minimap boundaries."""

from pathlib import Path
import sys
from types import SimpleNamespace as Record
import unittest

from test_deadcells_free_movement import Object, encode, execute, fn
from test_deadcells_head_selector import Builder

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from traversal import _physical_doors, activate_teleporters, move_to_exit  # noqa: E402


class Traversal(Builder):
    def __init__(self):
        super().__init__(None, Record(position=(2, 3, 0.5, 1.0), velocity=(0.2, 0.4, 1.0, -0.1)), None)
        self.stage = Record(entities=Record(length=0, array=[]), viewport=object(), map=[])
        self.stable = self.hero.position

    def add(self, kind, x, **kwargs):
        entity = Record(kind=kind, cx=x, cy=7, xr=0.625, yr=1.0, _level=self.stage,
                        destroyed=False, broken=False, opened=False, **kwargs)
        self.stage.entities.array.append(entity)
        self.stage.entities.length += 1
        return entity

    def read_global(self, index, kind):
        return self.constant({(2614, "en.inter.$Exit"): "exit", (1555, "en.inter.$Teleport"): "portal"}[index, kind])

    def emit(self, opcode, **args):
        return super().emit("Mov" if opcode == "ToDyn" else opcode, **args)

    def boolean_from(self, value):
        return value

    def native_call(self, method, args):
        self.calls.append(method)
        owner, *rest = args
        if method == 815:
            return self.walkable(*rest)
        if method == 831:
            owner.velocity = (0, 0, 0, 0)
        elif method == 2012:
            owner.position = tuple(rest)
        elif method == 2151:
            assert owner is self.hero
        elif method == 2858:
            assert owner is self.stage.viewport and rest == [self.hero, True]
        elif method == 7582:
            assert not owner.broken and not owner.opened
            owner.opened = True
        elif method == 3191:
            owner.append(tuple(rest))
        else:
            return super().native_call(method, args)

    @staticmethod
    def walkable(x, y):
        return x != 4 and y < 8

    def fixed_update(self):
        # Stuck-in-wall recovery in Hero.fixedUpdate restores lastStablePt.
        if not self.walkable(*self.hero.position[:2]):
            self.hero.position = self.stable


class TraversalTests(unittest.TestCase):
    def test_standing_position_survives_floor_collision_check(self):
        game = Traversal()
        game.add("exit", 3, destLevel="elsewhere")
        game.add("exit", 4, destLevel="target")
        door = game.add("exit", 6, destLevel="target")
        game.add("exit", 7, destLevel="target")
        # Prior setPosPixel normalized yr=1 to the solid cell underneath.
        y = (door.cy + door.yr) * 24
        game.hero.position = (door.cx, int(y / 24), door.xr, y / 24 % 1)
        game.fixed_update()
        self.assertEqual(game.hero.position, game.stable)
        outcome, detail = game.register(), game.register()
        move_to_exit(game, game.constant(game.hero), game.constant(game.stage), game.constant("target"), outcome, detail)
        self.assertEqual(game.run(outcome, detail), ("ok", "target"))
        game.fixed_update()
        self.assertEqual(game.hero.position, (6, 7, 0.625, 1))
        self.assertEqual(game.hero.velocity, (0, 0, 0, 0))
        self.assertEqual(game.calls[-4:], [831, 2012, 2151, 2858])

    def test_activate_only_current_usable_portals_once(self):
        game = Traversal()
        game.add("exit", 1)
        game.add("portal", 2).destroyed = True
        game.add("portal", 3)._level = object()
        game.add("portal", 4).broken = True
        game.add("portal", 5).opened = True
        game.add("portal", 6)
        game.add("portal", 7)
        first = activate_teleporters(game, game.constant(game.stage))
        again = activate_teleporters(game, game.constant(game.stage))
        self.assertEqual(game.run(first, again), ("2", "0"))
        self.assertEqual(game.stage.map, [(6, 7), (7, 7)])

    def test_only_explicit_activation_opens_the_focused_door(self):
        stock = fn(2062, 24, [(23, "CallMethod", {"dst": 2, "field": 97, "args": [3, 0, 1]})])
        _physical_doors(stock, encode, 0)
        hero = Object({25: 1})
        door = Object({25: 1, 91: False, 144: True, 146: True})
        button = Object({130: door})
        opened = []
        elevator = Object({25: 1, 91: False, 144: True, 146: True})
        dispatches = []
        calls = {
            6007: lambda target, kind: target is kind or (target is elevator and kind is door),
            6944: lambda *args: opened.append(args),
            23285: lambda *args: dispatches.append(args),
        }
        classes = {1405: door, 7129: button, 6020: elevator}
        for enabled, target, expected in (
            (False, door, False), (True, object(), False), (True, door, True), (True, button, True),
        ):
            door.fields[144] = True
            opened.clear()
            execute(stock.ops[:-1], 23, {0: hero, 1: False, 3: target}, {0: enabled, **classes}, calls)
            self.assertEqual(opened, [(door, hero, False)] if expected else [])
            self.assertEqual(door.fields[144], not expected)

        # Resolve the stock virtual call to ElevatorDoor.onActivate. With
        # the lift away it must still summon it; when docked it owns passage.
        stock.ops[-1] = encode("Call3", {"dst": 2, "fun": 23285, "arg0": 3, "arg1": 0, "arg2": 1})
        for enabled in (False, True):
            opened.clear()
            dispatches.clear()
            execute(stock.ops, 23, {0: hero, 1: False, 3: elevator}, {0: enabled, **classes}, calls)
            self.assertEqual(dispatches, [(elevator, hero, False)])
            self.assertFalse(opened)
            self.assertTrue(elevator.fields[144])


if __name__ == "__main__":
    unittest.main()
