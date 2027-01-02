#!/usr/bin/env python3
"""Build explicitly selected Dead Cells Direct overlay outputs."""

from __future__ import annotations

import argparse
import base64
from dataclasses import dataclass
import hashlib
import json
import struct
import sys
from difflib import SequenceMatcher
from pathlib import Path
from typing import Any

from hl_bytecode import (
    Bytecode,
    HBYTES,
    Obj,
    Opcode,
    Reg,
    TYPE_KIND_NAMES,
    Virtual,
    opcodes,
    tIndex,
)

RECEIPT_SEPARATOR = "\x1f"

from air_jump import observe_extra_jumps, patch_air_jump
from ammunition_observation import observe_ammunition
from ammo_consume import install_ammo_guards
from blueprint_drop import install_blueprint_drop
from equipment_drop import install_equipment_drop
from food_drop import install_food_drop
from extra_gem_drop import install_extra_gem_drop
from rapid_fire import install_rapid_fire
from enemy_cell_drops import install_enemy_cell_drops
from cell_investments import CELL_INVESTMENT_FUNCTIONS, install_cell_investment_guards
from equipment_legendary import emit_legendary_conversion
from equipment_quality import GET_UPGRADE_LEVEL, MAX_ORDINARY_QUALITY, QUALITY_UP_AFFIX, emit_quality_change
from free_movement import install_free_movement
from free_shop_purchases import SHOP_PURCHASE_FUNCTIONS, install_free_shop_purchases
from hit_knockback import HERO_ON_DAMAGE, install_hit_knockback_guard
from life_lock import install_life_lock_guard
from metric_locks import MetricLocks
from malaise_effect import HERO_ADD_INFECTION, install_malaise_guard
from no_skill_cooldown import HERO_ON_ACTIVE_SKILL, install_no_skill_cooldown
from player_damage import install_player_damage
from reveal_hidden import install_reveal_hidden
from shop_restock import area_shop, restock_shop
from live_appearance import appearance
from traversal import activate_teleporters, install_door_conditions, move_to_exit

ROOT = Path(__file__).resolve().parents[3]

from overlay_fields import (  # noqa: E402
    ACTIVATE_TELEPORTERS, ADD_AFFIX, ADD_MUTATION, ADD_SCROLL, APPLY_PREFERENCES, CLEAR_ROOM, DECIMAL_SCALE, DISABLE_EFFECTS, DLC_IDS, EDITABLE,
    EQUIPMENT_SLOTS, SET_AMMO, FIELDS, REFILL_FLASKS, REFRESH_SHOP, REMOVE_AFFIX, REMOVE_MUTATION, REQUEST_HEADER, RESET_MUTATIONS,
    RESTOCK_SHOP, REVEAL_MAP, SCROLL_ITEMS, SESSION_PLACEHOLDER, SPAWN_ENEMY, SPAWN_EQUIPMENT, IMMUNE_MALAISE, TAKE_EXIT,
    GEAR_LEVEL_MAX, GEAR_LEVEL_MIN, GRANT_RUNE, PERMANENT_RUNES, RUNE_STATUS_KEYS, SET_GEAR_LEVEL,
    SET_GEAR_QUALITY, REFORGE_AFFIXES, HEAD, OUTFIT, FORGE_TIERS, PROFILE_EDITS, SET_AREA_KILLS, PREFERENCE_FLAGS, MAKE_LEGENDARY,
    PREFERENCE_MULTIPLIERS, PREFERENCE_MULTIPLIER_BITS, PREFERENCE_MULTIPLIER_MASK, FACTOR_LOCKS, FACTOR_LOCK_SHIFT, METRIC_OWNER_FIELDS, RUN_LOCKS, SET_METRIC_LOCK,
    BLUEPRINT_CHANCE_SHIFT, DROP_CHANCE_MASK, DROP_CHANCE_BITS, LOOT_CHANCES, DROP_CHANCES, CELL_DROP_BONUS_SHIFT, CELL_DROP_MULTIPLIER_MAX,
)


from collector_progress import observe_collector  # noqa: E402
from discover_blueprint import discover_blueprint  # noqa: E402
from profile_edits import edit_profile  # noqa: E402


HERO_CAN_RECEIVE_ATTACK = 2041
INVISIBILITY_AFFECT = 48
# The pinned game's native sources use value 0. Invisibility stacks by value;
# use our own reversible entry, with no native damage-bonus affect.
OVERLAY_INVISIBILITY_VALUE = 131073
INVISIBILITY_REVEAL_COOLDOWN = 220200960

HEAL_FLASK_ON_END = 34985
FORGE_REFORGE = 14928

# Direct Route C C <-> HL globals-block bridge ABI (pinned to native/DirectOverlayABI.h).
DIRECT_OVERLAY_ABI_VERSION = 1
DC_RESP_NONE = 0
DC_RESP_READY = 1
DC_RESP_WAITING = 2
DC_RESP_MALFORMED = 3
# Fixed relative offsets from stock_nglobals: (name, hl_type_or_name, owner)
DIRECT_BRIDGE_GLOBALS: tuple[tuple[str, int | str, str], ...] = (
    ("requestSequence", 3, "c"),
    ("requestBytes", 14, "c"),
    ("requestLength", 3, "c"),
    ("startedSequence", 3, "hl"),
    ("responseSequence", 3, "hl"),
    ("responseStatus", 3, "hl"),
    ("responseText", "String", "hl"),
    ("frameCount", 3, "hl"),
)
FILE_IO_FINDEXES = frozenset({6411, 8336, 34723})  # FileSystem.exists, File.getBytes, File.saveContent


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
        self.global_names: dict[int, str] = {}
        self.req_seq = self.new_global(3, "requestSequence")
        self.req_bytes = self.new_global(14, "requestBytes")
        self.req_len = self.new_global(3, "requestLength")
        self.started_seq = self.new_global(3, "startedSequence")
        self.resp_seq = self.new_global(3, "responseSequence")
        self.resp_status = self.new_global(3, "responseStatus")
        self.resp_text = self.new_global(self.types["String"], "responseText")
        self.frame_count = self.new_global(3, "frameCount")
        self.appearance_sprite = self.new_global(self.types["libs.heaps.slib.HSprite"], "appearanceSprite")
        self.appearance_outfit = self.new_global(self.types["String"], "appearanceOutfit")
        self.appearance_head = self.new_global(self.types["String"], "appearanceHead")
        self.appearance_scene = self.new_global(3, "appearanceScene")
        self.appearance_generation = self.new_global(3, "appearanceGeneration")
        self.last_profile = self.new_global(self.types["tool.ItemMetaManager"], "lastProfile")
        self.profile_generation = self.new_global(3, "profileGeneration")
        self.health_lock = self.new_global(7, "lifeLock")
        self.no_malaise = self.new_global(7, "noMalaise")
        self.unlimited_jumps = self.new_global(7, "unlimitedJumps")
        self.jump_limit = self.new_global(3, "jumpLimit")
        self.jump_run = self.new_global(3, "jumpRun")
        self.free_movement = self.new_global(7, "freeMovement")
        self.ignore_door_conditions = self.new_global(7, "ignoreDoorConditions")
        self.multiplier_slots = {name: self.new_global(3, f"multiplier.{name}") for name in PREFERENCE_MULTIPLIERS}
        self.invincible = self.new_global(7, "invincible")
        self.no_skill_cooldown = self.new_global(7, "noSkillCooldowns")
        self.no_knockback = self.new_global(7, "noKnockback")
        self.one_hit_kills = self.new_global(7, "oneHitKills")
        self.unlimited_flasks = self.new_global(7, "unlimitedFlasks")
        self.invisible = self.new_global(7, "invisible")
        self.rapid_fire = self.new_global(7, "rapidFire")
        self.infinite_ammo = self.new_global(7, "infiniteAmmo")
        self.free_cell_investments = self.new_global(7, "infiniteCells")
        self.collector_completion = self.new_global(self.types["tool.ItemProgress"], "collectorCompletion")
        self.free_shop_purchases = self.new_global(7, "infiniteGold")
        self.waived_shop_booth = self.new_global(self.types["en.inter.ShopBooth"], "waivedShopBooth")
        self.drop_chances = {name: self.new_global(3, f"dropChance.{name}") for name in DROP_CHANCES}
        self.enemy_cell_bonus = self.new_global(3, "enemyCellBonus")
        self.reveal_hidden = self.new_global(7, "revealHidden")
        self.reveal_tag = self.new_global(13, "revealTag")
        self.feature_flags = {
            "revealHidden": self.reveal_hidden,
            "lifeLock": self.health_lock, "unlimitedJumps": self.unlimited_jumps, "freeMovement": self.free_movement,
            "ignoreDoorConditions": self.ignore_door_conditions,
            "invincible": self.invincible, "unlimitedFlasks": self.unlimited_flasks,
            "invisible": self.invisible, "rapidFire": self.rapid_fire, "infiniteCells": self.free_cell_investments,
            "infiniteAmmo": self.infinite_ammo, "infiniteGold": self.free_shop_purchases,
            "noSkillCooldowns": self.no_skill_cooldown, "noKnockback": self.no_knockback,
            "noMalaise": self.no_malaise, "oneHitKills": self.one_hit_kills,
        }
        self.equipment = [
            (
                self.new_global(self.types["tool.InventItem"], f"equipment.{slot}.item"),
                self.new_global(3, f"equipment.{slot}.token"),
            )
            for slot in EQUIPMENT_SLOTS
        ]

        self.metric_locks = MetricLocks(self)

    def new_global(self, kind, name: str | None = None):
        self.code.global_types.append(tIndex(kind))
        index = len(self.code.global_types) - 1
        if name is not None:
            self.global_names[index] = name
        return index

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

    def install_hero_attack_guard(self):
        hero_can_receive_attack = self.code.fn(HERO_CAN_RECEIVE_ATTACK)
        signature = hero_can_receive_attack.resolve_fun(self.code)
        if (
            self.code.full_func_name(hero_can_receive_attack) != "en.Hero.canReceiveAttack"
            or [kind.value for kind in signature.args] != [self.types["en.Hero"], self.types["tool.atk.AttackData"]]
            or signature.ret.value != 7
            or len(hero_can_receive_attack.ops) != 27
        ):
            raise ValueError("The supported Hero.canReceiveAttack body was not found.")

        # This override only owns the hero. Keep the original body and its
        # relative branches unchanged, including null-source handling.
        shield = len(hero_can_receive_attack.regs)
        hero_can_receive_attack.regs.append(tIndex(7))
        prefix = (
            self.encode("GetGlobal", {"dst": shield, "global": self.invincible}),
            self.encode("JFalse", {"cond": shield, "offset": 2}),
            self.encode("Bool", {"dst": shield, "value": False}),
            self.encode("Ret", {"ret": shield}),
        )
        hero_can_receive_attack.ops[:0] = prefix
        hero_can_receive_attack.debuginfo.value[:0] = [hero_can_receive_attack.debuginfo.value[0]] * len(prefix)
        hero_can_receive_attack.nops.value = len(hero_can_receive_attack.ops)
        hero_can_receive_attack.nregs.value = len(hero_can_receive_attack.regs)

    def install_flask_charge_guard(self):
        completion = self.code.fn(HEAL_FLASK_ON_END)
        seam = 293
        branch = completion.ops[291]
        get_count, one, decrement, set_count = completion.ops[seam:seam + 4]
        if (
            self.code.full_func_name(completion) != "tool.mainSkills.HealFlask.onEnd"
            or [op.op for op in (branch, get_count, one, decrement, set_count)]
            != ["JAlways", "Call1", "Int", "Sub", "Call2"]
            or branch.df["offset"].value != 5
            or get_count.df["fun"].value != 13794
            or self.code.ints[one.df["ptr"].value].value != 1
            or set_count.df["fun"].value != 13795
            or completion.ops[302].df["fun"].value != 5327
        ):
            raise ValueError("The supported HealFlask consumption body was not found.")

        # Stock completion still heals and refreshes the HUD. Skip only the
        # charge decrement; the mutation that replaces it still takes its own branch.
        unlimited = len(completion.regs)
        completion.regs.append(tIndex(7))
        gate = (
            self.encode("GetGlobal", {"dst": unlimited, "global": self.unlimited_flasks}),
            self.encode("JTrue", {"cond": unlimited, "offset": 4}),
        )
        branch.df["offset"].value += len(gate)
        completion.ops[seam:seam] = gate
        completion.debuginfo.value[seam:seam] = [completion.debuginfo.value[seam]] * len(gate)
        completion.nops.value = len(completion.ops)
        completion.nregs.value = len(completion.regs)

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

    def native(self, function, name):
        """A method used only to write must be the named one, not just a compatible signature."""
        if self.code.full_func_name(self.code.fn(function)) != name:
            raise ValueError(f"The supported {name} method was not found.")
        return function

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
        fields = owner.fields if isinstance(owner, Virtual) else owner.resolve_fields(self.code)
        (field,) = (i for i, item in enumerate(fields) if item.name.resolve(self.code) == name)
        return field, fields[field].type.value

    def get(self, parent, name):
        field, kind = self.field(parent, name)
        result = self.register(kind)
        self.emit("Field", dst=result, obj=parent, field=field)
        return result

    def set(self, parent, name, value):
        self.emit("SetField", obj=parent, field=self.field(parent, name)[0], src=value)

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

    def decimal(self, value):
        numerator, denominator, result = self.register(6), self.register(6), self.register(6)
        self.emit("ToSFloat", dst=numerator, src=value)
        self.emit("ToSFloat", dst=denominator, src=self.constant(DECIMAL_SCALE))
        self.emit("SDiv", dst=result, a=numerator, b=denominator)
        return result

    def float_int(self, value):
        result = self.register(6)
        self.emit("ToSFloat", dst=result, src=self.constant(value))
        return result

    def owned_invisibility(self, hero):
        value = self.float_int(OVERLAY_INVISIBILITY_VALUE)
        boxed = self.register(self.code.fn(880).resolve_fun(self.code).args[2].value)
        self.emit("ToDyn", dst=boxed, src=value)
        affect = self.call(880, hero, self.constant(INVISIBILITY_AFFECT), boxed)  # Entity.getAffect
        return affect, value

    def remove_owned_invisibility(self, hero):
        own, _ = self.owned_invisibility(hero)
        absent = self.emit("JNull", reg=own, offset=0)
        self.call(882, hero, own)  # Entity.removeAffects removes exactly this entry.
        self.jump_to(absent, len(self.instructions))

    def maintain_invisibility(self, game, hero):
        done = [
            self.emit("JFalse", cond=self.read_global(self.invisible, 7), offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0),
            self.emit("JTrue", cond=self.call(664, game), offset=0),  # Game.hasCinematic
        ]
        own, value = self.owned_invisibility(hero)
        has_own = self.emit("JNotNull", reg=own, offset=0)
        # Existing native cloak keeps priority. On a genuine break, the native
        # code resets the idle timer and owns the reveal cooldown.
        done.extend((
            self.emit("JTrue", cond=self.call(873, hero, self.constant(INVISIBILITY_AFFECT)), offset=0),
            self.emit("JNotGte", a=self.get(hero, "invisibilityTimer"), b=self.float_int(30), offset=0),
            self.emit("JTrue", cond=self.call(340, self.get(self.get(hero, "cd"), "fastCheck"),
                      self.constant(INVISIBILITY_REVEAL_COOLDOWN)), offset=0),
        ))
        acquire = self.emit("JAlways", offset=0)
        self.jump_to(has_own, len(self.instructions))
        # Affect.t uses frames; renew an existing entry before natural expiry.
        done.append(self.emit("JNotLt", a=self.get(own, "t"), b=self.float_int(30), offset=0))
        self.jump_to(acquire, len(self.instructions))
        duration = self.register(6)
        self.emit("Float", dst=duration, ptr=64)  # Native amulet uses 1.5 seconds.
        tag_ref = self.register(self.code.fn(2083).resolve_fun(self.code).args[3].value)
        self.emit("Ref", dst=tag_ref, src=value)
        self.call(2083, hero, self.constant(INVISIBILITY_AFFECT), duration, tag_ref, self.none(2083, 4))
        for jump in done:
            self.jump_to(jump, len(self.instructions))

    def speed_multiplier(self, slot):
        raw = self.read_global(slot, 3)
        chosen = self.emit("JNotEq", a=raw, b=self.constant(0), offset=0)
        self.emit("Mov", dst=raw, src=self.constant(DECIMAL_SCALE))
        self.jump_to(chosen, len(self.instructions))
        return self.decimal(raw)

    def packet_string(self, packet, length, offset=REQUEST_HEADER.size):
        start = self.constant(offset)
        text_length = self.register(3)
        self.emit("Sub", dst=text_length, a=length, b=start)
        return self.call(316, packet, start, text_length, self.none(316, 3))  # Bytes.getString

    def spawn_equipment(self, operation, packet, length, hero, stage, level, expected_scene, outcome, detail):
        observed, observed_level = self.literal("-"), self.constant(0)
        end = [self.emit("JNotEq", a=operation, b=self.constant(SPAWN_EQUIPMENT), offset=0)]
        self.emit("Mov", dst=outcome, src=self.literal("stale_scene"))
        end.append(self.emit("JNotEq", a=self.get(stage, "uniqId"), b=expected_scene, offset=0))
        self.emit("Mov", dst=outcome, src=self.literal("blocked"))
        start = REQUEST_HEADER.size
        end.extend((
            self.emit("JSGte", a=self.constant(start + 4), b=length, offset=0),
            self.emit("JSLt", a=level, b=self.constant(GEAR_LEVEL_MIN), offset=0),
            self.emit("JSGt", a=level, b=self.constant(GEAR_LEVEL_MAX), offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0),
            self.emit("JTrue", cond=self.get(hero, "destroyed"), offset=0),
        ))
        quality = self.call(313, packet, self.constant(start))
        end.append(self.emit("JUGte", a=quality, b=self.constant(MAX_ORDINARY_QUALITY + 1), offset=0))
        identifier = self.packet_string(packet, length, start + 4)
        # The adapter accepts only droppable, non-paired gear in the installed catalog.
        item = self.call(552, identifier, self.none(552, 1))  # InventItem.fromItem
        end.append(self.emit("JNull", reg=item, offset=0))
        self.call(474, item, level)
        staged, _ = emit_quality_change(self, item, quality)
        end.append(self.emit("JNotEq", a=staged, b=quality, offset=0))

        # Match TrainingWeaponSpawner.spawnItem: place a new non-armory pickup,
        # including the sub-cell offsets. Only ItemDrop.onActivate calls Hero.pickItem.
        self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
        drop, is_new = self.register("en.inter.ItemDrop"), self.register(7)
        self.emit("New", dst=drop)
        self.emit("Bool", dst=is_new, value=True)
        cx, cy = self.get(hero, "cx"), self.get(hero, "cy")
        self.call(10015, drop, stage, cx, cy, item, is_new, self.none(10015, 6))
        self.call(9982, drop)  # ItemDrop.init
        xr, yr = self.none(859, 3), self.none(859, 4)
        self.emit("ToDyn", dst=xr, src=self.get(hero, "xr"))
        self.emit("ToDyn", dst=yr, src=self.get(hero, "yr"))
        self.call(859, drop, cx, cy, xr, yr)  # Entity.setPosCase
        created = self.get(drop, "item")
        end.extend((
            self.emit("JTrue", cond=self.get(drop, "destroyed"), offset=0),
            self.emit("JTrue", cond=self.get(drop, "pickLocked"), offset=0),
            self.emit("JNotEq", a=self.get(drop, "_level"), b=stage, offset=0),
            self.emit("JNull", reg=created, offset=0),
        ))
        self.emit("Mov", dst=observed, src=self.call(531, created))  # InventItem.getItemKind
        self.emit("Mov", dst=observed_level, src=self.call(472, created))
        self.emit("Mov", dst=detail, src=self.as_string(self.call(GET_UPGRADE_LEVEL, created)))
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))
        return observed, observed_level

    def profile_token(self, profile, sequence):
        previous = self.read_global(self.last_profile, "tool.ItemMetaManager")
        generation = self.read_global(self.profile_generation, 3)
        same = self.emit("JEq", a=profile, b=previous, offset=0)
        self.emit("SetGlobal", **{"global": self.last_profile, "src": profile})
        self.emit("SetGlobal", **{"global": self.profile_generation, "src": sequence})
        self.emit("Mov", dst=generation, src=sequence)
        self.jump_to(same, len(self.instructions))
        return generation

    def each_rune_entity(self, stage, hud, class_id, entity_type, function=None, marker=True):
        # Match the stock Hero.applyItemPickEffect entity lists for the corresponding rune.
        absent = []
        if marker:
            absent.extend((
                self.emit("JNull", reg=hud, offset=0),
                self.emit("JNull", reg=self.get(hud, "minimap"), offset=0),
            ))
        entities = self.get(stage, "entitiesByClass")
        entries = self.register("hl.types.ArrayObj")
        self.emit("SafeCast", dst=entries, src=self.call(339, entities, self.constant(class_id)))
        absent.append(self.emit("JNull", reg=entries, offset=0))
        index, length, storage = self.constant(0), self.get(entries, "length"), self.get(entries, "array")
        start = self.emit("Label")
        absent.append(self.emit("JSGte", a=index, b=length, offset=0))
        item, entity = self.register(9), self.register(entity_type)
        self.emit("GetArray", dst=item, array=storage, index=index)
        self.emit("UnsafeCast", dst=entity, src=item)
        if function is None:
            # BreakableGround uses the virtual minimapTracking slot, including subclass overrides.
            self.emit("CallMethod", dst=self.register(0), field=29, args=[Reg(entity)])
        else:
            self.call(function, entity)
        self.emit("Incr", dst=index)
        self.jump_to(self.emit("JAlways", offset=0), start)
        for jump in absent:
            self.jump_to(jump, len(self.instructions))

    def active_profile(self, user, hero):
        main = self.get(self.read_global(458, "$Main"), "ME")
        eligible = self.register(7)
        self.emit("Bool", dst=eligible, value=False)
        unavailable = [
            self.emit("JNull", reg=main, offset=0),
            self.emit("JNotEq", a=self.get(main, "user"), b=user, offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0),
            self.emit("JTrue", cond=self.get(hero, "destroyed"), offset=0),
        ]
        self.emit("Bool", dst=eligible, value=True)
        for jump in unavailable:
            self.jump_to(jump, len(self.instructions))
        return main, eligible

    def observe_rune(self, global_id, eligible, profile, inventory):
        rune = self.read_global(global_id, "String")
        owned = self.call(5559, profile, rune)  # ItemMetaManager.hasPermanentItem
        active = self.call(460, inventory, rune)  # Inventory.hasItem
        available = self.register(7)
        self.emit("Bool", dst=available, value=False)
        unavailable = [
            self.emit("JFalse", cond=eligible, offset=0),
            self.emit("JTrue", cond=owned, offset=0),
            self.emit("JTrue", cond=active, offset=0),
        ]
        catalog = self.get(self.read_global(658, "$Data"), "item")
        lookup = self.call(295, self.get(catalog, "byId"), rune)
        unavailable.append(self.emit("JNull", reg=lookup, offset=0))
        self.emit("Bool", dst=available, value=True)
        for jump in unavailable:
            self.jump_to(jump, len(self.instructions))
        return rune, available, owned, active

    def grant_runes(self, operation, argument, generation, expected, user, profile, inventory, hero, stage, hud, outcome):
        main, eligible = self.active_profile(user, hero)
        statuses = {"runeProfileGeneration": generation}
        # Pinned globals and scene refreshes from the native rune pickup path.
        definitions = {
            "LadderKey": (2367, ((35400, "en.inter.VineLadder", 19051, True),)),
            "TeleportKey": (2369, (
                (23651, "en.inter.RedTeleporter", 15154, True),
                (24790, "en.inter.npc.SewerCreature", 19083, False),
            )),
            "BreakableGroundKey": (2373, ((32866, "en.inter.BreakableGround", None, True),)),
            "WallJumpKey": (2375, ()),
        }
        for ordinal, identifier in enumerate(PERMANENT_RUNES):
            global_id, scene_updates = definitions[identifier]
            rune, available, owned, active = self.observe_rune(global_id, eligible, profile, inventory)
            end = [
                self.emit("JNotEq", a=operation, b=self.constant(GRANT_RUNE), offset=0),
                self.emit("JNotEq", a=argument, b=self.constant(ordinal), offset=0),
            ]
            self.emit("Mov", dst=outcome, src=self.literal("stale_profile"))
            end.append(self.emit("JNotEq", a=generation, b=expected, offset=0))
            self.emit("Mov", dst=outcome, src=self.literal("blocked"))
            end.append(self.emit("JFalse", cond=available, offset=0))

            item = self.call(552, rune, self.none(552, 1))  # InventItem.fromItem
            end.append(self.emit("JNull", reg=item, offset=0))
            item_data = self.get(item, "_itemData")
            end.append(self.emit("JNull", reg=item_data, offset=0))
            end.append(self.emit("JNotEq", a=self.get(item_data, "group"), b=self.constant(9), offset=0))
            end.append(self.emit("JFalse", cond=self.call(5560, profile, rune), offset=0))  # addPermanentItem
            self.call(422, inventory, item)  # Inventory.add
            self.emit("Mov", dst=owned, src=self.call(5559, profile, rune))
            self.emit("Mov", dst=active, src=self.call(460, inventory, rune))
            self.emit("Bool", dst=available, value=False)
            self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
            end.extend((
                self.emit("JFalse", cond=owned, offset=0),
                self.emit("JFalse", cond=active, offset=0),
            ))
            # Main.update consumes the stock save request for this exact loaded profile.
            self.set(main, "waitToSave", owned)
            for entity_group, entity_type, function, marker in scene_updates:
                self.each_rune_entity(stage, hud, entity_group, entity_type, function, marker)
            self.emit("Mov", dst=outcome, src=self.literal("ok"))
            for jump in end:
                self.jump_to(jump, len(self.instructions))
            for key, value in zip(RUNE_STATUS_KEYS, (available, owned, active), strict=True):
                statuses[f"{identifier}.{key}"] = value
        return statuses

    def join_identifiers(self, owner, array_field=None, item_kind=False, *, excluding=None):
        text = self.literal("-")
        comma = self.literal(",")
        missing = self.emit("JNull", reg=owner, offset=0)
        array = self.get(owner, array_field) if array_field is not None else owner
        no_array = self.emit("JNull", reg=array, offset=0)
        index, length, storage = self.constant(0), self.get(array, "length"), self.get(array, "array")
        start = self.emit("Label")
        finished = self.emit("JSGte", a=index, b=length, offset=0)
        element, value = self.register(9), self.register("tool.InventItem" if item_kind else "String")
        self.emit("GetArray", dst=element, array=storage, index=index)
        self.emit("UnsafeCast", dst=value, src=element)
        if item_kind:
            value = self.call(531, value)  # InventItem.getItemKind
        if excluding is not None:
            skip = self.emit("JEq", a=value, b=excluding, offset=0)
        self.emit("Mov", dst=text, src=self.call(20, self.call(20, text, comma), value))
        if excluding is not None:
            self.jump_to(skip, len(self.instructions))
        self.emit("Incr", dst=index)
        self.jump_to(self.emit("JAlways", offset=0), start)
        for jump in (missing, no_array, finished):
            self.jump_to(jump, len(self.instructions))
        return text

    def refresh_inventory(self, game, hero, is_mutation=False):
        self.call(1961, hero)  # Hero.computeTiers
        hud = self.get(self.read_global(427, "ui.$HUD"), "ME")
        no_hud = self.emit("JNull", reg=hud, offset=0)
        if is_mutation:
            self.call(2173, hero)  # Hero.hudUpdatePerkStock
        else:
            self.call(5332, hud, hero)  # HUD.initItems
        self.jump_to(no_hud, len(self.instructions))

    def edit_mutations(self, operation, identifier, game, hero, inventory, outcome):
        skip = [self.emit("JNull", reg=identifier, offset=0)]
        remove = self.emit("JNotEq", a=operation, b=self.constant(ADD_MUTATION), offset=0)
        skip.append(self.emit("JTrue", cond=self.call(460, inventory, identifier), offset=0))  # Inventory.hasItem
        item = self.call(552, identifier, self.none(552, 1))
        skip.append(self.emit("JNull", reg=item, offset=0))
        self.call(422, inventory, item)  # Inventory.add
        applied = self.emit("JAlways", offset=0)
        self.jump_to(remove, len(self.instructions))
        skip.append(self.emit("JNotEq", a=operation, b=self.constant(REMOVE_MUTATION), offset=0))
        skip.append(self.emit("JFalse", cond=self.call(434, inventory, identifier), offset=0))  # Inventory.removeOne
        self.jump_to(applied, len(self.instructions))
        self.refresh_inventory(game, hero, is_mutation=True)
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in skip:
            self.jump_to(jump, len(self.instructions))

    def frontmost_ui(self, name, class_global, unavailable):
        # ui.Process.ALL appends at creation and removes on disposal. Use the
        # top entry only; a stock confirmation on top already owns the action.
        screens = self.get(self.read_global(298, "ui.$Process"), "ALL")
        index = self.get(screens, "length")
        unavailable.append(self.emit("JSGte", a=self.constant(0), b=index, offset=0))
        self.emit("Decr", dst=index)
        candidate = self.register(9)
        self.emit("GetArray", dst=candidate, array=self.get(screens, "array"), index=index)
        package, type_name = name.rsplit(".", 1)
        screen_class = self.read_global(class_global, f"{package}.${type_name}")
        unavailable.append(self.emit("JFalse", cond=self.call(6007, candidate, screen_class), offset=0))  # Std.is
        screen = self.register(name)
        self.emit("UnsafeCast", dst=screen, src=candidate)
        unavailable.append(self.emit("JTrue", cond=self.get(screen, "destroyed"), offset=0))
        return screen

    def reset_mutations(self, operation, length, game, hero, inventory, data, outcome):
        end = [
            self.emit("JNotEq", a=operation, b=self.constant(RESET_MUTATIONS), offset=0),
            self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size), offset=0),
        ]
        screen = self.frontmost_ui("ui.PerkSelect", 7663, end)
        end.extend((
            self.emit("JNotEq", a=self.get(screen, "hero"), b=hero, offset=0),
            self.emit("JFalse", cond=self.call(25972, screen), offset=0),  # isRemainingPerksCanBeRerolled
        ))
        perks = self.constant(12)  # The native inventory group for mutations.
        count = self.call(450, inventory, perks)
        cost = self.call(25987, screen)  # getResetCost, evaluated before the native reset increments its counter
        balance, resets = self.get(data, "money"), self.get(data, "perkResetCount")

        # Match both native onReset paths: free training/Boss Rush resets
        # resize the menu; paid resets use the existing accepted callback.
        free = [self.emit("JTrue", cond=self.call(626, game), offset=0)]
        paid = self.emit("JFalse", cond=self.call(627, game), offset=0)
        free.append(self.emit("JTrue", cond=self.call(5109, self.get(game, "bossRush")), offset=0))
        self.jump_to(paid, len(self.instructions))
        self.call(37335, screen)  # accepted paid Confirm callback
        applied = self.emit("JAlways", offset=0)
        for jump in free:
            self.jump_to(jump, len(self.instructions))
        self.call(25977, screen)  # resetPerks
        self.call(25989, screen)  # onResize
        self.jump_to(applied, len(self.instructions))

        self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
        self.emit("Sub", dst=balance, a=balance, b=cost)
        self.emit("Incr", dst=resets)
        end.extend((
            self.emit("JNotEq", a=balance, b=self.get(data, "money"), offset=0),
            self.emit("JNotEq", a=resets, b=self.get(data, "perkResetCount"), offset=0),
            self.emit("JSGte", a=self.call(450, inventory, perks), b=count, offset=0),
        ))
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    EQUIPMENT_GETTERS = ((436, 0), (436, 1), (462, 0), (462, 1), (425, None), (440, None))

    def equipped_at(self, inventory, index):
        method, argument = self.EQUIPMENT_GETTERS[index]
        return self.call(method, inventory, *(() if argument is None else (self.constant(argument),)))

    def read_equipment(self, inventory):
        return [self.equipped_at(inventory, index) for index in range(len(EQUIPMENT_SLOTS))]

    def observe_equipment(self, items, sequence):
        result = []
        for current, (item_global, token_global) in zip(items, self.equipment, strict=True):
            previous, token = self.read_global(item_global, "tool.InventItem"), self.read_global(token_global, 3)
            unchanged = self.emit("JEq", a=previous, b=current, offset=0)
            self.emit("SetGlobal", **{"global": item_global, "src": current})
            self.emit("SetGlobal", **{"global": token_global, "src": sequence})
            self.emit("Mov", dst=token, src=sequence)
            self.jump_to(unchanged, len(self.instructions))
            result.append((current, token))
        return result

    def edit_gear_level(self, operation, packet, length, hero, inventory, slots, slot, expected, outcome):
        other = self.emit("JNotEq", a=operation, b=self.constant(SET_GEAR_LEVEL), offset=0)
        self.emit("Mov", dst=outcome, src=self.literal("blocked"))
        end = [other, self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size + 4), offset=0)]
        level = self.call(313, packet, self.constant(REQUEST_HEADER.size))  # Bytes.getI32
        end.extend((
            self.emit("JSLt", a=level, b=self.constant(GEAR_LEVEL_MIN), offset=0),
            self.emit("JSLt", a=self.constant(GEAR_LEVEL_MAX), b=level, offset=0),
        ))
        self.emit("Mov", dst=outcome, src=self.literal("stale_item"))
        for index, (item, token) in enumerate(slots):
            different = self.emit("JNotEq", a=slot, b=self.constant(index), offset=0)
            end.extend((
                self.emit("JNull", reg=item, offset=0),
                self.emit("JNotEq", a=token, b=expected, offset=0),
            ))
            self.emit("Mov", dst=outcome, src=self.literal("blocked"))
            end.append(self.emit("JFalse", cond=self.call(490, item), offset=0))  # InventItem.hasLevels
            unchanged = self.emit("JEq", a=self.call(472, item), b=level, offset=0)
            self.call(474, item, level)  # Native edit to the selected InventItem instance.
            # Same equipment recalculation as the game's in-place level update.
            self.call(1998, hero, self.none(1998, 1), self.none(1998, 2), self.none(1998, 3))
            self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
            end.extend((
                self.emit("JNotEq", a=self.equipped_at(inventory, index), b=item, offset=0),
                self.emit("JNotEq", a=self.call(472, item), b=level, offset=0),
            ))
            self.jump_to(unchanged, len(self.instructions))
            self.emit("Mov", dst=outcome, src=self.literal("ok"))
            end.append(self.emit("JAlways", offset=0))
            self.jump_to(different, len(self.instructions))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def compatible_affixes(self, item, signature, amulet):
        # One cache per slot. Only enumerate CastleDB when the token, kind, level
        # or active/inactive affixes change. Ammo is not part of eligibility.
        key, ids = (self.new_global(self.types["String"]) for _ in range(2))
        previous, result = self.read_global(key, "String"), self.read_global(ids, "String")
        miss = self.emit("JNull", reg=previous, offset=0)
        cached = self.emit("JEq", a=self.call(14, previous, signature), b=self.constant(0), offset=0)
        self.jump_to(miss, len(self.instructions))
        self.emit("Mov", dst=result, src=self.literal("-"))
        rows = self.get(self.get(self.read_global(658, "$Data"), "affix"), "all")
        index, length, comma = self.constant(0), self.call(695, rows), self.literal(",")
        start = self.emit("Label")
        finished = self.emit("JSGte", a=index, b=length, offset=0)
        row = self.register(5099)  # Stock CastleDB Affix.
        self.emit("ToVirtual", dst=row, src=self.call(696, rows, index))
        self.emit("Incr", dst=index)
        group = self.get(row, "group")
        # Common and rare on all equipment; stat modifiers only on amulets.
        allowed = [self.emit("JEq", a=group, b=self.constant(g), offset=0) for g in ((0, 2, 3) if amulet else (2, 3))]
        self.jump_to(self.emit("JAlways", offset=0), start)
        for jump in allowed:
            self.jump_to(jump, len(self.instructions))
        identifier = self.get(row, "id")
        # Same InventItem.canReceiveAffix check as the actual addition.
        self.jump_to(self.emit("JFalse", cond=self.call(499, item, identifier), offset=0), start)
        self.emit("Mov", dst=result, src=self.call(20, self.call(20, result, comma), identifier))
        self.jump_to(self.emit("JAlways", offset=0), start)
        self.jump_to(finished, len(self.instructions))
        self.emit("SetGlobal", **{"global": ids, "src": result})
        self.emit("SetGlobal", **{"global": key, "src": signature})
        self.jump_to(cached, len(self.instructions))
        return result

    def reforge_affixes(self, length, hero, inventory, slots, slot, item, outcome):
        end = [
            self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size), offset=0),
            self.emit("JEq", a=slot, b=self.constant(EQUIPMENT_SLOTS.index("amulet")), offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0),
            self.emit("JTrue", cond=self.get(hero, "destroyed"), offset=0),
            self.emit("JNotNull", reg=self.get(item, "pairedItem"), offset=0),
            self.emit("JFalse", cond=self.call(485, item), offset=0),  # InventItem.canBeForged
            self.emit("JSGte", a=self.constant(1), b=self.call(473, item), offset=0),  # InventItem.getAdjustedItemLevel
        ]
        # The pinned reforge body never accesses its receiver; null for its
        # optional quality delta is exactly the stock reroll (not upgrade).
        identifier = self.call(531, item)
        level = self.call(472, item)
        quality = self.call(488, item)
        self.call(FORGE_REFORGE, self.none(FORGE_REFORGE, 0), item, self.none(FORGE_REFORGE, 2))
        self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
        for (before, _), after in zip(slots, self.read_equipment(inventory), strict=True):
            end.append(self.emit("JNotEq", a=before, b=after, offset=0))
        for function, previous in ((531, identifier), (472, level), (488, quality)):
            end.append(self.emit("JNotEq", a=previous, b=self.call(function, item), offset=0))
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def edit_gear_quality(self, packet, length, game, hero, inventory, slots, slot, item, outcome):
        end = [
            self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size + 4), offset=0),
            self.emit("JEq", a=slot, b=self.constant(EQUIPMENT_SLOTS.index("amulet")), offset=0),
        ]
        target = self.call(313, packet, self.constant(REQUEST_HEADER.size))  # Bytes.getI32
        end.append(self.emit("JUGte", a=target, b=self.constant(MAX_ORDINARY_QUALITY + 1), offset=0))
        level = self.call(472, item)
        ammo = self.get(item, "ammo")
        quality = self.read_global(QUALITY_UP_AFFIX, "String")
        channels = ("affixes", "inactiveAffixes")
        before = [self.join_identifiers(item, field, excluding=quality) for field in channels]
        observed, attempted = emit_quality_change(self, item, target)
        not_written = self.emit("JFalse", cond=attempted, offset=0)
        self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
        end.append(self.emit("JNotEq", a=observed, b=target, offset=0))
        self.refresh_inventory(game, hero)
        for (prior, _), current in zip(slots, self.read_equipment(inventory), strict=True):
            end.append(self.emit("JNotEq", a=prior, b=current, offset=0))
        end.extend((
            self.emit("JNotEq", a=level, b=self.call(472, item), offset=0),
            self.emit("JNotEq", a=ammo, b=self.get(item, "ammo"), offset=0),
            self.emit("JNotEq", a=target, b=self.call(GET_UPGRADE_LEVEL, item), offset=0),
        ))
        for signature, field in zip(before, channels, strict=True):
            current = self.join_identifiers(item, field, excluding=quality)
            comparison = self.call(14, signature, current)  # String.__compare, not object identity.
            end.append(self.emit("JNotEq", a=comparison, b=self.constant(0), offset=0))
        self.jump_to(not_written, len(self.instructions))
        end.append(self.emit("JNotEq", a=observed, b=target, offset=0))
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def edit_affixes(self, operation, identifier, packet, length, game, hero, inventory, slots, slot, expected,
                     outcome):
        jumps = []
        for action in (ADD_AFFIX, REMOVE_AFFIX, REFORGE_AFFIXES, SET_GEAR_QUALITY, MAKE_LEGENDARY):
            jumps.append(self.emit("JEq", a=operation, b=self.constant(action), offset=0))
        unhandled = self.emit("JAlways", offset=0)
        for jump in jumps:
            self.jump_to(jump, len(self.instructions))
        item, token = self.register("tool.InventItem"), self.constant(0)
        self.emit("Null", dst=item)
        selected = []
        for index, (current, generation) in enumerate(slots):
            other = self.emit("JNotEq", a=slot, b=self.constant(index), offset=0)
            self.emit("Mov", dst=item, src=current)
            self.emit("Mov", dst=token, src=generation)
            selected.append(self.emit("JAlways", offset=0))
            self.jump_to(other, len(self.instructions))
        for jump in selected:
            self.jump_to(jump, len(self.instructions))
        self.emit("Mov", dst=outcome, src=self.literal("stale_item"))
        end = [unhandled, self.emit("JNull", reg=item, offset=0),
               self.emit("JNotEq", a=token, b=expected, offset=0)]
        self.emit("Mov", dst=outcome, src=self.literal("blocked"))
        not_legendary = self.emit("JNotEq", a=operation, b=self.constant(MAKE_LEGENDARY), offset=0)
        end.extend((
            self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size), offset=0),
            self.emit("JEq", a=slot, b=self.constant(EQUIPMENT_SLOTS.index("amulet")), offset=0),
        ))
        emit_legendary_conversion(self, game, hero, inventory, slots, item, outcome)
        end.append(self.emit("JAlways", offset=0))
        self.jump_to(not_legendary, len(self.instructions))
        not_reforge = self.emit("JNotEq", a=operation, b=self.constant(REFORGE_AFFIXES), offset=0)
        self.reforge_affixes(length, hero, inventory, slots, slot, item, outcome)
        end.append(self.emit("JAlways", offset=0))
        self.jump_to(not_reforge, len(self.instructions))
        not_quality = self.emit("JNotEq", a=operation, b=self.constant(SET_GEAR_QUALITY), offset=0)
        self.edit_gear_quality(packet, length, game, hero, inventory, slots, slot, item, outcome)
        end.append(self.emit("JAlways", offset=0))
        self.jump_to(not_quality, len(self.instructions))
        end.append(self.emit("JNull", reg=identifier, offset=0))
        remove = self.emit("JNotEq", a=operation, b=self.constant(ADD_AFFIX), offset=0)
        end.append(self.emit("JFalse", cond=self.call(499, item, identifier), offset=0))
        self.call(503, item, identifier, self.none(503, 2))  # InventItem.addAffix
        changed = self.emit("JAlways", offset=0)
        self.jump_to(remove, len(self.instructions))
        self.call(502, item, identifier)  # InventItem.removeOneAffix, including inactive affixes
        self.jump_to(changed, len(self.instructions))
        self.refresh_inventory(game, hero)
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def clear_room(self, hero, stage):
        count = self.constant(0)
        room = self.get(hero, "lastRoomId")
        entities = self.get(stage, "entities")
        end = [
            self.emit("JSLt", a=room, b=self.constant(0), offset=0),
            self.emit("JNull", reg=entities, offset=0),
        ]
        snapshot = self.call(65, entities)  # ArrayObj.copy
        index, length, storage = self.constant(0), self.get(snapshot, "length"), self.get(snapshot, "array")
        mob_class = self.read_global(397, "en.$Mob")
        team = self.get(stage, "teamMob")
        start = self.emit("Label")
        end.append(self.emit("JSGte", a=index, b=length, offset=0))
        element, mob = self.register(9), self.register("en.Mob")
        self.emit("GetArray", dst=element, array=storage, index=index)
        advance = [self.emit("JFalse", cond=self.call(6007, element, mob_class), offset=0)]  # Std.is
        self.emit("UnsafeCast", dst=mob, src=element)
        advance.extend((
            self.emit("JTrue", cond=self.get(mob, "destroyed"), offset=0),
            self.emit("JNotEq", a=self.get(mob, "lastRoomId"), b=room, offset=0),
            self.emit("JNotEq", a=self.get(mob, "_team"), b=team, offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(mob, "life"), offset=0),
        ))
        data = self.get(mob, "_infos")
        advance.append(self.emit("JNull", reg=data, offset=0))
        advance.append(self.emit("JSGte", a=self.get(data, "group"), b=self.constant(4), offset=0))
        self.call(846, mob)  # Entity.kill uses the mob's native death callback.
        advance.append(self.emit("JSLt", a=self.constant(0), b=self.get(mob, "life"), offset=0))
        self.emit("Incr", dst=count)
        for jump in advance:
            self.jump_to(jump, len(self.instructions))
        self.emit("Incr", dst=index)
        self.jump_to(self.emit("JAlways", offset=0), start)
        for jump in end:
            self.jump_to(jump, len(self.instructions))
        return self.as_string(count)

    def refresh_shop(self, hero, stage, cinematic, outcome, detail):
        self.emit("Mov", dst=outcome, src=self.literal("shop_unavailable"))
        shop = area_shop(self, hero, stage, cinematic)
        unavailable = self.emit("JNull", reg=shop, offset=0)
        before = self.get(shop, "remainUses")
        # Use that device's normal activation, without touching unrelated focus.
        self.call(21432, shop, hero, self.boolean_from(self.constant(1)))
        after = self.get(shop, "remainUses")
        expected = self.register(3)
        self.emit("Sub", dst=expected, a=before, b=self.constant(1))
        unchanged = self.emit("JNotEq", a=after, b=expected, offset=0)
        counts = self.call(20, self.call(20, self.as_string(before), self.literal(",")), self.as_string(after))
        self.emit("Mov", dst=detail, src=counts)
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in (unavailable, unchanged):
            self.jump_to(jump, len(self.instructions))

    def area_root_missing(self, game):
        # The stock counters resolve the root biome even from a nested room.
        levels = self.get(game, "subLevels")
        unavailable = [self.emit("JNull", reg=levels, offset=0)]
        index = self.constant(0)
        unavailable.append(self.emit("JSGte", a=index, b=self.get(levels, "length"), offset=0))
        root = self.register(9)
        self.emit("GetArray", dst=root, array=self.get(levels, "array"), index=index)
        unavailable.append(self.emit("JNull", reg=root, offset=0))
        return unavailable

    def set_area_kills(self, game, stage, kills):
        refused = self.area_root_missing(game)
        left = self.register(3)
        self.emit("Sub", dst=left, a=self.call(2312, stage), b=kills)  # Level.get_totalMobCount
        refused.extend((
            self.emit("JSLt", a=kills, b=self.constant(0), offset=0),
            self.emit("JSLt", a=left, b=self.constant(0), offset=0),
        ))
        self.call(self.native(2314, "pr.Level.set_mobsLeftCount"), stage, left)
        return refused

    def observe_area_mobs(self, game, stage):
        remaining, total = self.literal("-"), self.literal("-")
        unavailable = self.area_root_missing(game)
        self.emit("Mov", dst=remaining, src=self.as_string(self.call(2313, stage)))  # Level.get_mobsLeftCount
        self.emit("Mov", dst=total, src=self.as_string(self.call(2312, stage)))  # Level.get_totalMobCount
        for jump in unavailable:
            self.jump_to(jump, len(self.instructions))
        return remaining, total

    def observe_shop(self, game, hero, stage):
        shop = area_shop(self, hero, stage, self.call(664, game))
        available = self.register(7)
        self.emit("Bool", dst=available, value=False)
        unavailable = self.emit("JNull", reg=shop, offset=0)
        self.emit("Bool", dst=available, value=True)
        self.jump_to(unavailable, len(self.instructions))
        return self.as_string(available)

    def edit_encounter(self, operation, identifier, game, hero, stage, map_data, argument, expected, outcome, detail):
        scene = self.get(stage, "uniqId")
        cinematic = self.call(664, game)  # Game.hasCinematic
        end = []
        for action in (REVEAL_MAP, ACTIVATE_TELEPORTERS, SPAWN_ENEMY, CLEAR_ROOM, TAKE_EXIT, REFRESH_SHOP, RESTOCK_SHOP,
                       SET_AREA_KILLS):
            other = self.emit("JNotEq", a=operation, b=self.constant(action), offset=0)
            self.emit("Mov", dst=outcome, src=self.literal("stale_scene"))
            end.append(self.emit("JNotEq", a=scene, b=expected, offset=0))
            self.emit("Mov", dst=outcome, src=self.literal("blocked"))
            end.append(self.emit("JTrue", cond=cinematic, offset=0))
            end.append(self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0))
            if action in (REVEAL_MAP, ACTIVATE_TELEPORTERS):
                hud = self.get(self.read_global(427, "ui.$HUD"), "ME")
                end.append(self.emit("JNull", reg=hud, offset=0))
                minimap = self.get(hud, "minimap")
                end.append(self.emit("JNull", reg=minimap, offset=0))
                end.append(self.emit("JNull", reg=self.get(minimap, "fow"), offset=0))
                if action == REVEAL_MAP:
                    self.call(3317, minimap)
                    self.set(hero, "assistMapRevealed", self.boolean_from(self.constant(1)))
                else:
                    self.emit("Mov", dst=detail, src=activate_teleporters(self, stage))
            elif action == SPAWN_ENEMY:
                end.append(self.emit("JNull", reg=identifier, offset=0))
                life_tier = self.get(map_data, "mobLifeTier")
                life_ref = self.register(self.code.fn(5077).resolve_fun(self.code).args[5].value)
                self.emit("Ref", dst=life_ref, src=life_tier)
                mob = self.call(5077, identifier, stage, self.get(hero, "cx"), self.get(hero, "cy"),
                                self.get(map_data, "mobDmgTier"), life_ref)
                end.append(self.emit("JNull", reg=mob, offset=0))
                normal = self.emit("JEq", a=argument, b=self.constant(0), offset=0)
                ineligible = self.emit("JFalse", cond=self.call(1000, mob), offset=0)
                self.call(1001, mob, self.boolean_from(self.constant(1)))
                for jump in (normal, ineligible):
                    self.jump_to(jump, len(self.instructions))
                self.emit("Mov", dst=detail, src=self.call(20, self.call(20, self.get(mob, "type"), self.literal(",")),
                                                          self.as_string(self.get(mob, "elite"))))
            elif action == CLEAR_ROOM:
                self.emit("Mov", dst=detail, src=self.clear_room(hero, stage))
            elif action == SET_AREA_KILLS:
                end.extend(self.set_area_kills(game, stage, argument))
            elif action in (REFRESH_SHOP, RESTOCK_SHOP):
                if action == REFRESH_SHOP:
                    self.refresh_shop(hero, stage, cinematic, outcome, detail)
                else:
                    shop = area_shop(self, hero, stage, cinematic, reroll=False)
                    restock_shop(self, shop, hero, stage, map_data, outcome, detail)
                end.append(self.emit("JAlways", offset=0))
                self.jump_to(other, len(self.instructions))
                continue
            else:
                end.append(self.emit("JNull", reg=identifier, offset=0))
                end.append(self.emit("JNotNull", reg=self.get(game, "training"), offset=0))
                end.append(self.emit("JNotNull", reg=self.get(game, "bossRush"), offset=0))
                end.append(self.emit("JTrue", cond=self.get(stage, "isSubLevel"), offset=0))
                move_to_exit(self, hero, stage, identifier, outcome, detail)
                end.append(self.emit("JAlways", offset=0))
                self.jump_to(other, len(self.instructions))
                continue
            self.emit("Mov", dst=outcome, src=self.literal("ok"))
            end.append(self.emit("JAlways", offset=0))
            self.jump_to(other, len(self.instructions))
        for jump in end:
            self.jump_to(jump, len(self.instructions))
        return scene

    def equipment_record(self, item, token, ammo, amulet):
        record = self.literal("-")
        missing = self.emit("JNull", reg=item, offset=0)
        separator = self.literal(":")
        values = (
            self.as_string(token),
            self.call(531, item),
            self.as_string(self.call(472, item)),
            self.join_identifiers(item, "affixes"),
            self.join_identifiers(item, "inactiveAffixes"),
        )
        value = values[0]
        for next_value in values[1:]:
            value = self.call(20, self.call(20, value, separator), next_value)
        compatible = self.compatible_affixes(item, value, amulet)
        value = self.call(20, self.call(20, value, separator), ammo)
        self.emit("Mov", dst=record, src=self.call(20, self.call(20, value, separator), compatible))
        self.jump_to(missing, len(self.instructions))
        return record

    def owned_dlc(self):
        owned, comma = self.literal("-"), self.literal(",")
        for identifier in DLC_IDS:
            dlc = self.literal(identifier)
            unavailable = self.emit("JFalse", cond=self.call(36078, dlc), offset=0)  # Meta.hasDlc
            self.emit("Mov", dst=owned, src=self.call(20, self.call(20, owned, comma), dlc))
            self.jump_to(unavailable, len(self.instructions))
        return owned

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

    def base_tier(self, inventory, scroll):
        count = self.call(448, inventory, scroll)  # Inventory.countItemKind
        tier = self.register(3)
        self.emit("Add", dst=tier, a=count, b=self.constant(1))
        return tier

    def set_scroll_count(self, hero, name, value):
        # Base tiers are 1 + the corresponding inventory count. Mutate that
        # source, not the derived (equipment-inclusive) tier on the hero.
        inventory = self.get(hero, "inventory")
        fragment = name == "scrollFragments"
        kind = self.literal("QuarterUp" if fragment else SCROLL_ITEMS[name])
        current = self.call(448, inventory, kind)
        if not fragment:
            self.emit("Incr", dst=current)
        loop = self.emit("Label")
        done = self.emit("JEq", a=current, b=value, offset=0)
        remove = self.emit("JSGt", a=current, b=value, offset=0)
        item = self.call(552, kind, self.none(552, 1))  # InventItem.fromItem
        missing = self.emit("JNull", reg=item, offset=0)
        self.call(422, inventory, item)  # Inventory.add
        self.emit("Incr", dst=current)
        self.jump_to(self.emit("JAlways", offset=0), loop)
        self.jump_to(remove, len(self.instructions))
        absent = self.emit("JFalse", cond=self.call(434, inventory, kind), offset=0)  # Inventory.removeOne
        self.emit("Decr", dst=current)
        self.jump_to(self.emit("JAlways", offset=0), loop)
        for jump in (done, missing, absent):
            self.jump_to(jump, len(self.instructions))
        if fragment:
            self.call(2172, hero)  # Hero.hudUpdateKeyStock
        else:
            self.call(1961, hero)  # Hero.computeTiers also recalculates max life.

    def enabled_heal_skill(self, hero):
        manager = self.get(hero, "mainSkillsManager")
        heal_class = self.read_global(3302, "tool.mainSkills.$Heal")
        skill = self.call(4719, manager, heal_class)  # HeroMainSkillsManager.getEnabledMainSkill
        heal = self.register("tool.mainSkills.Heal")
        self.emit("UnsafeCast", dst=heal, src=skill)
        return heal

    def use_scroll(self, operation, argument, length, game, hero, hud, outcome):
        other = self.emit("JNotEq", a=operation, b=self.constant(ADD_SCROLL), offset=0)
        self.emit("Mov", dst=outcome, src=self.literal("scroll_unavailable"))
        end = [
            other,
            self.emit("JNotEq", a=argument, b=self.constant(0), offset=0),
            self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size), offset=0),
            self.emit("JNull", reg=hud, offset=0),
            self.emit("JTrue", cond=self.get(hero, "destroyed"), offset=0),
            self.emit("JSGte", a=self.constant(0), b=self.get(hero, "life"), offset=0),
            self.emit("JTrue", cond=self.get(game, "paused"), offset=0),
            self.emit("JTrue", cond=self.call(664, game), offset=0),  # Game.hasCinematic
        ]
        # The stock selector resumes gameplay before disposal. Refuse a second
        # scroll even while the old selector is closing or not frontmost.
        screens = self.get(self.read_global(298, "ui.$Process"), "ALL")
        index, count, storage = self.constant(0), self.get(screens, "length"), self.get(screens, "array")
        selector_class = self.read_global(4538, "ui.$TierSelect")
        scan = self.emit("Label")
        done = self.emit("JSGte", a=index, b=count, offset=0)
        candidate = self.register(9)
        self.emit("GetArray", dst=candidate, array=storage, index=index)
        different = self.emit("JFalse", cond=self.call(6007, candidate, selector_class), offset=0)  # Std.is
        screen = self.register("ui.TierSelect")
        self.emit("UnsafeCast", dst=screen, src=candidate)
        end.append(self.emit("JFalse", cond=self.get(screen, "destroyed"), offset=0))
        self.jump_to(different, len(self.instructions))
        self.emit("Incr", dst=index)
        self.jump_to(self.emit("JAlways", offset=0), scan)
        self.jump_to(done, len(self.instructions))

        # The stock free selector also opens AnyUp without a world pickup.
        # Construct the same stock selector without running the pickup's
        # unrelated callbacks; the hero supplies the source position.
        item = self.call(552, self.literal("AnyUp"), self.none(552, 1))  # InventItem.fromItem
        selector = self.register("ui.TierSelect")
        self.emit("New", dst=selector)
        self.emit("Mov", dst=outcome, src=self.literal("outcome_unknown"))
        self.call(18952, selector, hero, hero, item)  # TierSelect constructor
        # Confirm the exact native modal, not the contents of its layout
        # array, which the stock resize callback builds and rebuilds.
        screen = self.frontmost_ui("ui.TierSelect", 4538, end)
        end.extend((
            self.emit("JNotEq", a=screen, b=selector, offset=0),
            self.emit("JTrue", cond=self.get(screen, "closing"), offset=0),
            self.emit("JFalse", cond=self.get(game, "paused"), offset=0),
        ))
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def refill_flasks(self, operation, heal, hud, outcome):
        other = self.emit("JNotEq", a=operation, b=self.constant(REFILL_FLASKS), offset=0)
        disabled = self.emit("JNull", reg=heal, offset=0)
        no_hud = self.emit("JNull", reg=hud, offset=0)
        capacity = self.call(13796, heal)  # Heal.get_maxHealings
        no_capacity = self.emit("JSGte", a=self.constant(0), b=capacity, offset=0)
        full = self.emit("JSGte", a=self.call(13794, heal), b=capacity, offset=0)
        self.call(13807, heal)  # Base Heal.onFountainRefill fills flask and updates HUD only.
        self.jump_to(full, len(self.instructions))
        still_low = self.emit("JSLt", a=self.call(13794, heal), b=capacity, offset=0)
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in (other, disabled, no_hud, no_capacity, still_low):
            self.jump_to(jump, len(self.instructions))

    def apply_field(self, name, value, hero, data, heal, hud, has_infection):
        if name in ("money", "cells", "debt"):
            # Native adders either reject negative values or clamp them to zero.
            add, subtract = {"money": (1976, 1977), "cells": (1982, 1983), "debt": (1979, 1980)}[name]
            current = self.get(hero if name == "cells" else data, name)
            unchanged = self.emit("JEq", a=value, b=current, offset=0)
            increase = self.emit("JSGt", a=value, b=current, offset=0)
            delta = self.register(3)
            self.emit("Sub", dst=delta, a=current, b=value)
            self.call(subtract, hero, delta, self.none(subtract, 2))
            done = self.emit("JAlways", offset=0)
            self.jump_to(increase, len(self.instructions))
            self.emit("Sub", dst=delta, a=value, b=current)
            self.call(add, hero, delta, self.none(add, 2))
            self.jump_to(done, len(self.instructions))
            self.jump_to(unchanged, len(self.instructions))
        elif name == "life":
            self.call(1991, hero, value, self.constant(0))  # setLifeAndRally
        elif name == "maxLife":
            # The stock setter keeps the health ratio and resizes the bar, which needs the HUD.
            no_hud = self.emit("JNull", reg=hud, offset=0)
            self.call(self.native(1957, "en.Hero.overrideMaxLife"), hero, value)
            self.call(1991, hero, self.get(hero, "life"), self.constant(0))  # Redraws the bar.
            self.jump_to(no_hud, len(self.instructions))
        elif name == "curseCounter":
            self.change_curse(hero, value)
        elif name == "extraJumps":
            # Zero-valued global means native. A finite cap of zero is valid.
            encoded = self.register(3)
            self.emit("Add", dst=encoded, a=value, b=self.constant(1))
            self.emit("SetGlobal", **{"global": self.jump_limit, "src": encoded})
            self.emit("SetGlobal", **{"global": self.jump_run, "src": self.get(data, "curRunId")})
        elif name == "heroInfection":
            disabled = self.emit("JFalse", cond=has_infection, offset=0)
            self.call(1944, hero, self.decimal(value), self.none(1944, 2))  # Hero.setInfection
            self.jump_to(disabled, len(self.instructions))
        elif name == "healings":
            disabled = self.emit("JNull", reg=heal, offset=0)
            count = self.call(13795, heal, value)  # Heal.set_healings
            no_hud = self.emit("JNull", reg=hud, offset=0)
            self.call(5327, hud, count, self.call(13796, heal))
            self.jump_to(no_hud, len(self.instructions))
            self.jump_to(disabled, len(self.instructions))
        elif name in SCROLL_ITEMS or name == "scrollFragments":
            self.set_scroll_count(hero, name, value)
        elif name == "gameTimeS":
            self.set(data, name, self.decimal(value))
        elif name == "stopGameTime":
            self.emit("SetField", obj=data, field=self.field(data, name)[0], src=self.boolean_from(value))
        elif name in self.feature_flags:
            self.emit("SetGlobal", **{"global": self.feature_flags[name], "src": self.boolean_from(value)})
            if name == "invisible":
                enabled = self.emit("JNotEq", a=value, b=self.constant(0), offset=0)
                self.remove_owned_invisibility(hero)
                self.jump_to(enabled, len(self.instructions))
        elif name in self.multiplier_slots:
            self.emit("SetGlobal", **{"global": self.multiplier_slots[name], "src": value})
        elif name == "cellsMultiplier":
            bonus = self.register(3)
            self.emit("Sub", dst=bonus, a=value, b=self.constant(1))
            self.emit("SetGlobal", **{"global": self.enemy_cell_bonus, "src": bonus})
        elif name in self.drop_chances:
            stored = self.register(3)
            self.emit("Add", dst=stored, a=value, b=self.constant(1))
            self.emit("SetGlobal", **{"global": self.drop_chances[name], "src": stored})
        else:
            raise ValueError(f"No Dead Cells live action for {name}")

    def disable_effects(self, operation, hero, data):
        other_action = self.emit("JNotEq", a=operation, b=self.constant(DISABLE_EFFECTS), offset=0)
        off = self.boolean_from(self.constant(0))
        for flag in self.feature_flags.values():
            self.emit("SetGlobal", **{"global": flag, "src": off})
        stock_multiplier = self.constant(DECIMAL_SCALE)
        for slot in self.multiplier_slots.values():
            self.emit("SetGlobal", **{"global": slot, "src": stock_multiplier})
        stock = self.constant(0)
        for slot in self.drop_chances.values():
            self.emit("SetGlobal", **{"global": slot, "src": stock})
        self.emit("SetGlobal", **{"global": self.enemy_cell_bonus, "src": stock})
        self.emit("SetGlobal", **{"global": self.jump_limit, "src": stock})
        self.metric_locks.clear(all_effects=True)
        self.emit("SetField", obj=data, field=self.field(data, "stopGameTime")[0], src=off)
        self.remove_owned_invisibility(hero)
        self.jump_to(other_action, len(self.instructions))

    def apply_preferences(self, operation, mask, packed_multipliers, packet, length, hero, data, outcome):
        other = self.emit("JNotEq", a=operation, b=self.constant(APPLY_PREFERENCES), offset=0)
        chance, cell_bonus = self.register(3), self.register(3)
        self.emit("UShr", dst=chance, a=mask, b=self.constant(BLUEPRINT_CHANCE_SHIFT))
        self.emit("And", dst=chance, a=chance, b=self.constant(DROP_CHANCE_MASK))
        self.emit("UShr", dst=cell_bonus, a=mask, b=self.constant(CELL_DROP_BONUS_SHIFT))
        end = [
            other,
            self.emit("JUGte", a=chance, b=self.constant(102), offset=0),
            self.emit("JUGte", a=cell_bonus, b=self.constant(CELL_DROP_MULTIPLIER_MAX), offset=0),
        ]
        end.append(self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size + 4), offset=0))
        loot = self.call(313, packet, self.constant(REQUEST_HEADER.size))  # Bytes.getI32
        end.append(self.emit("JUGte", a=loot, b=self.constant(1 << (FACTOR_LOCK_SHIFT + len(FACTOR_LOCKS))), offset=0))
        chances = {"blueprintDropChance": chance}
        for index, name in enumerate(LOOT_CHANCES):
            percent = self.register(3)
            self.emit("UShr", dst=percent, a=loot, b=self.constant(index * DROP_CHANCE_BITS))
            self.emit("And", dst=percent, a=percent, b=self.constant(DROP_CHANCE_MASK))
            end.append(self.emit("JUGte", a=percent, b=self.constant(102), offset=0))
            chances[name] = percent
        percentages = []
        minimum, maximum = self.constant(25), self.constant(300)
        for index, name in enumerate(PREFERENCE_MULTIPLIERS):
            if index:
                percent = self.register(3)
                self.emit("UShr", dst=percent, a=packed_multipliers, b=self.constant(index * PREFERENCE_MULTIPLIER_BITS))
            else:
                percent = packed_multipliers
            if index < len(PREFERENCE_MULTIPLIERS) - 1:
                masked = self.register(3)
                self.emit("And", dst=masked, a=percent, b=self.constant(PREFERENCE_MULTIPLIER_MASK))
                percent = masked
            percentages.append((name, percent))
            end.extend((
                self.emit("JSLt", a=percent, b=minimum, offset=0),
                self.emit("JSLt", a=maximum, b=percent, offset=0),
            ))
        for bit, name in enumerate(PREFERENCE_FLAGS):
            value = self.register(3)
            self.emit("And", dst=value, a=mask, b=self.constant(1 << bit))
            if name == "noMalaise":
                self.emit("SetGlobal", **{"global": self.no_malaise, "src": self.boolean_from(value)})
            else:
                self.apply_field(name, value, hero, data, None, None, None)
        for name, percent in percentages:
            self.apply_field(name, percent, hero, data, None, None, None)
            if name in FACTOR_LOCKS:
                self.metric_locks.factor(name, percent, loot)
        for name, encoded in chances.items():
            self.emit("SetGlobal", **{"global": self.drop_chances[name], "src": encoded})
        self.emit("SetGlobal", **{"global": self.enemy_cell_bonus, "src": cell_bonus})
        self.emit("Incr", dst=cell_bonus)
        self.metric_locks.factor("cellsMultiplier", cell_bonus, loot)
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        for jump in end:
            self.jump_to(jump, len(self.instructions))

    def set_malaise_immunity(self, operation, value, outcome):
        skip = self.emit("JNotEq", a=operation, b=self.constant(IMMUNE_MALAISE), offset=0)
        self.emit("SetGlobal", **{"global": self.no_malaise, "src": self.boolean_from(value)})
        self.emit("Mov", dst=outcome, src=self.literal("ok"))
        self.jump_to(skip, len(self.instructions))

    def guard_metric_owner(self, operation, target, packet, length, owner, heal):
        # Read a scoped token from the existing request word (plain edits) or
        # the four-byte suffix (run-lock commands). A stale request is a read,
        # not an invitation to acquire the new object's current value.
        scoped, stale, lock_owner = self.constant(0), self.constant(0), self.constant(0)
        for name in METRIC_OWNER_FIELDS:
            other = self.emit("JNotEq", a=operation, b=self.constant(EDITABLE[name][0]), offset=0)
            self.emit("Mov", dst=scoped, src=self.constant(1))
            missing = [self.emit("JNotEq", a=target, b=owner, offset=0)]
            if name == "healings":
                missing.append(self.emit("JNull", reg=heal, offset=0))
            valid = self.emit("JAlways", offset=0)
            for jump in missing:
                self.jump_to(jump, len(self.instructions))
            self.emit("Mov", dst=operation, src=self.constant(0))
            self.emit("Mov", dst=stale, src=self.constant(1))
            for jump in (other, valid):
                self.jump_to(jump, len(self.instructions))
        another = self.emit("JNotEq", a=operation, b=self.constant(SET_METRIC_LOCK), offset=0)
        for name in RUN_LOCKS:
            other = self.emit("JNotEq", a=target, b=self.constant(EDITABLE[name][0]), offset=0)
            self.emit("Mov", dst=scoped, src=self.constant(1))
            bad_length = self.emit("JNotEq", a=length, b=self.constant(REQUEST_HEADER.size + 4), offset=0)
            self.emit("Mov", dst=lock_owner, src=self.call(313, packet, self.constant(REQUEST_HEADER.size)))
            valid = self.emit("JEq", a=lock_owner, b=owner, offset=0)
            self.jump_to(bad_length, len(self.instructions))
            self.emit("Mov", dst=operation, src=self.constant(0))
            self.emit("Mov", dst=stale, src=self.constant(1))
            for jump in (other, valid):
                self.jump_to(jump, len(self.instructions))
        self.jump_to(another, len(self.instructions))
        return scoped, stale, lock_owner

    def confirm_metric_owner(self, scoped, game, hero, data, inventory, profile, run, req_seq):
        # A stock setter may call game code. Recheck rather than reporting
        # stale references as the receipt of a successful scoped mutation.
        other = self.emit("JEq", a=scoped, b=self.constant(0), offset=0)
        changed = [
            self.emit("JNotEq", a=game, b=self.get(self.read_global(429, "pr.$Game"), "ME"), offset=0),
            self.emit("JNotEq", a=hero, b=self.get(game, "hero"), offset=0),
            self.emit("JNotEq", a=data, b=self.get(game, "data"), offset=0),
            self.emit("JNotEq", a=inventory, b=self.get(hero, "inventory"), offset=0),
            self.emit("JNotEq", a=run, b=self.get(data, "curRunId"), offset=0),
        ]
        user = self.get(game, "user")
        changed.append(self.emit("JNull", reg=user, offset=0))
        changed.append(self.emit("JNotEq", a=profile, b=self.get(user, "itemMeta"), offset=0))
        unchanged = self.emit("JAlways", offset=0)
        for jump in changed:
            self.jump_to(jump, len(self.instructions))
        self.metric_locks.retire_owner()
        empty = self.register("String")
        self.emit("Null", dst=empty)
        # The existing bridge classifies a null completed READY receipt as
        # completed-unreadable: never confirm or replay the changed owner.
        self.emit("SetGlobal", **{"global": self.resp_text, "src": empty})
        self.emit("SetGlobal", **{"global": self.resp_status, "src": self.constant(DC_RESP_READY)})
        self.emit("SetGlobal", **{"global": self.resp_seq, "src": req_seq})
        self.skip("JAlways")
        for jump in (other, unchanged):
            self.jump_to(jump, len(self.instructions))

    def _emit_globals_intake(self):
        """Emit Boot.update request intake strictly through appended bridge globals."""
        frames = self.read_global(self.frame_count, 3)
        self.emit("Incr", dst=frames)
        self.emit("SetGlobal", **{"global": self.frame_count, "src": frames})

        game = self.get(self.read_global(429, "pr.$Game"), "ME")
        hero = self.register("en.Hero")
        data = self.register("tool.GameData")
        self.emit("Null", dst=hero)
        self.emit("Null", dst=data)
        no_pumps = [self.emit("JNull", reg=game, offset=0)]
        self.emit("Mov", dst=hero, src=self.get(game, "hero"))
        no_pumps.append(self.emit("JNull", reg=hero, offset=0))
        self.emit("Mov", dst=data, src=self.get(game, "data"))
        no_pumps.append(self.emit("JNull", reg=data, offset=0))
        self.maintain_invisibility(game, hero)
        for jump in no_pumps:
            self.jump_to(jump, len(self.instructions))
        self.metric_locks.maintain(hero, data)

        req_seq = self.read_global(self.req_seq, 3)
        previous = self.read_global(self.started_seq, 3)
        self.skip("JSGte", a=previous, b=req_seq)

        req_bytes = self.read_global(self.req_bytes, 14)
        length = self.read_global(self.req_len, 3)
        malformed_jumps = [
            self.emit("JNull", reg=req_bytes, offset=0),
            self.emit("JSLt", a=length, b=self.constant(REQUEST_HEADER.size), offset=0),
        ]
        waiting_jumps = [
            self.emit("JNull", reg=game, offset=0),
            self.emit("JNull", reg=hero, offset=0),
            self.emit("JNull", reg=data, offset=0),
        ]
        stage = self.get(hero, "_level")
        waiting_jumps.append(self.emit("JNull", reg=stage, offset=0))
        map_data = self.get(stage, "map")
        waiting_jumps.append(self.emit("JNull", reg=map_data, offset=0))
        inventory = self.get(hero, "inventory")
        waiting_jumps.append(self.emit("JNull", reg=inventory, offset=0))
        user = self.get(game, "user")
        waiting_jumps.append(self.emit("JNull", reg=user, offset=0))
        profile = self.get(user, "itemMeta")
        waiting_jumps.append(self.emit("JNull", reg=profile, offset=0))

        # Commit at-most-once execution BEFORE any mutation (Hard Rule 2).
        self.emit("SetGlobal", **{"global": self.started_seq, "src": req_seq})
        packet = self.register("haxe.io.Bytes")
        self.emit("New", dst=packet)
        self.emit("SetField", obj=packet, field=0, src=length)
        self.emit("SetField", obj=packet, field=1, src=req_bytes)
        header = tuple(self.call(313, packet, self.constant(offset)) for offset in range(0, REQUEST_HEADER.size, 4))
        return (
            game, hero, data, stage, map_data, inventory, user, profile,
            packet, length, header, req_seq, waiting_jumps, malformed_jumps,
        )

    def _emit_globals_reply(self, req_seq, text, waiting_jumps, malformed_jumps):
        """Publish the 82-token receipt or fast non-run/malformed status to bridge globals."""
        self.emit("SetGlobal", **{"global": self.resp_text, "src": text})
        self.emit("SetGlobal", **{"global": self.resp_status, "src": self.constant(DC_RESP_READY)})
        self.emit("SetGlobal", **{"global": self.resp_seq, "src": req_seq})
        self.skip("JAlways")

        empty_text = self.register("String")
        for status_code, jumps in ((DC_RESP_WAITING, waiting_jumps), (DC_RESP_MALFORMED, malformed_jumps)):
            for jump in jumps:
                self.jump_to(jump, len(self.instructions))
            if status_code == DC_RESP_WAITING:
                self.metric_locks.retire_owner()
            self.emit("SetGlobal", **{"global": self.started_seq, "src": req_seq})
            self.emit("Null", dst=empty_text)
            self.emit("SetGlobal", **{"global": self.resp_text, "src": empty_text})
            self.emit("SetGlobal", **{"global": self.resp_status, "src": self.constant(status_code)})
            self.emit("SetGlobal", **{"global": self.resp_seq, "src": req_seq})
            self.skip("JAlways")

    def install(self):
        install_malaise_guard(self.code, self.encode, self.no_malaise)
        self.install_hero_attack_guard()
        install_cell_investment_guards(self.code, self.encode, self.free_cell_investments, self.collector_completion)
        install_free_shop_purchases(
            self.code, self.encode, self.free_shop_purchases, self.waived_shop_booth, tIndex
        )
        install_no_skill_cooldown(self.code, self.encode, self.no_skill_cooldown)
        install_hit_knockback_guard(self.code, self.encode, self.no_knockback)
        multiplier = self.speed_multiplier(self.multiplier_slots["gameSpeed"])
        speed_op = self.function.ops[68]
        if speed_op.op != "ToSFloat" or speed_op.df["dst"].value != 22 or speed_op.df["src"].value != 15:
            raise ValueError("The supported game frame multiplier was not found.")
        self.function.ops[68] = self.encode("Mov", {"dst": 22, "src": multiplier})

        (
            game, hero, data, stage, map_data, inventory, user, profile,
            packet, length, (sequence, operation, argument, expected_run, expected_target),
            req_seq, waiting_jumps, malformed_jumps,
        ) = self._emit_globals_intake()
        token_sequence = req_seq
        profile_generation = self.profile_token(profile, token_sequence)
        has_infection = self.call(233, user)  # User.br_hasInfection
        run = self.get(data, "curRunId")
        same_run = self.emit("JEq", a=run, b=expected_run, offset=0)
        self.emit("Mov", dst=operation, src=self.constant(0))
        self.jump_to(same_run, len(self.instructions))

        heal = self.enabled_heal_skill(hero)
        metric_owner = self.metric_locks.observe_owner(hero, data, inventory, profile, run, token_sequence)
        scoped_metric, stale_metric, lock_owner = self.guard_metric_owner(
            operation, expected_target, packet, length, metric_owner, heal)
        hud = self.get(self.read_global(427, "ui.$HUD"), "ME")
        for name, (ordinal, _) in EDITABLE.items():
            next_action = self.emit("JNotEq", a=operation, b=self.constant(ordinal), offset=0)
            previous = self.metric_locks.before_edit(name)
            if name in PROFILE_EDITS:
                edit_profile(self, name, argument, user, profile, hero, has_infection)
            else:
                self.apply_field(name, argument, hero, data, heal, hud, has_infection)
            self.metric_locks.edited(name, argument, hero, inventory, previous)
            self.jump_to(next_action, len(self.instructions))

        identifier = self.register("String")
        self.emit("Null", dst=identifier)
        payload_end = [
            self.emit("JSGte", a=self.constant(REQUEST_HEADER.size), b=length, offset=0),
            self.emit("JEq", a=operation, b=self.constant(APPLY_PREFERENCES), offset=0),
            self.emit("JEq", a=operation, b=self.constant(SET_METRIC_LOCK), offset=0),
            self.emit("JEq", a=operation, b=self.constant(RESET_MUTATIONS), offset=0),
            self.emit("JEq", a=operation, b=self.constant(SET_GEAR_LEVEL), offset=0),
            self.emit("JEq", a=operation, b=self.constant(SET_GEAR_QUALITY), offset=0),
            self.emit("JEq", a=operation, b=self.constant(SPAWN_EQUIPMENT), offset=0),
            self.emit("JEq", a=operation, b=self.constant(REFORGE_AFFIXES), offset=0),
            self.emit("JEq", a=operation, b=self.constant(MAKE_LEGENDARY), offset=0),
            self.emit("JEq", a=operation, b=self.constant(0), offset=0),
        ]
        self.emit("Mov", dst=identifier, src=self.packet_string(packet, length))
        for jump in payload_end:
            self.jump_to(jump, len(self.instructions))

        self.disable_effects(operation, hero, data)
        outcome, detail = self.literal("blocked"), self.literal("-")
        self.apply_preferences(operation, argument, expected_target, packet, length, hero, data, outcome)
        self.metric_locks.command(operation, expected_target, argument, length, run, hero, inventory, outcome,
                                  lock_owner, metric_owner)
        self.confirm_metric_owner(scoped_metric, game, hero, data, inventory, profile, run, req_seq)
        fresh = self.emit("JEq", a=stale_metric, b=self.constant(0), offset=0)
        self.emit("Mov", dst=outcome, src=self.literal("stale_metric_owner"))
        self.jump_to(fresh, len(self.instructions))
        self.set_malaise_immunity(operation, argument, outcome)
        self.use_scroll(operation, argument, length, game, hero, hud, outcome)
        self.refill_flasks(operation, heal, hud, outcome)
        slots = self.observe_equipment(self.read_equipment(inventory), token_sequence)
        spawned, spawned_level = self.spawn_equipment(
            operation, packet, length, hero, stage, argument, expected_target, outcome, detail
        )
        self.edit_gear_level(operation, packet, length, hero, inventory, slots, argument, expected_target, outcome)
        self.edit_mutations(operation, identifier, game, hero, inventory, outcome)
        self.reset_mutations(operation, length, game, hero, inventory, data, outcome)
        self.edit_affixes(operation, identifier, packet, length, game, hero, inventory, slots, argument, expected_target,
                          outcome)
        wardrobe = appearance(self, hero, stage, user, operation, identifier, expected_target, token_sequence, outcome,
                              OUTFIT, HEAD, Reg)
        scene = self.edit_encounter(operation, identifier, game, hero, stage, map_data, argument, expected_target,
                                    outcome, detail)
        permanent_runes = self.grant_runes(
            operation, argument, profile_generation, expected_target, user, profile, inventory, hero, stage, hud, outcome
        )

        discover_blueprint(self, operation, argument, expected_target, profile_generation, game, user, profile,
                           hero, outcome, detail)
        collector = observe_collector(self, operation, identifier, argument, expected_target, profile_generation,
                                      user, profile, hero, stage, outcome, detail)

        separator = self.literal(RECEIPT_SEPARATOR)
        text = self.call(20, self.call(20, self.as_string(sequence), separator), self.as_string(run))
        jump_cap, jump_override = observe_extra_jumps(self, game, inventory, run)
        derived = {
            "extraJumps": jump_cap,
            "extraJumpsOverridden": jump_override,
            **permanent_runes,
            "bossStemCells": self.call(222, user),  # User.br_numGot, not the active difficulty.
            "recyclingLevel": self.call(5567, profile),  # ItemMetaManager.getRecycleCount
            "goldReservesLevel": self.call(5565, profile),  # ItemMetaManager.getMetaMoneyCount
        }
        for name, tier in FORGE_TIERS.items():
            cells = self.register(3)
            self.emit("ToInt", dst=cells, src=self.call(5578, profile, self.constant(tier)))
            derived[name] = cells
        for field in FIELDS:
            if field.name in derived:
                observed = self.as_string(derived[field.name])
            elif field.name == "heroInfection":
                observed = self.literal("-")
                disabled = self.emit("JFalse", cond=has_infection, offset=0)
                self.emit("Mov", dst=observed, src=self.as_string(self.get(data, field.name)))
                self.jump_to(disabled, len(self.instructions))
            elif field.name in SCROLL_ITEMS:
                observed = self.as_string(self.base_tier(inventory, self.literal(SCROLL_ITEMS[field.name])))
            elif field.name == "scrollFragments":
                # Hero.applyItemPickEffect counts QuarterUp inventory items to open the native scroll picker.
                observed = self.as_string(self.call(448, inventory, self.literal("QuarterUp")))
            elif field.name == "activeBossCells":
                observed = self.as_string(self.call(223, user))  # User.br_numActivated, including mode overrides.
            elif field.name == "healings":
                observed = self.literal("-")
                absent = self.emit("JNull", reg=heal, offset=0)
                self.emit("Mov", dst=observed, src=self.as_string(self.call(13794, heal)))
                self.jump_to(absent, len(self.instructions))
            elif field.name in self.feature_flags:
                observed = self.as_string(self.read_global(self.feature_flags[field.name], 7))
            elif field.name in self.multiplier_slots:
                observed = self.as_string(self.speed_multiplier(self.multiplier_slots[field.name]))
            elif field.name == "cellsMultiplier":
                multiplier = self.register(3)
                self.emit("Add", dst=multiplier, a=self.read_global(self.enemy_cell_bonus, 3), b=self.constant(1))
                observed = self.as_string(multiplier)
            elif field.name in self.drop_chances:
                percent = self.register(3)
                self.emit("Sub", dst=percent, a=self.read_global(self.drop_chances[field.name], 3), b=self.constant(1))
                observed = self.as_string(percent)
            else:
                owner = hero if field.name in ("cells", "life", "maxLife", "curseCounter") else data
                observed = self.as_string(self.get(owner, field.name))
            text = self.call(20, self.call(20, text, separator), observed)
        weapons = self.get(hero, "weaponsManager")
        equipment = []
        for slot, (item, token) in zip(EQUIPMENT_SLOTS, slots, strict=True):
            ammo = observe_ammunition(
                self, weapons, item, token, hud, operation, SET_AMMO[slot], expected_target, argument, outcome,
            ) if slot in SET_AMMO else self.literal("-")
            equipment.append(self.equipment_record(item, token, ammo, slot == "amulet"))
        observations = (
            spawned, self.as_string(spawned_level), outcome, detail,
            self.get(map_data, "id"), self.as_string(scene),
            *self.observe_area_mobs(game, stage),
            self.as_string(self.get(hero, "assistMapRevealed")),
            self.owned_dlc(),
            self.join_identifiers(self.call(431, inventory), item_kind=True),
            *equipment,
            self.observe_shop(game, hero, stage),
            collector,
            wardrobe,
            self.metric_locks.receipt(),
            self.call(20, self.literal("O,"), self.as_string(metric_owner)),
        )
        for observed in observations:
            text = self.call(20, self.call(20, text, separator), observed)
        assert req_seq is not None
        self._emit_globals_reply(req_seq, text, waiting_jumps, malformed_jumps)

        function = self.function
        for jump in self.return_jumps:
            self.jump_to(jump, len(self.instructions))
        function.ops[:0] = self.instructions
        function.debuginfo.value[:0] = [function.debuginfo.value[0]] * len(self.instructions)
        function.nops.value = len(function.ops)
        function.nregs.value = len(function.regs)


def _install_all_splices(code: Bytecode) -> tuple[LiveUpdate, list[int]]:
    """Apply Boot.update and every R-class behavior splice without mutating types."""
    function_indices = [
        code.functions.index(code.fn(identifier))
        for identifier in (
            6130, HERO_ADD_INFECTION, HERO_CAN_RECEIVE_ATTACK, HERO_ON_ACTIVE_SKILL,
            HERO_ON_DAMAGE, HEAL_FLASK_ON_END, *CELL_INVESTMENT_FUNCTIONS, *SHOP_PURCHASE_FUNCTIONS,
        )
    ]
    update = LiveUpdate(code)
    update.install()
    update.install_flask_charge_guard()
    function_indices.append(patch_air_jump(
        code, update.unlimited_jumps, update.jump_limit, update.jump_run, update.encode,
    ))
    function_indices.append(install_enemy_cell_drops(code, update.encode, update.enemy_cell_bonus))
    function_indices.extend(install_door_conditions(code, update.encode, update.ignore_door_conditions))
    # Install the later Hero.fixedUpdate seam first (LightningAoe, then movement).
    function_indices.extend(install_player_damage(
        code, update.encode, update.multiplier_slots["damageMultiplier"], code.add_i32(DECIMAL_SCALE).value,
        update.one_hit_kills, update.new_global(321, "secondaryAttackScope"),
    ))
    function_indices.extend(install_life_lock_guard(code, update.encode, update.health_lock))
    function_indices.extend(install_free_movement(
        code, update.encode, update.free_movement, update.multiplier_slots["movementSpeed"],
    ))
    function_indices.extend(install_rapid_fire(code, update.encode, update.rapid_fire))
    function_indices.extend(install_ammo_guards(code, update.encode, update.infinite_ammo))
    chances = update.drop_chances
    function_indices.extend(install_blueprint_drop(code, update.encode, chances["blueprintDropChance"], tIndex))
    function_indices.extend(install_equipment_drop(code, update.encode, chances["equipmentDropChance"]))
    function_indices.extend(install_food_drop(code, update.encode, chances["extraFoodDropChance"]))
    function_indices.extend(install_extra_gem_drop(code, update.encode, chances["extraGemDropChance"], tIndex))
    function_indices.extend(install_reveal_hidden(code, update.encode, update.reveal_hidden, update.reveal_tag))
    return update, list(dict.fromkeys(function_indices))


def _section_replacements(
    source: bytes,
    changed: bytes,
    base: dict[str, int],
    parsed: dict[str, int],
    spans: list[tuple[str, str]],
    whole_spans: tuple[tuple[str, str], ...] = (),
) -> list[list]:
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
    for first, last in whole_spans:
        start, end = (base[key] for key in (first, last))
        new_start, new_end = (parsed[key] for key in (first, last))
        replacements.append((start, end, changed[new_start:new_end]))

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


@dataclass(frozen=True)
class DirectOverlayBuild:
    """Slim HashLink 1.10 overlay bytes and C <-> HL contract metadata for #1722."""

    slim_bytes: bytes
    metadata: dict[str, Any]
    patches: list[list]


def build_direct_overlay(source: bytes) -> DirectOverlayBuild:
    """Emit a slim Direct in-process JIT overlay and verify every table invariant.

    Preserves ``ntypes``, ``nnatives``, ``nfunctions``, function order/findex/
    signatures, and all stock global types byte-for-byte.  Stubs unchanged
    function bodies and appends only ``ints``, ``strings``, and ``globals``.
    ``Boot.update`` (fn 6130) exchanges requests and 82-token receipts strictly
    through helper-owned appended globals with zero disk file I/O.
    """
    code = Bytecode.from_bytes(source)
    if code.serialise() != source:
        raise ValueError("The installed gameplay asset cannot be reconstructed exactly.")
    base = code.section_offsets.copy()
    stock_counts = {
        "version": code.version.value,
        "flags": code.flags.value,
        "nints": len(code.ints),
        "nfloats": len(code.floats),
        "nstrings": len(code.strings),
        "ntypes": len(code.types),
        "nglobals": len(code.global_types),
        "nnatives": len(code.natives),
        "nfunctions": len(code.functions),
        "nconstants": len(code.constants),
        "entrypoint": code.entrypoint.value,
    }
    stock_types_span = source[base["types"]:base["globals"]]
    stock_natives_span = source[base["natives"]:base["functions"]]
    stock_constants_span = source[base["constants"]:base["end"]]
    stock_global_types = [g.value for g in code.global_types]
    stock_fn_signatures = [(fn.findex.value, fn.type.value) for fn in code.functions]

    update, function_indices = _install_all_splices(code)
    patched_findexes = [code.functions[idx].findex.value for idx in function_indices]
    patched_set = set(patched_findexes)
    stubbed_count = code.stub_unchanged_functions(patched_set)

    # Verify zero disk file I/O or session path markers in Boot.update / strings.
    boot = code.fn(6130)
    for op in boot.ops:
        fun_operand = op.df.get("fun")
        if fun_operand is not None and fun_operand.value in FILE_IO_FINDEXES:
            raise ValueError(f"Direct Boot.update must not call disk file I/O function {fun_operand.value}.")
    for text in code.strings[stock_counts["nstrings"]:]:
        if SESSION_PLACEHOLDER in text:
            raise ValueError("Direct overlay must not append SESSION_PLACEHOLDER disk paths.")

    slim_bytes = code.serialise()
    reparsed = Bytecode.from_bytes(slim_bytes)
    parsed = reparsed.section_offsets

    # Enforce strict in-process HL 1.10 hot-patch invariants.
    if (
        reparsed.version.value != stock_counts["version"]
        or reparsed.flags.value != stock_counts["flags"]
        or len(reparsed.floats) != stock_counts["nfloats"]
        or len(reparsed.types) != stock_counts["ntypes"]
        or len(reparsed.natives) != stock_counts["nnatives"]
        or len(reparsed.functions) != stock_counts["nfunctions"]
        or len(reparsed.constants) != stock_counts["nconstants"]
        or reparsed.entrypoint.value != stock_counts["entrypoint"]
    ):
        raise ValueError("Slim Direct overlay altered forbidden HashLink header counts.")
    if slim_bytes[parsed["types"]:parsed["globals"]] != stock_types_span:
        raise ValueError("Slim Direct overlay mutated stock HashLink types.")
    if slim_bytes[parsed["natives"]:parsed["functions"]] != stock_natives_span:
        raise ValueError("Slim Direct overlay mutated stock HashLink natives.")
    if slim_bytes[parsed["constants"]:parsed["end"]] != stock_constants_span:
        raise ValueError("Slim Direct overlay mutated stock HashLink constants.")
    if [g.value for g in reparsed.global_types[:stock_counts["nglobals"]]] != stock_global_types:
        raise ValueError("Slim Direct overlay mutated stock global types.")
    if [(fn.findex.value, fn.type.value) for fn in reparsed.functions] != stock_fn_signatures:
        raise ValueError("Slim Direct overlay altered function order, findexes, or signatures.")
    for fn in reparsed.functions:
        if fn.findex.value in patched_set:
            if not fn.ops:
                raise ValueError(f"Patched function {fn.findex.value} has an empty body.")
        elif fn.ops or fn.regs:
            raise ValueError(f"Unchanged function {fn.findex.value} was not stubbed.")

    # Build the complete appended globals inventory for #1722 (near-address
    # allocation, hl_add_root registration, and bridge slot verification).
    appended_globals = []
    stock_nglobals = stock_counts["nglobals"]
    for index in range(stock_nglobals, len(reparsed.global_types)):
        type_index = reparsed.global_types[index].value
        type_kind = reparsed.types[type_index].kind
        relative = index - stock_nglobals
        name = update.global_names.get(index, f"spliceGlobal_{relative}")
        appended_globals.append({
            "globalIndex": index,
            "relativeIndex": relative,
            "name": name,
            "typeIndex": type_index,
            "typeKind": type_kind,
            "typeKindName": TYPE_KIND_NAMES[type_kind],
            "gcRoot": type_kind >= HBYTES,
        })

    # Verify the first 8 appended globals match the pinned C <-> HL bridge ABI.
    if len(appended_globals) < len(DIRECT_BRIDGE_GLOBALS):
        raise ValueError("Direct overlay is missing C <-> HL bridge globals.")
    for offset, (expected_name, expected_type, _) in enumerate(DIRECT_BRIDGE_GLOBALS):
        entry = appended_globals[offset]
        expected_type_index = update.types[expected_type] if isinstance(expected_type, str) else expected_type
        if entry["name"] != expected_name or entry["typeIndex"] != expected_type_index:
            raise ValueError(f"Direct bridge global +{offset} mismatch: {entry!r}")

    # Byte-patch recipe from stock hlboot.dat -> slim_bytes (replace the
    # functions section in one contiguous span so stubbing is instant).
    spans = [
        ("nints", "nfloats"), ("nstrings", "ntypes"), ("nglobals", "nnatives"),
        ("ints", "floats"), ("globals", "natives"),
    ]
    patches = _section_replacements(
        source, slim_bytes, base, parsed, spans, whole_spans=(("functions", "constants"),)
    )

    metadata: dict[str, Any] = {
        "abiVersion": DIRECT_OVERLAY_ABI_VERSION,
        "sourceSHA256": hashlib.sha256(source).hexdigest(),
        "overlaySHA256": hashlib.sha256(slim_bytes).hexdigest(),
        "sourceSize": len(source),
        "overlaySize": len(slim_bytes),
        "stockCounts": stock_counts,
        "appendedCounts": {
            "ints": len(reparsed.ints) - stock_counts["nints"],
            "strings": len(reparsed.strings) - stock_counts["nstrings"],
            "globals": len(reparsed.global_types) - stock_counts["nglobals"],
            "gcRootGlobals": sum(1 for item in appended_globals if item["gcRoot"]),
        },
        "patchedFindexes": patched_findexes,
        "patchedCount": len(patched_findexes),
        "stubbedCount": stubbed_count,
        "bridgeGlobals": appended_globals[:len(DIRECT_BRIDGE_GLOBALS)],
        "appendedGlobals": appended_globals,
    }
    return DirectOverlayBuild(slim_bytes=slim_bytes, metadata=metadata, patches=patches)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("gameplay_asset", type=Path)
    parser.add_argument("--direct-hl", type=Path, help="Write the slim Direct HashLink 1.10 overlay (.hl).")
    parser.add_argument("--direct-manifest", type=Path, help="Write Direct overlay metadata + patch recipe JSON.")
    args = parser.parse_args()
    if not (args.direct_hl or args.direct_manifest):
        parser.error("Specify --direct-hl or --direct-manifest.")
    raw = args.gameplay_asset.read_bytes()
    module = ROOT / "Modules" / "deadcells"
    build = json.loads((module / "module.json").read_text())["supportedBuild"]
    fingerprint = hashlib.sha256(args.gameplay_asset.with_name("deadcells").read_bytes()).hexdigest()
    if fingerprint != build["originalExecutableSHA256"]:
        raise ValueError("Use the installed Dead Cells build declared by the module.")
    result = build_direct_overlay(raw)
    if args.direct_hl:
        args.direct_hl.write_bytes(result.slim_bytes)
    if args.direct_manifest:
        payload = {**result.metadata, "patches": result.patches}
        args.direct_manifest.write_text(json.dumps(payload, indent=2) + "\n")


if __name__ == "__main__":
    main()
