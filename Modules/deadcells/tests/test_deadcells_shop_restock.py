"""Exercise the emitted restock branch with the pinned game's stock/booth contract."""

from pathlib import Path
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from shop_restock import area_shop, restock_shop  # noqa: E402


class Program:
    def __init__(self):
        self.instructions = []
        self.registers = 0
        self.code = SimpleNamespace(
            fn=lambda _: SimpleNamespace(resolve_fun=lambda _: SimpleNamespace(args=(None, SimpleNamespace(value=42))))
        )

    def emit(self, operation, **values):
        self.instructions.append((operation, values))
        return len(self.instructions) - 1

    def register(self, _):
        self.registers += 1
        return self.registers

    def result(self, operation, **values):
        destination = self.register(None)
        self.emit(operation, dst=destination, **values)
        return destination

    def constant(self, value):
        return self.result("Constant", value=value)

    literal = constant

    def read_global(self, index, kind):
        assert index == 5176 and kind == "en.inter.$ShopReroll"
        return self.constant("shop-class")

    def as_string(self, register):
        return self.result("String", src=register)

    def get(self, owner, name):
        return self.result("Field", owner=owner, name=name)

    def call(self, function, *arguments):
        return self.result("Native", function=function, arguments=arguments)

    def jump_to(self, source, target):
        self.instructions[source][1]["offset"] = target - source - 1

    def run(self, registers, native_call):
        pc = 0
        while pc < len(self.instructions):
            operation, op = self.instructions[pc]
            destination = op.get("dst")
            jump = False
            if operation == "Constant":
                registers[destination] = op["value"]
            elif operation == "String":
                registers[destination] = str(registers[op["src"]])
            elif operation == "Null":
                registers[destination] = None
            elif operation == "New":
                registers[destination] = object()
            elif operation in ("Mov", "ToVirtual", "SafeCast", "UnsafeCast"):
                registers[destination] = registers[op["src"]]
            elif operation == "Incr":
                registers[destination] += 1
            elif operation == "GetArray":
                registers[destination] = registers[op["array"]][registers[op["index"]]]
            elif operation == "Field":
                owner = registers[op["owner"]]
                if isinstance(owner, list):
                    registers[destination] = len(owner) if op["name"] == "length" else owner
                else:
                    registers[destination] = native_call.objects[owner][op["name"]]
            elif operation == "Native":
                registers[destination] = native_call(op["function"], *[registers[arg] for arg in op["arguments"]])
            elif operation in ("Add", "Sub", "Mul", "JEq", "JNotEq", "JSGte"):
                left, right = registers[op["a"]], registers[op["b"]]
                if operation == "Add":
                    registers[destination] = left + right
                elif operation == "Sub":
                    registers[destination] = left - right
                elif operation == "Mul":
                    registers[destination] = left * right
                elif operation == "JEq":
                    jump = left == right
                elif operation == "JNotEq":
                    jump = left != right
                else:
                    jump = left >= right
            elif operation in ("JNull", "JNotNull"):
                jump = (registers[op["reg"]] is None) == (operation == "JNull")
            elif operation in ("JTrue", "JFalse"):
                jump = bool(registers[op["cond"]]) == (operation == "JTrue")
            elif operation == "JAlways":
                jump = True
            else:
                assert operation == "Label", operation
            pc += 1 + (op["offset"] if jump else 0)


class ShopFixture:
    def __init__(self):
        self.objects = {}
        self.shop, self.hero, self.stage, self.map = (object() for _ in range(4))
        self.room, self.other_room, self.merchant, self.booth_types = (object() for _ in range(4))
        self.queue, self.booths, self.new_booths = [], [], []
        self.objects[self.shop] = dict(cx=20, cy=9, boothX=10, remainUses=0, cat="weapon")
        self.devices = [self.shop]
        self.objects["shop-class"] = {"__clid": 811}
        self.objects["cd"] = dict(fastCheck={})
        self.objects[self.shop].update(initDone=True, destroyed=False, _level=self.stage, cd="cd")
        self.objects[self.hero] = dict(cx=19, cy=9, focused=None, life=10)
        self.objects[self.room] = dict(merchant=self.merchant)
        self.objects[self.stage] = dict(entitiesByClass=self.booth_types, map=self.map)
        self.objects[self.merchant] = dict(isMimic=False, items=self.queue)
        self.fail_registration = False
        self.fail_readback = False

    def booth(self, x, y, item, price, *, destroyed=False):
        booth = object()
        self.booths.append(booth)
        self.objects[booth] = dict(destroyed=destroyed, cx=x, cy=y, item=item, price=price, initDone=True)
        return booth

    def reserve(self, category, price):
        row, item = object(), object()
        self.objects[row] = dict(cat=category, p=price, i=item)
        self.queue.append(row)
        return row, item

    def __call__(self, function, *args):
        if function == 3179:
            assert args[0] is self.map
            return self.room if args[2] == 9 and 10 <= args[1] <= 20 else self.other_room
        if function == 339:
            if args == (self.booth_types, 811):
                return self.devices
            assert args == (self.booth_types, 65409)
            return self.booths
        if function == 340:
            return args[1] in args[0]
        if function == 21433:
            return self.objects[args[0]]["cat"] == self.objects[args[1]]["cat"]
        if function == 57:
            assert args[0] is self.queue and args[2] == 1
            return [self.queue.pop(args[1])]
        if function == 9544:
            booth, stage, x, y, item, price = args
            assert stage is self.stage
            assert price > 0
            assert all(self.objects[row]["i"] is not item for row in self.queue)
            self.objects[booth] = dict(destroyed=False, cx=x, cy=y, item=item, price=price, initDone=False)
            if not self.fail_registration:
                self.booths.append(booth)
            self.new_booths.append(booth)
            return None
        if function == 783:
            self.objects[args[0]]["initDone"] = True
            if self.fail_readback:
                self.objects[args[0]]["price"] = 0
            return None
        raise AssertionError(function)


def execute(fixture, *, focus=True):
    program = Program()
    shop, hero, stage, map_data, status, detail = (program.register(None) for _ in range(6))
    restock_shop(program, shop, hero, stage, map_data, status, detail)
    registers = {
        shop: fixture.shop if focus else None,
        hero: fixture.hero,
        stage: fixture.stage,
        map_data: fixture.map,
        detail: "-",
    }
    program.run(registers, fixture)
    return registers[status], registers[detail]


def verified_restock():
    fixture = ShopFixture()
    original_item = object()
    original = fixture.booth(10, 9, original_item, 749)
    fixture.booth(13, 9, None, 83, destroyed=True)
    remote = fixture.booth(16, 10, object(), 699)
    invalid, _ = fixture.reserve("skill", 140)
    first, item_one = fixture.reserve("weapon", 527)
    free, _ = fixture.reserve("weapon", 0)
    second, item_two = fixture.reserve("weapon", 621)
    assert execute(fixture) == ("ok", "2")
    assert fixture.queue == [invalid, free]
    assert [
        (fixture.objects[booth]["cx"], fixture.objects[booth]["item"], fixture.objects[booth]["price"])
        for booth in fixture.new_booths
    ] == [(13, item_one, 527), (16, item_two, 621)]
    assert fixture.objects[original]["item"] is original_item
    assert fixture.objects[original]["price"] == 749
    assert fixture.objects[remote]["price"] == 699
    assert fixture.objects[fixture.shop]["remainUses"] == 0
    assert execute(fixture) == ("shop_restock_unavailable", "-")
    assert fixture.queue == [invalid, free]


def refusal_and_uncertainty():
    fixture = ShopFixture()
    untouched, _ = fixture.reserve("weapon", 502)
    assert execute(fixture, focus=False) == ("shop_restock_unavailable", "-")
    fixture.objects[fixture.merchant]["isMimic"] = True
    assert execute(fixture) == ("shop_restock_unavailable", "-")
    assert fixture.queue == [untouched]
    assert not fixture.new_booths

    one_left = ShopFixture()
    one_left.reserve("weapon", 501)
    one_left.objects[one_left.hero]["cy"] = 51  # another room
    assert execute(one_left) == ("ok", "1")
    assert not one_left.queue and len(one_left.new_booths) == 1

    # Missing level registration and incorrect paid-price readback are not success.
    for failure in ("fail_registration", "fail_readback"):
        failed = ShopFixture()
        _, item = failed.reserve("weapon", 500)
        setattr(failed, failure, True)
        assert execute(failed) == ("outcome_unknown", "-")
        assert not failed.queue
        assert len(failed.new_booths) == 1
        assert failed.objects[failed.new_booths[0]]["item"] is item


def verify_area_selection():
    fixture = ShopFixture()
    fixture.reserve("weapon", 501)
    fixture.objects[fixture.shop]["remainUses"] = 2
    fixture.objects[fixture.hero].update(cx=11, cy=100)
    nearer = object()
    fixture.devices.append(nearer)
    fixture.objects[nearer] = {**fixture.objects[fixture.shop], "cx": 12}

    def pick(reroll=True):
        program = Program()
        shop = area_shop(program, program.constant(fixture.hero), program.constant(fixture.stage),
                         program.constant(False), reroll=reroll)
        registers = {}
        program.run(registers, fixture)
        return registers[shop]

    assert pick() is nearer
    # Another category's reserve is not usable by this device. The stock
    # reroll destroys the room's existing booths before checking its queue.
    fixture.objects[nearer]["cat"] = "skill"
    assert pick() is fixture.shop
    fixture.objects[fixture.hero]["focused"] = nearer
    assert pick() is fixture.shop
    fixture.objects[fixture.shop]["cat"] = "skill"
    assert pick() is None
    fixture.objects[fixture.shop]["cat"] = fixture.objects[nearer]["cat"] = "weapon"
    fixture.objects[fixture.hero]["focused"] = fixture.shop
    assert pick() is fixture.shop
    fixture.objects[fixture.shop]["_level"] = object()
    assert pick() is nearer
    fixture.objects[nearer]["remainUses"] = 0
    assert pick() is None
    assert pick(reroll=False) is nearer
    fixture.objects[nearer]["destroyed"] = True
    assert pick(reroll=False) is None


if __name__ == "__main__":
    verify_area_selection()
    verified_restock()
    refusal_and_uncertainty()
    print("deadcells_shop_restock_ok")
