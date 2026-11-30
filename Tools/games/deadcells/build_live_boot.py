#!/usr/bin/env python3
"""Build the game-specific live asset recipe with the optional Crashlink tooling."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import struct
import sys
from difflib import SequenceMatcher
from pathlib import Path

from crashlink import Bytecode
from crashlink.core import Obj, Opcode, Reg, opcodes, tIndex

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.deadcells.live_fields import (  # noqa: E402
    DECIMAL_SCALE, DISABLE_EFFECTS, EDITABLE, FIELDS, REQUEST_HEADER, SESSION_PLACEHOLDER, SPAWN_EQUIPMENT,
)


class LiveUpdate:
    def __init__(self, code: Bytecode) -> None:
        self.code = code
        self.function = code.fn(6130)  # Boot.update
        self.types = {
            item.definition.name.resolve(code): index
            for index, item in enumerate(code.types) if isinstance(item.definition, Obj)
        }
        self.instructions = []
        self.return_jumps = []
        self.code.global_types.append(tIndex(3))
        self.last_sequence = len(self.code.global_types) - 1
        self.code.global_types.append(tIndex(7))
        self.health_lock = len(self.code.global_types) - 1
        self.code.global_types.append(tIndex(3))
        self.speed_percent = len(self.code.global_types) - 1

    @staticmethod
    def encode(instruction, operands):
        payload = {}
        for key, kind in opcodes[instruction].items():
            value = Opcode.TYPE_MAP[kind]()
            value.value = operands[key]
            payload[key] = value
        return Opcode(instruction, payload)

    def emit(self, instruction, **operands):
        self.instructions.append(self.encode(instruction, operands))
        return len(self.instructions) - 1

    def jump_to(self, jump, target):
        self.instructions[jump].df["offset"].value = target - jump - 1

    def skip(self, instruction, **operands):
        self.return_jumps.append(self.emit(instruction, **operands, offset=0))

    def register(self, kind):
        register = len(self.function.regs)
        self.function.regs.append(tIndex(self.types[kind] if isinstance(kind, str) else kind))
        return register

    def call(self, function, *arguments):
        signature = self.code.fn(function).resolve_fun(self.code)
        destination = self.register(signature.ret.value)
        assert len(signature.args) == len(arguments)
        if len(arguments) > 4:
            self.emit("CallN", dst=destination, fun=function, args=[Reg(value) for value in arguments])
        else:
            self.emit(f"Call{len(arguments)}", dst=destination, fun=function, **{
                f"arg{index}": value for index, value in enumerate(arguments)
            })
        return destination

    def none(self, function, argument):
        register = self.register(self.code.fn(function).resolve_fun(self.code).args[argument].value)
        self.emit("Null", dst=register)
        return register

    def constant(self, value):
        destination = self.register(3)
        self.emit("Int", dst=destination, ptr=self.code.add_i32(value).value)
        return destination

    def literal(self, value):
        raw = self.register(14)
        text = self.register("String")
        self.emit("String", dst=raw, ptr=self.code.add_string(value).value)
        self.emit("New", dst=text)
        self.emit("SetField", obj=text, field=0, src=raw)
        self.emit("SetField", obj=text, field=1, src=self.constant(len(value)))
        return text

    def field(self, parent, name):
        owner = self.function.regs[parent].resolve(self.code).definition
        (field,) = (i for i, item in enumerate(owner.resolve_fields(self.code)) if item.name.resolve(self.code) == name)
        return field, owner.resolve_fields(self.code)[field].type.value

    def get(self, parent, name):
        field, kind = self.field(parent, name)
        result = self.register(kind)
        self.emit("Field", dst=result, obj=parent, field=field)
        return result

    def as_string(self, value):
        boxed = self.register(9)
        self.emit("ToDyn", dst=boxed, src=value)
        return self.call(5883, boxed)  # Std.string

    def read_global(self, index, kind):
        target = self.register(kind)
        self.emit("GetGlobal", **{"dst": target, "global": index})
        return target

    def boolean_from(self, value):
        boolean = self.register(7)
        self.emit("Bool", dst=boolean, value=True)
        enabled = self.emit("JNotEq", a=value, b=self.constant(0), offset=0)
        self.emit("Bool", dst=boolean, value=False)
        self.jump_to(enabled, len(self.instructions))
        return boolean

    def keep_hero_healed(self, hero):
        off = self.emit("JFalse", cond=self.read_global(self.health_lock, 7), offset=0)
        life, maximum = self.get(hero, "life"), self.get(hero, "maxLife")
        dead = self.emit("JSGte", a=self.constant(0), b=life, offset=0)
        full = self.emit("JSGte", a=life, b=maximum, offset=0)
        self.call(1991, hero, maximum, self.constant(0))
        for jump in (off, dead, full):
            self.jump_to(jump, len(self.instructions))

    def decimal(self, value):
        numerator, denominator, result = self.register(6), self.register(6), self.register(6)
        self.emit("ToSFloat", dst=numerator, src=value)
        self.emit("ToSFloat", dst=denominator, src=self.constant(DECIMAL_SCALE))
        self.emit("SDiv", dst=result, a=numerator, b=denominator)
        return result

    def speed_multiplier(self):
        raw = self.read_global(self.speed_percent, 3)
        chosen = self.emit("JNotEq", a=raw, b=self.constant(0), offset=0)
        self.emit("Mov", dst=raw, src=self.constant(DECIMAL_SCALE))
        self.jump_to(chosen, len(self.instructions))
        return self.decimal(raw)

    def spawn(self, hero, packet, length, operation, level):
        observed = self.literal("-")
        observed_level = self.constant(0)
        header = self.constant(REQUEST_HEADER.size)
        jumps = [self.emit("JNotEq", a=operation, b=self.constant(SPAWN_EQUIPMENT), offset=0),
                 self.emit("JSGte", a=header, b=length, offset=0)]
        stage = self.get(hero, "_level")
        jumps.append(self.emit("JNull", reg=stage, offset=0))
        text_length = self.register(3)
        self.emit("Sub", dst=text_length, a=length, b=header)
        identifier = self.call(316, packet, header, text_length, self.none(316, 3))  # Bytes.getString
        item = self.call(552, identifier, self.none(552, 1))  # InventItem.fromItem
        jumps.append(self.emit("JNull", reg=item, offset=0))
        self.call(474, item, level)

        drop = self.register("en.inter.ItemDrop")
        self.emit("New", dst=drop)
        is_new = self.register(7)
        self.emit("Bool", dst=is_new, value=False)
        self.call(10015, drop, stage, self.get(hero, "cx"), self.get(hero, "cy"), item,
                  is_new, self.none(10015, 6))
        self.call(9982, drop)  # ItemDrop.init sets up the entity for the level update.
        self.call(9999, drop)  # ItemDrop.onDropAsLoot
        created = self.get(drop, "item")
        self.emit("Mov", dst=observed, src=self.call(531, created))  # InventItem.getItemKind
        self.emit("Mov", dst=observed_level, src=self.call(472, created))  # InventItem.getRawItemLevel
        for jump in jumps:
            self.jump_to(jump, len(self.instructions))
        return observed, observed_level

    def change_curse(self, hero, value):
        current = self.get(hero, "curseCounter")
        unchanged = self.emit("JEq", a=current, b=value, offset=0)
        decrease = self.emit("JSLt", a=value, b=current, offset=0)
        added = self.register(3)
        self.emit("Sub", dst=added, a=value, b=current)
        hide_popup = self.register(7)
        self.emit("Bool", dst=hide_popup, value=True)
        popup_ref = self.register(self.code.fn(2029).resolve_fun(self.code).args[3].value)
        self.emit("Ref", dst=popup_ref, src=hide_popup)
        self.call(2029, hero, added, self.none(2029, 2), popup_ref, self.none(2029, 4))  # Hero.curse
        increased = self.emit("JAlways", offset=0)
        self.jump_to(decrease, len(self.instructions))
        removed = self.register(3)
        self.emit("Sub", dst=removed, a=current, b=value)
        self.call(2028, hero, removed)  # Hero.reduceCurse
        for jump in (unchanged, increased):
            self.jump_to(jump, len(self.instructions))

    def apply_field(self, name, value, hero, data, has_infection):
        if name in ("money", "cells", "debt"):
            method = {"money": 1976, "cells": 1982, "debt": 1979}[name]
            current = self.get(hero if name == "cells" else data, name)
            delta = self.register(3)
            self.emit("Sub", dst=delta, a=value, b=current)
            position = self.register(self.code.fn(method).resolve_fun(self.code).args[2].value)
            self.emit("Null", dst=position)
            self.call(method, hero, delta, position)
        elif name == "life":
            self.call(1991, hero, value, self.constant(0))  # setLifeAndRally
        elif name == "curseCounter":
            self.change_curse(hero, value)
        elif name == "heroInfection":
            disabled = self.emit("JFalse", cond=has_infection, offset=0)
            self.call(1944, hero, self.decimal(value), self.none(1944, 2))  # Hero.setInfection
            self.jump_to(disabled, len(self.instructions))
        elif name in ("healings", "brutalityTier", "tacticTier", "survivalTier"):
            self.emit("SetField", obj=data, field=self.field(data, name)[0], src=value)
            if name != "healings":
                self.call(1961, hero)  # Recompute tiers with the equipment's bonuses.
        elif name == "stopGameTime":
            self.emit("SetField", obj=data, field=self.field(data, name)[0], src=self.boolean_from(value))
        elif name == "lifeLock":
            self.emit("SetGlobal", **{"global": self.health_lock, "src": self.boolean_from(value)})
        elif name == "gameSpeed":
            self.emit("SetGlobal", **{"global": self.speed_percent, "src": value})
        else:
            raise ValueError(f"No Dead Cells live action for {name}")

    def disable_effects(self, operation, data):
        other_action = self.emit("JNotEq", a=operation, b=self.constant(DISABLE_EFFECTS), offset=0)
        off = self.boolean_from(self.constant(0))
        self.emit("SetGlobal", **{"global": self.health_lock, "src": off})
        self.emit("SetGlobal", **{"global": self.speed_percent, "src": self.constant(DECIMAL_SCALE)})
        self.emit("SetField", obj=data, field=self.field(data, "stopGameTime")[0], src=off)
        self.jump_to(other_action, len(self.instructions))

    def install(self):
        multiplier = self.speed_multiplier()
        speed_op = self.function.ops[68]
        if speed_op.op != "ToSFloat" or speed_op.df["dst"].value != 22 or speed_op.df["src"].value != 15:
            raise ValueError("The supported game frame multiplier was not found.")
        self.function.ops[68] = self.encode("Mov", {"dst": 22, "src": multiplier})

        game = self.get(self.read_global(429, "pr.$Game"), "ME")
        self.skip("JNull", reg=game)
        hero = self.get(game, "hero")
        self.skip("JNull", reg=hero)
        data = self.get(game, "data")
        self.skip("JNull", reg=data)
        self.keep_hero_healed(hero)

        request = self.literal(SESSION_PLACEHOLDER + "/request")
        self.skip("JFalse", cond=self.call(6411, request))  # FileSystem.exists

        packet = self.call(8336, request)  # File.getBytes
        length = self.get(packet, "length")
        self.skip("JSLt", a=length, b=self.constant(REQUEST_HEADER.size))
        sequence, operation, argument, expected_run = (
            self.call(313, packet, self.constant(offset)) for offset in range(0, REQUEST_HEADER.size, 4)
        )
        previous = self.read_global(self.last_sequence, 3)
        self.skip("JSGte", a=previous, b=sequence)
        self.emit("SetGlobal", **{"global": self.last_sequence, "src": sequence})
        has_infection = self.call(233, self.get(game, "user"))  # User.br_hasInfection
        run = self.get(data, "curRunId")
        same_run = self.emit("JEq", a=run, b=expected_run, offset=0)
        self.emit("Mov", dst=operation, src=self.constant(0))
        self.jump_to(same_run, len(self.instructions))

        for name, (ordinal, _) in EDITABLE.items():
            next_action = self.emit("JNotEq", a=operation, b=self.constant(ordinal), offset=0)
            self.apply_field(name, argument, hero, data, has_infection)
            self.jump_to(next_action, len(self.instructions))

        self.disable_effects(operation, data)
        spawned, spawned_level = self.spawn(hero, packet, length, operation, argument)

        separator = self.literal(" ")
        text = self.call(20, self.call(20, self.as_string(sequence), separator), self.as_string(run))
        for field in FIELDS:
            if field.name == "heroInfection":
                observed = self.literal("-")
                disabled = self.emit("JFalse", cond=has_infection, offset=0)
                self.emit("Mov", dst=observed, src=self.as_string(self.get(data, field.name)))
                self.jump_to(disabled, len(self.instructions))
            elif field.name == "lifeLock":
                observed = self.as_string(self.read_global(self.health_lock, 7))
            elif field.name == "gameSpeed":
                observed = self.as_string(self.speed_multiplier())
            else:
                owner = hero if field.name in ("cells", "life", "maxLife", "curseCounter") else data
                observed = self.as_string(self.get(owner, field.name))
            text = self.call(20, self.call(20, text, separator), observed)
        text = self.call(20, self.call(20, text, separator), spawned)
        text = self.call(20, self.call(20, text, separator), self.as_string(spawned_level))
        self.call(34723, self.literal(SESSION_PLACEHOLDER + "/response"), text)

        function = self.function
        for jump in self.return_jumps:
            self.jump_to(jump, len(self.instructions))
        function.ops[:0] = self.instructions
        function.debuginfo.value[:0] = [function.debuginfo.value[0]] * len(self.instructions)
        function.nops.value = len(function.ops)
        function.nregs.value = len(function.regs)


def recipe(source: bytes) -> list[list]:
    code = Bytecode.from_bytes(source)
    if code.serialise() != source:
        raise ValueError("The installed gameplay asset cannot be reconstructed exactly.")
    base = code.section_offsets.copy()
    function_index = code.functions.index(code.fn(6130))
    update = LiveUpdate(code)
    update.install()
    changed = code.serialise()
    del update, code
    parsed = Bytecode.from_bytes(changed).section_offsets
    function_key = f"function {function_index}"
    spans = [(key, next_key) for key, next_key in (
        ("nints", "nfloats"), ("nstrings", "ntypes"), ("nglobals", "nnatives"),
        ("ints", "floats"), ("globals", "natives"),
        (function_key, f"function {function_index + 1}"),
    )]
    replacements = []
    for first, last in spans:
        start, end = (base[key] for key in (first, last))
        new_start, new_end = (parsed[key] for key in (first, last))
        old_span, new_span = source[start:end], changed[new_start:new_end]
        if new_span.startswith(old_span):
            if new_span != old_span:
                replacements.append((end, end, new_span[len(old_span):]))
            continue
        for tag, i, j, p, q in SequenceMatcher(None, old_span, new_span, autojunk=False).get_opcodes():
            if tag != "equal":
                replacements.append((start + i, start + j, new_span[p:q]))

    # The string table appends both the UTF-8 constants and their encoded lengths.
    sections = list(base)
    following = sections[sections.index("strings") + 1]
    start, end = (base[key] for key in ("strings", following))
    new_start, new_end = (parsed[key] for key in ("strings", following))
    old_strings_size, = struct.unpack_from("<I", source, start)
    new_strings_size, = struct.unpack_from("<I", changed, new_start)
    old_blob_end, new_blob_end = start + 4 + old_strings_size, new_start + 4 + new_strings_size
    new_length_offset = new_blob_end + end - old_blob_end
    replacements.extend((
        (start, start + 4, changed[new_start:new_start + 4]),
        (old_blob_end, old_blob_end, changed[new_start + 4 + old_strings_size:new_blob_end]),
        (end, end, changed[new_length_offset:new_end]),
    ))

    replacements.sort()
    result, cursor = bytearray(), 0
    for start, end, content in replacements:
        result.extend(source[cursor:start] + content)
        cursor = end
    result.extend(source[cursor:])
    if result != changed:
        raise ValueError("The live patch does not reproduce the generated asset.")
    return [[start, end, base64.b64encode(content).decode()] for start, end, content in replacements]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("gameplay_asset", type=Path)
    args = parser.parse_args()
    raw = args.gameplay_asset.read_bytes()
    module = ROOT / "Backend" / "games" / "deadcells"
    build = json.loads((module / "module.json").read_text())["supportedBuild"]
    fingerprint = hashlib.sha256(args.gameplay_asset.with_name("deadcells").read_bytes()).hexdigest()
    if fingerprint != build["originalExecutableSHA256"]:
        raise ValueError("Use the installed Dead Cells build declared by the module.")
    target = module / "live_boot_patch.json"
    target.write_text(json.dumps({"sourceSHA256": hashlib.sha256(raw).hexdigest(), "patches": recipe(raw)}, indent=2) + "\n")


if __name__ == "__main__":
    main()
