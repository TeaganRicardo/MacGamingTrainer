"""Exercise emitted hit guards with HashLink's throwing checked-cast semantics."""

import ast
import unittest
from pathlib import Path
from types import SimpleNamespace

TOOLS = Path(__file__).resolve().parents[1] / "tools"
ENTITY, HERO, MOB, BOSS = 171, 323, 446, 526
CLASSES = {369: HERO, 397: MOB, 341: BOSS}
PARENT = {HERO: ENTITY, MOB: ENTITY, BOSS: MOB}


def index(value):
    return SimpleNamespace(value=value)


def opcode(name, args):
    return SimpleNamespace(op=name, df={key: index(value) for key, value in args.items()})


def typed(kind, **fields):
    return kind, {int(key[1:]): value for key, value in fields.items()}


def is_class(obj, expected):
    if obj is None:
        return False
    actual = obj[0]
    while actual is not None:
        if actual == expected:
            return True
        actual = PARENT.get(actual)
    return False


def emitted(file, hook):
    # Run the actual emitters without requiring the separate asset compiler in CI.
    ast_tree = ast.parse((TOOLS / file).read_text())
    ast_tree.body = [node for node in ast_tree.body if not isinstance(node, ast.ImportFrom)]
    ns = {"tIndex": index}
    exec(compile(ast_tree, file, "exec"), ns)
    one_hit = hook == "install_one_hit_guard"
    seam, size = (200, 227) if one_hit else (835, 840)
    ops = [opcode("Nop", {}) for _ in range(size)]
    if one_hit:
        ops[180] = opcode("Call2", {"fun": 854})
        ops[200] = opcode("GetThis", {"dst": 14, "field": 51})
        ops[208] = opcode("Sub", {"dst": 14, "a": 14, "b": 11})
    else:
        ops[835] = opcode("Call4", {"dst": 2, "fun": 2046, "arg0": 0, "arg1": 53, "arg2": 56, "arg3": 44})
        for branch in ns["_HIT_BYPASSES"]:
            ops[branch] = opcode("JAlways", {"offset": 835 - branch})
    function = SimpleNamespace(
        ops=ops, regs=[index(0) for _ in range(60)], debuginfo=index([0] * size),
        assigns=[], nops=index(size), nregs=index(60),
    )
    code = SimpleNamespace(
        fn=lambda _: function, full_func_name=lambda _: "Entity.applyAttackResult",
        global_types={global_id: index({369: 935, 397: 966, 341: 889}[global_id]) for global_id in CLASSES},
    )
    ns[hook](code, opcode, 1)
    return function.regs, function.ops[seam:seam + len(function.ops) - size]


def execute(reg_types, ops, target, source, *, enabled=True, damage_type=0, successful=True, weapon=True):
    r = {0: target, 1: typed(0, f7=source, f8=object() if weapon else None, f13=damage_type),
         11: 4, 53: 2.5, 56: 4.0}
    globals_ = {1: enabled, **CLASSES}
    pc = 0
    while pc < len(ops):
        instruction = ops[pc]
        pc += 1
        op = instruction.op
        a = {key: value.value for key, value in instruction.df.items()}
        if op == "GetGlobal":
            r[a["dst"]] = globals_[a["global"]]
        elif op == "GetThis":
            r[a["dst"]] = r[0][1][a["field"]]
        elif op == "Field":
            r[a["dst"]] = r[a["obj"]][1][a["field"]]
        elif op == "Call1":
            if a["fun"] == 1814:
                r[a["dst"]] = successful
            elif a["fun"] == 1059:
                # Native Mob.isTrashMob reads only the explicit CastleDB props flag.
                r[a["dst"]] = r[a["arg0"]][1].get(129, {}).get("props", {}).get("isTrashMob") is True
            else:
                raise AssertionError(a["fun"])
        elif op == "Call2" and a["fun"] == 6007:
            r[a["dst"]] = is_class(r[a["arg0"]], r[a["arg1"]])
        elif op in ("SafeCast", "UnsafeCast"):
            value = r[a["src"]]
            kind = reg_types[a["dst"]].value
            if value is not None and not is_class(value, kind):
                raise TypeError(f"{op}: object {value[0]} cannot be used as {kind}")
            r[a["dst"]] = value
        elif op == "EnumIndex":
            r[a["dst"]] = r[a["value"]]
        elif op in ("Float", "Int"):
            assert a["ptr"] == 1
            r[a["dst"]] = 0
        elif op == "Mov":
            r[a["dst"]] = r[a["src"]]
        else:
            jump = {
                "JFalse": lambda: not r[a["cond"]], "JTrue": lambda: r[a["cond"]],
                "JNull": lambda: r[a["reg"]] is None, "JNotNull": lambda: r[a["reg"]] is not None,
                "JNotEq": lambda: r[a["a"]] != r[a["b"]], "JEq": lambda: r[a["a"]] == r[a["b"]],
                "JNotGte": lambda: not r[a["a"]] >= r[a["b"]], "JSGte": lambda: r[a["a"]] >= r[a["b"]],
            }[op]
            if jump():
                pc += a["offset"]
    return r[11], (r[53], r[56])


class CombatGuards(unittest.TestCase):
    def test_lethal_hit_changes_only_eligible_stock_damage(self):
        regs, ops = emitted("one_hit.py", "install_one_hit_guard")
        player = typed(HERO, f108="player")
        # Real stock ordinary enemies in the pinned CastleDB omit props.isTrashMob.
        for identifier, group in (("Zombie", 0), ("Runner", 0), ("Archer", 1), ("Demon", 2)):
            with self.subTest(mob=identifier):
                enemy = typed(MOB, f51=40, f55=-1, f56=-1, f99=False, f108="enemy",
                              f129={"id": identifier, "group": group, "props": {}})
                self.assertEqual(execute(regs, ops, enemy, player)[0], 40)
        enemy = typed(MOB, f51=40, f55=-1, f56=-1, f99=False, f108="enemy",
                      f129={"id": "Zombie", "group": 0, "props": {}})
        for target, source, options in (
            (enemy, player, {"enabled": False}), (enemy, player, {"weapon": False}),
            (enemy, player, {"damage_type": 1}), (enemy, player, {"successful": False}),
            (enemy, None, {}), (enemy, enemy, {}), (typed(ENTITY), player, {}),
            (typed(BOSS), player, {}),
            (typed(MOB, f99=True), player, {}),
            (typed(MOB, f99=False, f108="player"), player, {}),
            (typed(MOB, f99=False, f108="enemy", f55=0, f56=1), player, {}),
        ):
            self.assertEqual(execute(regs, ops, target, source, **options)[0], 4)

    def test_hit_knockback_skips_wrong_classes_and_keeps_the_stock_call(self):
        regs, ops = emitted("hit_knockback.py", "install_hit_knockback_guard")
        player = typed(HERO, f108="player")
        mob = typed(MOB, f99=False, f108="enemy")
        self.assertEqual(execute(regs, ops, player, mob)[1], (0, 0))
        for source in (None, typed(ENTITY), typed(BOSS), typed(MOB, f99=True), typed(MOB, f99=False, f108="player")):
            self.assertEqual(execute(regs, ops, player, source)[1], (2.5, 4.0))
        self.assertEqual(execute(regs, ops, player, mob, enabled=False)[1], (2.5, 4.0))


if __name__ == "__main__":
    unittest.main()
