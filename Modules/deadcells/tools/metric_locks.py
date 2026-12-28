"""Emit fixed-value locks and their readback in the existing Boot.update route."""

from overlay_fields import (
    DECIMAL_SCALE, EDITABLE, FACTOR_LOCK_SHIFT, FACTOR_LOCKS,
    METRIC_OWNER_FIELDS, REQUEST_HEADER, RUN_LOCKS, SCROLL_ITEMS, SET_METRIC_LOCK,
)


class MetricLocks:
    def __init__(self, update):
        self.u = update
        self.targets = {name: update.new_global(3, f"metricLock.{name}") for name in (*RUN_LOCKS, *FACTOR_LOCKS)}
        self.owner = update.new_global(update.types["tool.Inventory"], "metricLockInventory")
        self.run = update.new_global(3, "metricLockRun")
        # Read and compare actual owner references at request time, using the
        # existing bridge sequence for an opaque, lease-scoped generation.
        owner_types = ("en.Hero", "tool.GameData", "tool.Inventory", "tool.ItemMetaManager", 3)
        self.owner_witness = [update.new_global(update.types[k] if isinstance(k, str) else k,
                                                   "metricOwner." + name)
                              for k, name in zip(owner_types, ("hero", "data", "inventory", "profile", "run"), strict=True)]
        self.owner_generation = update.new_global(3, "metricOwner.generation")

    def store(self, slot, value):
        self.u.emit("SetGlobal", **{"global": slot, "src": value})

    def finish(self, *jumps):
        for jump in jumps:
            self.u.jump_to(jump, len(self.u.instructions))

    def observe_owner(self, hero, data, inventory, profile, run, sequence):
        u = self.u
        actual = (hero, data, inventory, profile, run)
        generation = u.read_global(self.owner_generation, 3)
        types = ("en.Hero", "tool.GameData", "tool.Inventory", "tool.ItemMetaManager", 3)
        changed = [u.emit("JNotEq", a=generation, b=u.constant(0), offset=0)]
        # An initial zero generation is never an admitted owner.
        initial = u.emit("JAlways", offset=0)
        self.finish(*changed)
        changed = [initial]
        for slot, kind, value in zip(self.owner_witness, types, actual, strict=True):
            changed.append(u.emit("JNotEq", a=u.read_global(slot, kind), b=value, offset=0))
        same = u.emit("JAlways", offset=0)
        self.finish(*changed)
        for slot, value in zip(self.owner_witness, actual, strict=True):
            self.store(slot, value)
        self.store(self.owner_generation, sequence)
        u.emit("Mov", dst=generation, src=sequence)
        self.finish(same)
        return generation

    def retire_owner(self):
        u = self.u
        for slot, kind in zip(self.owner_witness[:4], ("en.Hero", "tool.GameData", "tool.Inventory", "tool.ItemMetaManager"), strict=True):
            empty = u.register(kind)
            u.emit("Null", dst=empty)
            self.store(slot, empty)
        zero = u.constant(0)
        self.store(self.owner_witness[4], zero)
        self.store(self.owner_generation, zero)

    @staticmethod
    def stock(name):
        return 1 if name == "cellsMultiplier" else DECIMAL_SCALE

    def clear(self, *, all_effects=False):
        u = self.u
        empty = u.register("tool.Inventory")
        u.emit("Null", dst=empty)
        self.store(self.owner, empty)
        zero = u.constant(0)
        for name in self.targets if all_effects else RUN_LOCKS:
            self.store(self.targets[name], zero)

    def actual(self, name, hero, inventory):
        u = self.u
        if name == "curseCounter":
            return u.get(hero, name)
        if name == "scrollFragments":
            return u.call(448, inventory, u.literal("QuarterUp"))
        return u.base_tier(inventory, u.literal(SCROLL_ITEMS[name]))

    def maintain(self, hero, data):
        # Never carry a fixed run value through a different inventory or run.
        # The fast path when disarmed does no inventory work.
        u = self.u
        owner = u.read_global(self.owner, "tool.Inventory")
        idle = u.emit("JNull", reg=owner, offset=0)
        stale = [u.emit("JNull", reg=hero, offset=0), u.emit("JNull", reg=data, offset=0)]
        stale.append(u.emit("JNotEq", a=owner, b=u.get(hero, "inventory"), offset=0))
        stale.append(u.emit("JNotEq", a=u.get(data, "curRunId"), b=u.read_global(self.run, 3), offset=0))
        stage = u.get(hero, "_level")
        loading = [u.emit("JNull", reg=stage, offset=0)]
        loading.append(u.emit("JNull", reg=u.get(stage, "map"), offset=0))
        zero = u.constant(0)
        for name in RUN_LOCKS:
            value = u.read_global(self.targets[name], 3)
            off = u.emit("JEq", a=value, b=zero, offset=0)
            u.emit("Decr", dst=value)
            same = u.emit("JEq", a=value, b=self.actual(name, hero, owner), offset=0)
            # Consume before calling the game. A throw or a contradicted
            # readback must leave the target disarmed on the next frame.
            self.store(self.targets[name], zero)
            if name == "curseCounter":
                u.change_curse(hero, value)
            else:
                u.set_scroll_count(hero, name, value)
            failed = u.emit("JNotEq", a=value, b=self.actual(name, hero, owner), offset=0)
            self.store_target(name, value)
            self.finish(off, same, failed)
        held = [u.emit("JNotEq", a=u.read_global(self.targets[name], 3), b=zero, offset=0) for name in RUN_LOCKS]
        self.finish(*stale)
        self.clear()
        self.finish(idle, *loading, *held)

    def before_edit(self, name):
        if name in RUN_LOCKS:
            slot = self.targets[name]
            previous = self.u.read_global(slot, 3)
            self.store(slot, self.u.constant(0))
            return previous

    def edited(self, name, value, hero, inventory, previous):
        u = self.u
        if name in RUN_LOCKS:
            off = u.emit("JEq", a=previous, b=u.constant(0), offset=0)
            failed = u.emit("JNotEq", a=value, b=self.actual(name, hero, inventory), offset=0)
            self.store_target(name, value)
            self.finish(off, failed)
        elif name in FACTOR_LOCKS:
            self.factor(name, value)

    def store_target(self, name, value):
        encoded = self.u.register(3)
        self.u.emit("Add", dst=encoded, a=value, b=self.u.constant(1))
        self.store(self.targets[name], encoded)

    def factor(self, name, value, preferences=None):
        u = self.u
        self.store(self.targets[name], u.constant(0))
        if preferences is not None:
            bit = FACTOR_LOCK_SHIFT + FACTOR_LOCKS.index(name)
            flag = u.register(3)
            u.emit("And", dst=flag, a=preferences, b=u.constant(1 << bit))
            pinned = u.emit("JNotEq", a=flag, b=u.constant(0), offset=0)
        neutral = u.emit("JEq", a=value, b=u.constant(self.stock(name)), offset=0)
        if preferences is not None:
            self.finish(pinned)
        self.store_target(name, value)
        self.finish(neutral)

    def command(self, operation, target, argument, length, run, hero, inventory, outcome, owner_word, owner_generation):
        u = self.u
        end = [u.emit("JNotEq", a=operation, b=u.constant(SET_METRIC_LOCK), offset=0)]
        for name, slot in self.targets.items():
            ordinal, field = EDITABLE[name]
            other = u.emit("JNotEq", a=target, b=u.constant(ordinal), offset=0)
            if name in RUN_LOCKS:
                # Every production run lock is scoped to the actual owner in its
                # preceding receipt, not just the game's current integer run.
                end.append(u.emit("JNotEq", a=length, b=u.constant(REQUEST_HEADER.size + 4), offset=0))
                end.append(u.emit("JNotEq", a=owner_word, b=owner_generation, offset=0))
            else:
                end.append(u.emit("JNotEq", a=length, b=u.constant(REQUEST_HEADER.size), offset=0))
            value = u.register(3)
            u.emit("Sub", dst=value, a=argument, b=u.constant(1))
            release = u.emit("JEq", a=argument, b=u.constant(0), offset=0)
            scale = DECIMAL_SCALE if field.kind == "number" else 1
            end.append(u.emit("JSLt", a=value, b=u.constant(int(field.minimum * scale)), offset=0))
            end.append(u.emit("JSGt", a=value, b=u.constant(int(field.maximum * scale)), offset=0))
            if name in RUN_LOCKS:
                # A stale click must never write a previous reading back.
                end.append(u.emit("JNotEq", a=value, b=self.actual(name, hero, inventory), offset=0))
                self.store(self.owner, inventory)
                self.store(self.run, run)
                self.finish(release)
            else:
                enabled = u.emit("JAlways", offset=0)
                self.finish(release)
                u.emit("Mov", dst=value, src=u.constant(self.stock(name)))
                self.finish(enabled)
                u.apply_field(name, value, hero, None, None, None, None)
            self.store(slot, argument)
            u.emit("Mov", dst=outcome, src=u.literal("ok"))
            end.append(u.emit("JAlways", offset=0))
            self.finish(other)
        self.finish(*end)

    def receipt(self):
        u = self.u
        text, comma = u.literal("L"), u.literal(",")
        for slot in self.targets.values():
            text = u.call(20, u.call(20, text, comma), u.as_string(u.read_global(slot, 3)))
        return text
