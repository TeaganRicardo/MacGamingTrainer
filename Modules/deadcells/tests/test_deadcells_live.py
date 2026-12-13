"""Check live observations and timeouts with disposable request files."""

from __future__ import annotations

import base64
import hashlib
import itertools
import json
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError, GameAdapterContext  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from games.deadcells.adapter import DeadCellsAdapter, DESIRED_DEFAULTS  # noqa: E402
from games.deadcells.runtime import session as live  # noqa: E402
from games.deadcells.runtime.fields import (  # noqa: E402
    ADD_AFFIX, ADD_MUTATION, ADD_SCROLL, REMOVE_AFFIX, APPLY_PREFERENCES, DISABLE_EFFECTS, EDITABLE, FIELDS,
    REFILL_FLASKS, REFRESH_SHOP, IMMUNE_MALAISE, PROGRESSION_FIELDS, REMOVE_MUTATION, REQUEST_HEADER, SCROLL_ITEMS, SESSION_PLACEHOLDER,
    ACTIVATE_TELEPORTERS, TAKE_EXIT, SET_GEAR_LEVEL, SPAWN_EQUIPMENT, GRANT_RUNE, PERMANENT_RUNES, PREFERENCE_FLAGS, RESTOCK_SHOP, OUTFIT, HEAD,
    COLLECTOR_COMPLETE, DISCOVERABLE_BLUEPRINTS, DISCOVER_BLUEPRINT,
    PREFERENCE_MULTIPLIERS, PREFERENCE_MULTIPLIER_BITS, PREFERENCE_MULTIPLIER_MASK,
    BLUEPRINT_CHANCE_SHIFT, DROP_CHANCE_MASK, CELL_DROP_BONUS_SHIFT, DROP_CHANCES, LOOT_CHANCES,
    MAKE_LEGENDARY, SET_AMMO,
)


class GameFixture:
    def __init__(self, directory):
        self.directory = directory
        self.accepting = True
        self.pid = 1234
        self.sequence = 0
        self.run_id = 12
        self.operations = []
        self.preferences = {}
        self.confirm_preferences = True
        self.drop_preferences_receipt = False
        self.receipt_overrides = {}
        self.packed_multipliers = None
        self.malaise = "-"
        self.immune_malaise = False
        self.confirm_immunity = True
        self.mutations = []
        self.profile_generation = 41
        self.owned_runes = set()
        self.active_runes = set()
        self.confirm_rune_inventory = True
        self.rune_grants = []
        self.progression = dict(bossStemCells=4, forgeInvestedPlus=88, forgeInvestedPlusPlus=26,
                                forgeInvestedS=7, recyclingLevel=2, goldReservesLevel=3)
        self.run_counters = dict(scrollFragments=3, activeBossCells=2)
        self.scene = 35
        self.biome = "PrisonStart"
        self.remaining_enemies = 23
        self.total_enemies = 43
        self.token = 2
        self.affixes = []
        self.money = 7
        self.apply_money = False
        self.money_limit = 99_999_999
        self.tiers = dict.fromkeys(SCROLL_ITEMS, 1)
        self.timer = 7.0
        self.scroll_open = False
        self.can_open_scroll = True
        self.flasks = 1
        self.unlimited_flasks = False
        self.no_knockback = False
        self.confirm_knockback = True
        self.one_hit = False
        self.confirm_one_hit = True
        self.invisibility_armed = False
        self.flask_capacity = 3
        self.heal_skill = True
        self.shop_present = False
        self.shop_uses = 2
        self.shop_price = 3
        self.gear = {0: ["QuickSword", 2, 2], 5: ["BeginnerBow", 3, 3]}
        self.gear_calls = []
        self.gear_result_uncertain = False
        self.equipment = {}
        self.spawn_outcome = "ok"
        self.spawn_receipt = None
        self.appearance_generation = 61
        self.current_outfit = "SkinBase"
        self.outfit_calls = []
        self.confirm_outfit = True
        self.current_head = "BaseFlame"
        self.head_calls = []
        self.legendary_calls = []
        self.legendary_receipt = None
        self.confirm_head = True
        self.collector_menu = None
        self.collector_item = "QuickSword"
        self.collector_cost = 20
        self.collector_invested = 3
        self.collector_purchased = False
        self.collector_unlocked_prerequisite = True
        self.collector_confirm = True
        self.collector_actions = []
        self.discoverable_ids = {"IceShield", "Whip"}
        self.discovered_ids = set()
        self.held_blueprints = set()
        self.blueprint_actions = []
        self.blueprint_ack = None

    def choose_scroll(self, tier):
        assert self.scroll_open, "The game has not opened a scroll"
        self.tiers[tier] += 1
        self.scroll_open = False

    def finish_stock_flask(self, *, cancelled=False):
        if not cancelled and self.flasks > 0 and not self.unlimited_flasks:
            self.flasks -= 1

    def poll(self):
        path = self.directory / "request"
        if self.accepting and path.is_file():
            receipt = self.exchange(path.read_bytes())
            if receipt is not None:
                (self.directory / "response").write_text(receipt, encoding="ascii")
        return None

    def exchange(self, packet):
        if self.accepting:
            sequence, operation, value, requested_run, target = REQUEST_HEADER.unpack_from(packet)
            if sequence > self.sequence:
                self.sequence = sequence
                outcome = detail = "-"
                spawned, spawned_level = "-", "0"
                payload = packet[REQUEST_HEADER.size:]
                identifier = "" if operation in (SET_GEAR_LEVEL, SPAWN_EQUIPMENT, APPLY_PREFERENCES) else payload.decode("ascii")
                if operation == 0 or requested_run == self.run_id:
                    self.operations.append((operation, value))
                    if operation in (0, DISCOVER_BLUEPRINT):
                        choices = self.discoverable_ids - self.discovered_ids - self.held_blueprints
                        if operation == 0:
                            detail = "-" + "".join("," + row for row in sorted(choices))
                        elif target != self.profile_generation:
                            outcome = "stale_profile"
                        elif value == -1:
                            outcome, detail = "ok", "-" + "".join("," + row for row in sorted(choices))
                        elif 0 <= value < len(DISCOVERABLE_BLUEPRINTS) and DISCOVERABLE_BLUEPRINTS[value] in choices:
                            blueprint = DISCOVERABLE_BLUEPRINTS[value]
                            self.discovered_ids.add(blueprint)
                            self.blueprint_actions.append(blueprint)
                            outcome, detail = "ok", self.blueprint_ack or blueprint
                        else:
                            outcome = "blocked"
                    if operation == COLLECTOR_COMPLETE:
                        if value != self.profile_generation:
                            outcome = "stale_profile"
                        elif target != self.collector_menu or identifier != self.collector_item:
                            outcome = "stale_scene"
                        elif self.collector_purchased or not self.collector_unlocked_prerequisite:
                            outcome = "blocked"
                        else:
                            self.collector_actions.append(identifier)
                            if self.collector_confirm:
                                self.collector_purchased = True
                                self.collector_invested = 0
                            outcome, detail = "ok", identifier
                    for stat in self.tiers:
                        if operation == EDITABLE[stat][0]:
                            self.tiers[stat] = value
                    if operation == EDITABLE["scrollFragments"][0]:
                        self.run_counters["scrollFragments"] = value
                    if operation == EDITABLE["gameTimeS"][0]:
                        self.timer = value / 100
                    if operation in SET_AMMO.values():
                        slot = list(SET_AMMO.values()).index(operation)
                        fields = self.equipment[slot].split(":")
                        outcome = "stale_item"
                        if int(fields[0]) == target:
                            capacity = int(fields[5].split(",")[1])
                            if 0 <= value <= capacity:
                                fields[5] = f"{value},{capacity}"
                                self.equipment[slot] = ":".join(fields)
                                outcome = "ok"
                    if operation == EDITABLE["money"][0] and self.apply_money:
                        self.money = min(value, self.money_limit)
                    if operation == APPLY_PREFERENCES:
                        self.preferences = {field: str(bool(value & (1 << bit))).lower()
                                            for bit, field in enumerate(PREFERENCE_FLAGS)}
                        self.packed_multipliers = target
                        for slot, field in enumerate(PREFERENCE_MULTIPLIERS):
                            value_at_slot = (target >> (slot * PREFERENCE_MULTIPLIER_BITS)) & PREFERENCE_MULTIPLIER_MASK
                            self.preferences[field] = str(value_at_slot / 100)
                        self.preferences["blueprintDropChance"] = str(
                            ((value >> BLUEPRINT_CHANCE_SHIFT) & DROP_CHANCE_MASK) - 1
                        )
                        self.preferences["cellsMultiplier"] = str((value >> CELL_DROP_BONUS_SHIFT) + 1)
                        loot, = struct.unpack("<i", payload)
                        for slot, field in enumerate(LOOT_CHANCES):
                            self.preferences[field] = str(((loot >> (7 * slot)) & 127) - 1)
                        if self.drop_preferences_receipt:
                            return None
                        if not self.confirm_preferences:
                            self.preferences["movementSpeed"] = "1.0"
                        outcome = "ok"
                    if operation == EDITABLE["extraJumps"][0]:
                        self.run_counters["extraJumps"] = value
                    if operation == EDITABLE["cellsMultiplier"][0]:
                        self.preferences["cellsMultiplier"] = str(value)
                    for field in DROP_CHANCES:
                        if operation == EDITABLE[field][0]:
                            self.preferences[field] = str(value)
                    for field in ("movementSpeed", "damageMultiplier"):
                        if operation == EDITABLE[field][0]:
                            self.preferences[field] = str(value / 100)
                    for field in ("freeMovement", "ignoreDoorConditions", "revealHidden"):
                        if operation == EDITABLE[field][0]:
                            self.preferences[field] = str(bool(value)).lower()
                    if operation == IMMUNE_MALAISE:
                        if self.confirm_immunity:
                            self.immune_malaise = bool(value)
                        outcome = "ok"
                    if operation == DISABLE_EFFECTS:
                        self.immune_malaise = False
                        self.preferences.clear()
                    if operation == ADD_SCROLL:
                        assert value == target == 0 and not payload
                        if self.can_open_scroll and not self.scroll_open:
                            self.scroll_open = True
                            outcome = "ok"
                        else:
                            outcome = "scroll_unavailable"
                    if operation == EDITABLE["invisible"][0]:
                        self.invisibility_armed = bool(value)
                    if operation == EDITABLE["unlimitedFlasks"][0]:
                        self.unlimited_flasks = bool(value)
                    if operation == DISABLE_EFFECTS:
                        self.unlimited_flasks = False
                        self.invisibility_armed = False
                        self.no_knockback = False
                    if operation == EDITABLE["oneHitKills"][0] and self.confirm_one_hit:
                        self.one_hit = bool(value)
                    if operation == DISABLE_EFFECTS:
                        self.one_hit = False
                    if operation == EDITABLE["noKnockback"][0] and self.confirm_knockback:
                        self.no_knockback = bool(value)
                    if operation == REFILL_FLASKS:
                        outcome = "ok" if self.heal_skill else "blocked"
                        if self.heal_skill:
                            self.flasks = max(self.flasks, self.flask_capacity)
                    if operation == SET_GEAR_LEVEL:
                        outcome = "stale_item"
                        item = self.gear.get(value)
                        token = self.token if value == 0 else item[1] if item else None
                        if item is not None and target == token:
                            level, = struct.unpack("<i", payload)
                            self.gear_calls.append((value, target, level))
                            item[2] = level
                            outcome = "outcome_unknown" if self.gear_result_uncertain else "ok"
                    if operation == ADD_MUTATION:
                        self.mutations.append(identifier)
                        outcome = "ok"
                    elif operation == REMOVE_MUTATION:
                        self.mutations.remove(identifier)
                        outcome = "ok"
                    elif operation in (ADD_AFFIX, REMOVE_AFFIX):
                        outcome = "stale_item"
                        if target == self.token:
                            outcome = "ok"
                            if operation == ADD_AFFIX:
                                self.affixes.append(identifier)
                            else:
                                self.affixes.remove(identifier)
                    elif operation == SPAWN_EQUIPMENT:
                        quality, = struct.unpack_from("<i", payload)
                        identifier = payload[4:].decode("ascii")
                        self.spawn_receipt = (requested_run, target, identifier, value, quality)
                        if self.scene != target:
                            outcome = "stale_scene"
                        elif self.spawn_outcome in ("ok", "wrong_quality", "ok_no_change"):
                            if self.spawn_outcome != "ok_no_change":
                                spawned, spawned_level = identifier, str(value)
                                detail = str(quality) if self.spawn_outcome == "ok" else "0"
                            outcome = "ok"
                        else:
                            outcome = self.spawn_outcome
                    elif operation == MAKE_LEGENDARY:
                        outcome = "stale_item"
                        if value == 0 and target == self.token:
                            self.legendary_calls.append((value, target))
                            self.equipment[0] = self.legendary_receipt or f"{self.token}:QuickSword:2:Legendary,Colorless:-:-"
                            outcome = "ok"
                    elif operation == GRANT_RUNE:
                        if target != self.profile_generation:
                            outcome = "stale_profile"
                        else:
                            rune = PERMANENT_RUNES[value]
                            if rune in self.owned_runes or rune in self.active_runes:
                                outcome = "blocked"
                            else:
                                self.rune_grants.append((requested_run, target, rune))
                                self.owned_runes.add(rune)
                                if self.confirm_rune_inventory:
                                    self.active_runes.add(rune)
                                outcome = "ok"
                    elif operation == RESTOCK_SHOP:
                        if target != self.scene:
                            outcome = "stale_scene"
                        else:
                            outcome, detail = self.restock_result
                    elif operation in (OUTFIT, HEAD):
                        outfit = operation == OUTFIT
                        outcome = "outfit_unavailable" if outfit else "head_unavailable"
                        if target == self.appearance_generation:
                            calls = self.outfit_calls if outfit else self.head_calls
                            calls.append((requested_run, target, identifier))
                            if outfit and self.confirm_outfit:
                                self.current_outfit = identifier
                            if not outfit and self.confirm_head:
                                self.current_head = identifier
                            self.appearance_generation += 1
                            outcome = "ok"
                    elif operation == REFRESH_SHOP:
                        outcome = "stale_scene"
                        if target == self.scene:
                            outcome = "shop_unavailable"
                            if self.shop_present and self.shop_uses > 0 and self.money >= self.shop_price:
                                before = self.shop_uses
                                self.money -= self.shop_price
                                self.shop_uses -= 1
                                outcome, detail = "ok", f"{before},{self.shop_uses}"
                    elif operation == ACTIVATE_TELEPORTERS:
                        assert not payload
                        outcome, detail = ("ok", "2") if target == self.scene else ("stale_scene", "-")
                    elif operation == TAKE_EXIT:
                        outcome = "stale_scene"
                        if target == self.scene:
                            if identifier == "T_Courtyard":
                                outcome, detail = "ok", identifier
                            else:
                                outcome = "exit_unavailable"
                rune_fields = {
                    f"{rune}.{key}": active
                    for rune in PERMANENT_RUNES
                    for key, active in (
                        ("owned", rune in self.owned_runes), ("active", rune in self.active_runes),
                        ("available", rune not in (self.owned_runes | self.active_runes)),
                    )
                }
                observations = [
                    self.preferences[field.name] if field.name in self.preferences else
                    "-1" if field.name in DROP_CHANCES else
                    "1" if field.name in ("movementSpeed", "damageMultiplier", "cellsMultiplier") else
                    self.malaise if field.name == "heroInfection" else
                    str(self.immune_malaise).lower() if field.name == "noMalaise" else
                    str(self.money) if field.name == "money" else
                    str(self.timer) if field.name == "gameTimeS" else
                    str(self.tiers[field.name]) if field.name in self.tiers else
                    str(self.progression[field.name]) if field.name in self.progression else
                    str(self.run_counters[field.name]) if field.name in self.run_counters else
                    str(self.profile_generation) if field.name == "runeProfileGeneration" else
                    str(rune_fields[field.name]).lower() if field.name in rune_fields else
                    str(self.flasks) if field.name == "healings" else
                    str(self.unlimited_flasks).lower() if field.name == "unlimitedFlasks" else
                    str(self.no_knockback).lower() if field.name == "noKnockback" else
                    str(self.one_hit).lower() if field.name == "oneHitKills" else
                    str(self.invisibility_armed).lower() if field.name == "invisible" else
                    ("false" if field.kind == "boolean" else "7")
                    for field in FIELDS
                ]
                compatible = ["FireDamage", "Pierce", "-"][len(self.affixes)]
                current = (
                    f"{self.token}:{self.gear[0][0]}:{self.gear[0][2]}:-{''.join(',' + affix for affix in self.affixes)}:-:-:{compatible}"
                    if 0 in self.gear else "-"
                )
                backpack = f"{self.gear[5][1]}:{self.gear[5][0]}:{self.gear[5][2]}:-:-:-" if 5 in self.gear else "-"
                collector = "-" if self.collector_menu is None else ",".join((
                    str(self.collector_menu), self.collector_item, str(self.collector_cost), str(self.collector_invested),
                    str(self.collector_purchased).lower(),
                    str(not self.collector_purchased and self.collector_unlocked_prerequisite).lower(),
                ))
                wardrobe = f"{self.appearance_generation},{self.current_outfit},{self.current_head}"
                outcome, detail = self.receipt_overrides.get(operation, (outcome, detail))
                return " ".join([
                    str(sequence), str(self.run_id), *observations, spawned, spawned_level, outcome, detail,
                    self.biome, str(self.scene), str(self.remaining_enemies), str(self.total_enemies),
                    "false", "-,TheBadSeed",
                    ",".join(self.mutations) or "-",
                    *(self.equipment.get(index, initial) for index, initial in enumerate(
                        (current, "-", "-", "-", "-", backpack)
                    )),
                    "true" if self.shop_present and self.shop_uses > 0 else "false", collector, wardrobe,
                ])
        return None


class DeadCellsLiveTests(unittest.TestCase):

    def test_launch_loads_only_the_separate_asset_and_exchanges_real_child_receipts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            install = root / "installed-game"
            install.mkdir()
            mailbox = root / "mailbox"
            mailbox.mkdir()
            module = root / "manifest"
            module.mkdir()
            executable = install / "fixture"
            executable.write_bytes(b"placeholder executable")
            original = install / "hlboot.dat"
            original.write_bytes(b"the base asset")
            manifest = {
                "steamAppId": "588650",
                "supportedBuild": {
                    "architecture": "x86_64",
                    "steamBuildID": "fixture",
                    "originalExecutableSHA256": hashlib.sha256(executable.read_bytes()).hexdigest(),
                },
            }
            (module / "module.json").write_text(json.dumps(manifest), encoding="utf-8")
            recipe = module / "recipe.json"
            marker = "/" + "x" * (len(str(mailbox)) - 1)
            recipe.write_text(json.dumps({
                "sourceSHA256": hashlib.sha256(original.read_bytes()).hexdigest(),
                "patches": [[14, 14, base64.b64encode(marker.encode()).decode()]],
            }), encoding="utf-8")
            context = SimpleNamespace(module_dir=module, process_name="fixture", executable_path_suffix="",
                                      bundle_identifier="")
            session = live.DeadCellsLiveSession(context, install)
            launch_child = subprocess.Popen
            launched = []

            def launch_fixture(args, **kwargs):
                assert args[:3] == ["/usr/bin/arch", "-x86_64", str(executable)]
                asset = Path(args[3])
                assert asset.parent == mailbox
                assert asset.read_bytes() == original.read_bytes() + str(mailbox).encode()
                assert kwargs["cwd"] == install
                assert kwargs["env"]["SteamAppId"] == kwargs["env"]["SteamGameId"] == "588650"
                process = launch_child([sys.executable, "-B", __file__, "--fixture", str(mailbox)], cwd=root)
                launched.append(process)
                return process

            try:
                with (
                    patch.object(live, "_LIVE_BOOT_RECIPE", recipe),
                    patch.object(live, "SESSION_PLACEHOLDER", marker),
                    patch.object(live, "target_process_running", return_value=False),
                    patch.object(live.sys, "platform", "darwin"),
                    patch.object(live.tempfile, "mkdtemp", return_value=str(mailbox)),
                    patch.object(live.subprocess, "Popen", side_effect=launch_fixture),
                ):
                    self.assertEqual(session.build_check()[0], True)
                    self.assertEqual(session.launch()["phase"], "waiting")
                deadline = time.monotonic() + 3
                while not (mailbox / "fixture-ready").is_file() and time.monotonic() < deadline:
                    time.sleep(0.025)
                initial = session.state()
                self.assertEqual(initial["phase"], "ready")
                self.assertEqual(initial["pid"], launched[0].pid)
                initial_money = next(row["value"] for row in initial["rows"] if row["id"] == "money")
                self.assertEqual(initial_money, 7)
                receipt = session.change("money", 723)
                self.assertEqual(next(row["value"] for row in receipt["rows"] if row["id"] == "money"), 723)
                scroll = session.add_scroll()
                self.assertEqual(next(row["value"] for row in scroll["rows"] if row["id"] == "survivalTier"), 1)
                with self.assertRaises(AdapterError) as error:
                    session.add_scroll()
                self.assertEqual(error.exception.code, "scroll_unavailable")
                refill = session.refill_flasks()
                self.assertEqual(next(row["value"] for row in refill["rows"] if row["id"] == "healings"), 3)
                flask = session.change("unlimitedFlasks", True)
                self.assertEqual({row["id"]: row["value"] for row in flask["rows"]}["unlimitedFlasks"], True)
                shop = session.refresh_shop(initial["encounter"]["sceneId"])
                self.assertEqual(shop["shopReroll"], {"previousUses": 2, "remainingUses": 1})
                self.assertEqual(next(row["value"] for row in shop["rows"] if row["id"] == "money"), 720)
                gear = session.set_gear_level("backpack", 3, 7)
                self.assertEqual([(item["slot"], item["level"]) for item in gear["loadout"]], [("weapon1", 2), ("backpack", 7)])
                self.assertEqual(original.read_bytes(), b"the base asset")
                self.assertEqual(executable.read_bytes(), b"placeholder executable")
            finally:
                for process in launched:
                    process.terminate()
                    process.wait(timeout=5)
                session.close()
            self.assertFalse(mailbox.exists())


    def test_scroll_opens_one_native_choice_and_refuses_until_it_is_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            session.state()

            game.can_open_scroll = False
            with self.assertRaises(AdapterError) as error:
                session.add_scroll()
            self.assertEqual(error.exception.code, "scroll_unavailable")
            self.assertFalse(game.scroll_open)

            game.can_open_scroll = True
            opened = session.add_scroll()
            self.assertEqual(
                {row["id"]: (row["value"], row["editable"]) for row in opened["rows"] if row["id"] in SCROLL_ITEMS},
                dict.fromkeys(SCROLL_ITEMS, (1, True)),
            )
            self.assertTrue(game.scroll_open)

            with self.assertRaises(AdapterError) as error:
                session.add_scroll()
            self.assertEqual(error.exception.code, "scroll_unavailable")
            self.assertEqual(game.tiers, dict.fromkeys(SCROLL_ITEMS, 1))

            game.choose_scroll("tacticTier")
            opened_again = session.add_scroll()
            self.assertEqual(
                {row["id"]: row["value"] for row in opened_again["rows"] if row["id"] in SCROLL_ITEMS},
                {"tacticTier": 2, "brutalityTier": 1, "survivalTier": 1},
            )
            self.assertTrue(game.scroll_open)
            self.assertEqual(game.operations, [(0, 0), *[(ADD_SCROLL, 0)] * 4])

    def test_refill_uses_reported_capacity_and_refuses_when_no_skill_is_enabled(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            session.state()
            game.flask_capacity = 5
            receipt = session.refill_flasks()
            self.assertEqual(next(row["value"] for row in receipt["rows"] if row["id"] == "healings"), 5)
            game.heal_skill = False
            with self.assertRaises(AdapterError) as error:
                session.refill_flasks()
            self.assertEqual(error.exception.code, "blocked")
            self.assertEqual(game.flasks, 5)
            self.assertEqual(game.operations, [(0, 0), (REFILL_FLASKS, 0), (REFILL_FLASKS, 0)])

    def test_unlimited_flask_toggle_preserves_charges_on_completion_and_disables_cleanly(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game

            def charges_and_flag(reply):
                rows = {row["id"]: row["value"] for row in reply["rows"]}
                return rows["healings"], rows["unlimitedFlasks"]

            self.assertEqual(charges_and_flag(session.state()), (1, False))
            self.assertEqual(charges_and_flag(session.change("unlimitedFlasks", True)), (1, True))
            self.assertEqual(game.operations[-1], (126, 1))
            game.finish_stock_flask()
            game.finish_stock_flask()
            self.assertEqual(charges_and_flag(session.state()), (1, True))
            self.assertEqual(charges_and_flag(session.disable_effects()), (1, False))
            game.finish_stock_flask(cancelled=True)
            self.assertEqual(charges_and_flag(session.state()), (1, False))
            game.finish_stock_flask()
            self.assertEqual(charges_and_flag(session.state()), (0, False))

    def test_shop_requires_an_area_device_and_preserves_cost_and_final_use(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            self.assertFalse(session.state()["encounter"]["shopRerollAvailable"])
            with self.assertRaises(AdapterError) as error:
                session.refresh_shop(game.scene)
            self.assertEqual(error.exception.code, "shop_unavailable")
            self.assertEqual(game.shop_uses, 2)
            self.assertEqual(game.money, 7)

            game.shop_present = True
            self.assertTrue(session.state()["encounter"]["shopRerollAvailable"])
            with self.assertRaises(AdapterError) as error:
                session.refresh_shop(game.scene - 1)
            self.assertEqual(error.exception.code, "stale_scene")
            game.money = 2
            with self.assertRaises(AdapterError) as error:
                session.refresh_shop(game.scene)
            self.assertEqual(error.exception.code, "shop_unavailable")
            self.assertEqual(game.shop_uses, 2)
            self.assertEqual(game.money, 2)

            game.money = 7
            self.assertEqual(session.refresh_shop(game.scene)["shopReroll"], {"previousUses": 2, "remainingUses": 1})
            game.shop_present = True
            last = session.refresh_shop(game.scene)
            self.assertEqual(last["shopReroll"], {"previousUses": 1, "remainingUses": 0})
            self.assertFalse(last["encounter"]["shopRerollAvailable"])
            self.assertEqual(game.money, 1)
            game.shop_present = True
            with self.assertRaises(AdapterError) as error:
                session.refresh_shop(game.scene)
            self.assertEqual(error.exception.code, "shop_unavailable")
            self.assertEqual(game.money, 1)

    def test_shop_refusals_return_current_native_scene_or_run_without_replaying(self):
        for reason, run_change in (("stale_scene", False), ("stale_run", True)):
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                session = live.DeadCellsLiveSession(None, path)
                session.directory = path
                session.process = game = GameFixture(path)
                context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=path)
                adapter = DeadCellsAdapter(context)
                adapter._live = session
                router = JsonlRequestRouter(adapter, save_data_root=path, target_running_probe=lambda: False)
                session.state()
                before = {"runId": game.run_id, "sceneId": game.scene}

                game.scene += 1
                if run_change:
                    game.run_id += 1
                game.shop_present = True
                stale = {"id": "stale", "command": "live_refresh_shop", "params": before}
                with patch.object(live, "REPLY_SECONDS", 0.05), self.assertLogs(level="ERROR"):
                    refused = router.handle(stale)

                self.assertFalse(refused["ok"])
                self.assertEqual(refused["error"]["code"], reason)
                self.assertEqual((game.shop_uses, game.money), (2, 7))
                self.assertEqual(refused["targetScope"], {"kind": "process", "pid": game.pid})
                observed = refused["state"]["live"]
                self.assertEqual(observed["runId"], game.run_id)
                self.assertEqual(observed["encounter"]["sceneId"], game.scene)
                self.assertFalse(session.uncertain)
                operations = list(game.operations)
                self.assertEqual(router.handle(stale), refused)
                self.assertEqual(game.operations, operations)

                current = {"runId": observed["runId"], "sceneId": observed["encounter"]["sceneId"]}
                applied = router.handle({"id": "manual", "command": "live_refresh_shop", "params": current})
                self.assertTrue(applied["ok"], applied)
                self.assertEqual(game.shop_uses, 1)
                self.assertEqual(game.operations, operations + [(REFRESH_SHOP, 0)])

    def test_shop_restock_keeps_refusal_distinct_from_an_unknown_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            session.state()
            game.restock_result = ("ok", "2")
            with self.assertRaises(AdapterError) as stale:
                session.restock_shop(game.scene - 1)
            self.assertEqual(stale.exception.code, "stale_scene")
            self.assertEqual(session.restock_shop(game.scene)["shopRestock"], {"stocked": 2})
            game.restock_result = ("shop_restock_unavailable", "-")
            with self.assertRaises(AdapterError) as unavailable:
                session.restock_shop(game.scene)
            self.assertEqual(unavailable.exception.code, "shop_restock_unavailable")
            self.assertFalse(session.uncertain)
            game.restock_result = ("ok", "4")
            with self.assertRaises(AdapterError) as unknown:
                session.restock_shop(game.scene)
            self.assertEqual(unknown.exception.code, "outcome_unknown")
            self.assertTrue(session.uncertain)

    def test_temporary_wardrobe_uses_catalog_not_unlocked_items_and_refreshes_both_choices(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=path)
            adapter = DeadCellsAdapter(context)
            adapter._live = session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            session.process = game = GameFixture(path)
            items = {
                key: {"id": key, "title": key, "names": {"en": key}, "dlc": None}
                for key in ("SkinBase", "SkinLocked", "SkinDLC", "BaseFlame", "BobbyFlame", "HeadDLC")
            }
            items["SkinDLC"]["dlc"] = "FatalFalls"
            items["HeadDLC"]["dlc"] = "Purple"
            adapter._live_catalog = {
                "items": items,
                "outfits": {
                    key: {**items[key], "head": True, "onlyDefaultHead": key == "SkinLocked", "incompatibleHeads": set()}
                    for key in ("SkinBase", "SkinLocked", "SkinDLC")
                },
                "heads": {key: items[key] for key in ("BaseFlame", "BobbyFlame", "HeadDLC")},
            }
            first = adapter._dispatch_live("live_state", {})["live"]
            self.assertEqual([i["id"] for i in first["outfitSelection"]["choices"]], ["SkinBase", "SkinLocked"])
            self.assertEqual([i["id"] for i in first["headSelection"]["choices"]], ["BaseFlame", "BobbyFlame"])
            compact = adapter._dispatch_live("live_state", {})["live"]
            self.assertNotIn("headSelection", compact)
            self.assertEqual(compact["wardrobeWitness"], first["wardrobeWitness"])
            adapter._dispatch_live("live_disable", {})
            reconnected = adapter._dispatch_live("live_state", {})["live"]
            self.assertEqual(reconnected["outfitSelection"], first["outfitSelection"])
            params = {"runId": game.run_id, "generation": 61}
            for command, choice in (("live_head", "HeadDLC"), ("live_outfit", "SkinDLC"), ("live_head", "SkinLocked")):
                with self.assertRaises(AdapterError):
                    adapter._dispatch_live(command, {**params, "id": choice})
            self.assertFalse(game.head_calls or game.outfit_calls)
            changed = adapter._dispatch_live("live_outfit", {**params, "id": "SkinLocked"})["live"]
            self.assertEqual(changed["outfitSelection"]["currentID"], "SkinLocked")
            self.assertEqual([i["id"] for i in changed["headSelection"]["choices"]], ["BaseFlame"])
            with self.assertRaises(AdapterError):
                adapter._dispatch_live("live_head", {**params, "generation": 62, "id": "BobbyFlame"})
            adapter._dispatch_live("live_outfit", {**params, "generation": 62, "id": "SkinBase"})
            changed = adapter._dispatch_live("live_head", {**params, "generation": 63, "id": "BobbyFlame"})["live"]
            self.assertEqual(changed["headSelection"]["currentID"], "BobbyFlame")
            self.assertEqual([i["id"] for i in changed["outfitSelection"]["choices"]], ["SkinBase"])
            game.appearance_generation += 1
            with self.assertRaises(live.LiveTargetChanged):
                adapter._dispatch_live("live_head", {**params, "generation": 64, "id": "BaseFlame"})
            self.assertEqual(game.head_calls, [(game.run_id, 63, "BobbyFlame")])

    def test_wardrobe_wrong_readback_is_not_retried(self):
        for head, item in ((True, "BobbyFlame"), (False, "SkinRed")):
            with self.subTest(item=item), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                session = live.DeadCellsLiveSession(None, path)
                session.directory = path
                session.process = game = GameFixture(path)
                session.state()
                game.confirm_head = game.confirm_outfit = False
                with self.assertRaises(AdapterError) as wrong:
                    session.wardrobe(item, 61, head=head)
                self.assertEqual(wrong.exception.code, "outcome_unknown")
                self.assertTrue(session.uncertain)
                self.assertEqual(game.head_calls + game.outfit_calls, [(game.run_id, 61, item)])

    def test_legendary_requires_exact_slot_and_a_full_readback_of_same_level(self):
        for receipt in (
            None, "2:QuickSword:3:Legendary,Colorless:-:-", "3:QuickSword:2:Legendary,Colorless:-:-",
            "2:QuickSword:2:Legendary:-:-", "2:QuickSword:2:Legendary,Colorless,QualityUp:-:-",
        ):
            with self.subTest(receipt=receipt), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                session = live.DeadCellsLiveSession(None, path)
                session.directory = path
                game = GameFixture(path)
                session.process = game
                run = session.state()["runId"]
                with self.assertRaises(AdapterError) as stale:
                    session.make_legendary("weapon1", 3)
                self.assertEqual(stale.exception.code, "stale_item")
                self.assertEqual(game.legendary_calls, [])
                game.legendary_receipt = receipt
                if receipt is None:
                    converted = session.make_legendary("weapon1", 2)["loadout"][0]
                    self.assertEqual((converted["level"], converted["affixes"]), (2, ["Legendary", "Colorless"]))
                    self.assertEqual(session.run_id, run)
                else:
                    with self.assertRaises(AdapterError) as unknown:
                        session.make_legendary("weapon1", 2)
                    self.assertEqual(unknown.exception.code, "outcome_unknown")
                    self.assertTrue(session.uncertain)
                self.assertEqual(game.legendary_calls, [(0, 2)])

    def test_gear_level_edits_only_exact_slot_item_and_quarantines_uncertain_result(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            session.state()
            result = session.set_gear_level("backpack", 3, 12)
            items = {item["slot"]: item for item in result["loadout"]}
            self.assertEqual((items["backpack"]["itemId"], items["backpack"]["token"], items["backpack"]["level"]),
                             ("BeginnerBow", 3, 12))
            self.assertEqual(items["weapon1"]["level"], 2)

            game.token = 88  # The once-selected same-slot weapon is now a different instance.
            with self.assertRaises(AdapterError) as error:
                session.set_gear_level("weapon1", 2, 11)
            self.assertEqual(error.exception.code, "stale_item")
            self.assertEqual(game.gear[0][2], 2)
            for bad in (0, 51, True, 1.5):
                with self.assertRaises(ValueError):
                    session.set_gear_level("weapon1", 88, bad)
            self.assertEqual(game.gear_calls, [(5, 3, 12)])

            last_observation = session.observed
            game.gear_result_uncertain = True
            with self.assertRaises(AdapterError) as error:
                session.set_gear_level("weapon1", 88, 11)
            self.assertEqual(error.exception.code, "outcome_unknown")
            self.assertEqual(session.run_id, game.run_id)
            self.assertEqual(session.observed, last_observation)
            with self.assertRaises(AdapterError):
                session.set_gear_level("weapon1", 88, 9)
            self.assertEqual(game.gear_calls, [(5, 3, 12), (0, 88, 11)])

    def test_live_asset_uses_the_declared_base_and_session(self):
        original = b"fixture"
        overlay = {
            "sourceSHA256": hashlib.sha256(original).hexdigest(),
            "patches": [[1, 2, base64.b64encode(SESSION_PLACEHOLDER.encode()).decode()]],
        }
        session = Path("/private/tmp/mgt-dc-fixture1")
        assert live.assemble_live_asset(original, overlay, session) == b"f" + str(session).encode() + b"xture"
        with self.assertRaises(AdapterError):
            live.assemble_live_asset(b"unknown", overlay, session)

    def test_the_live_panel_receives_the_games_value_and_blocks_changes_after_a_lost_reply(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            test = live.DeadCellsLiveSession(None, root)
            test.directory = root
            game = GameFixture(root)
            test.process = game
            assert test.state()["phase"] == "ready"
            with self.assertRaises(live.LiveValueMismatch) as unchanged:
                test.change("money", 50)
            self.assertEqual(unchanged.exception.code, "action_unavailable")
            after = unchanged.exception.state
            assert after["pid"] == game.pid
            assert game.operations == [(0, 0), (EDITABLE["money"][0], 50)]
            assert after["rows"][0]["value"] == 7

            game.accepting = False
            ticks = itertools.count(step=1.0)
            with patch.object(live.time, "monotonic", side_effect=lambda: next(ticks)), patch.object(live.time, "sleep"):
                with self.assertRaises(AdapterError) as failed:
                    test.change("money", 99)
            assert failed.exception.code == "outcome_unknown"
            previous = (root / "request").read_bytes()
            with self.assertRaises(AdapterError):
                test.change("money", 123)
            assert (root / "request").read_bytes() == previous

    def test_scalar_and_disable_accept_the_generated_producer_placeholders(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.apply_money = True
            game.receipt_overrides = {EDITABLE["money"][0]: ("blocked", "-"), DISABLE_EFFECTS: ("blocked", "-")}
            session.state()
            changed = session.change("money", 73)
            self.assertEqual(next(row["value"] for row in changed["rows"] if row["id"] == "money"), 73)
            self.assertEqual(session.disable_effects()["phase"], "ready")
            self.assertFalse(session.uncertain)

    def test_uncertain_receipt_beats_matching_readback_and_locks_the_process(self):
        commands = (
            ("live_set", {"field": "money", "value": 73}, EDITABLE["money"][0]),
            ("live_set", {"field": "movementSpeed", "value": 1.75}, EDITABLE["movementSpeed"][0]),
            ("live_disable", {"resetDesired": True}, DISABLE_EFFECTS),
        )
        outcomes = (("outcome_unknown", "-"), ("bogus", "-"), ("blocked", "unexpected"), ("", "-"))
        for (command, params, operation), receipt in itertools.product(commands, outcomes):
            with self.subTest(command=command, params=params, receipt=receipt), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=root)
                adapter = DeadCellsAdapter(context)
                adapter.desired["gameSpeed"] = 2.0
                desired = dict(adapter.desired)
                router = JsonlRequestRouter(adapter, save_data_root=root, target_running_probe=lambda: False)
                session = adapter.live
                session.directory = root
                session.process = game = GameFixture(root)
                game.apply_money = True
                game.receipt_overrides[operation] = receipt
                session.state()
                previous = session.observed
                request = {"id": "change", "command": command, "params": params}
                with patch("logging.exception"), patch.object(live, "REPLY_SECONDS", 0.05):
                    refused = router.handle(request)
                self.assertFalse(refused["ok"])
                self.assertEqual(refused["error"]["code"], "outcome_unknown")
                self.assertTrue(session.uncertain)
                self.assertIs(session.observed, previous)
                self.assertEqual(adapter.desired, desired)
                self.assertEqual(router.handle(request), refused)
                if params.get("field") == "money":
                    self.assertEqual(game.money, 73)  # Matching bytes cannot authorize acceptance.
                elif params.get("field") == "movementSpeed":
                    self.assertEqual(game.preferences["movementSpeed"], "1.75")
                game.run_id += 1
                status = router.handle({"id": "read", "command": "live_state", "params": {"readOnly": True}})
                self.assertEqual(status["result"]["live"]["runId"], game.run_id)
                with patch("logging.exception"):
                    blocked = router.handle({**request, "id": "new"})
                self.assertEqual(blocked["error"]["code"], "outcome_unknown")
                self.assertEqual([op for op, _ in game.operations], [0, operation, 0])

    def test_read_only_status_still_reads_while_unknown_mutation_stays_blocked(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter._live_catalog = {}
            adapter.desired = {**DESIRED_DEFAULTS, "gameSpeed": 2.0}
            adapter.preferences_pending = True

            # The Host can mark the outcome unknown before the worker does.
            ready = adapter._dispatch_live("live_state", {"readOnly": True})
            self.assertEqual(ready["live"]["phase"], "ready")
            self.assertEqual(game.operations, [(0, 0)])
            self.assertTrue(adapter.preferences_pending)

            game.accepting = False
            with patch.object(live, "REPLY_SECONDS", 0.05), self.assertRaises(AdapterError) as failed:
                session.change("money", 99)
            self.assertEqual(failed.exception.code, "outcome_unknown")
            with patch.object(live, "STATE_REPLY_SECONDS", 0.05):
                stale = adapter._dispatch_live("live_state", {"readOnly": True})
            self.assertEqual(stale["live"]["phase"], "stale")
            self.assertEqual(stale["live"]["runId"], game.run_id)

            game.accepting = True
            game.money = 31
            observed = adapter._dispatch_live("live_state", {"readOnly": True})
            self.assertEqual(observed.target, {"kind": "process", "pid": game.pid})
            self.assertEqual(observed["live"]["runId"], game.run_id)
            self.assertEqual(next(row["value"] for row in observed["live"]["rows"] if row["id"] == "money"), 31)
            # Even if the Host has not seen the worker latch, an ordinary
            # refresh cannot send the pending preferences across it.
            adapter._dispatch_live("live_state", {})
            self.assertTrue(adapter.preferences_pending)
            self.assertEqual(adapter.desired["gameSpeed"], 2.0)
            self.assertTrue(session.uncertain)
            with self.assertRaises(AdapterError) as blocked:
                session.change("money", 123)
            self.assertEqual(blocked.exception.code, "outcome_unknown")
            # The game may read the late status before the next status.
            self.assertEqual(game.operations, [(0, 0)] * 4)

    def test_live_set_errors_carry_exact_current_values_and_process_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game
            context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=root)
            adapter = DeadCellsAdapter(context)
            adapter._live = session
            router = JsonlRequestRouter(adapter, save_data_root=root, target_running_probe=lambda: False)
            session.state()

            def write_money(request_id, amount):
                return router.handle({"id": request_id, "command": "live_set",
                                      "params": {"field": "money", "value": amount}})

            def assert_error(reply, code, actual):
                self.assertFalse(reply["ok"])
                self.assertEqual(reply["error"]["code"], code)
                self.assertIn(f"observed={actual}", reply["error"]["diagnostic"])
                self.assertEqual(reply["targetScope"], {"kind": "process", "pid": game.pid})
                self.assertTrue(reply["state"]["connected"])
                self.assertEqual(reply["state"]["live"]["runId"], game.run_id)
                self.assertEqual(reply["state"]["live"]["rows"][0]["value"], actual)
                self.assertIn("equipment", reply["state"]["live"])
                self.assertFalse(session.uncertain)

            with self.assertLogs(level="ERROR"):
                unchanged = write_money("unchanged", 999)
            assert_error(unchanged, "action_unavailable", 7)
            self.assertEqual(game.operations, [(0, 0), (EDITABLE["money"][0], 999)])
            self.assertEqual(write_money("unchanged", 999), unchanged)
            self.assertEqual(len(game.operations), 2)

            game.apply_money = True
            game.money_limit = 25
            with self.assertLogs(level="ERROR"):
                adjusted = write_money("adjusted", 999)
            assert_error(adjusted, "value_adjusted", 25)
            self.assertEqual(adjusted["error"]["arguments"], ["999", "25"])

            with self.assertLogs(level="ERROR"):
                absent = router.handle({"id": "absent", "command": "live_set",
                                        "params": {"field": "heroInfection", "value": 0}})
            self.assertFalse(absent["ok"])
            self.assertEqual(absent["error"]["code"], "malaise_unavailable")
            self.assertEqual(absent["targetScope"], {"kind": "process", "pid": game.pid})
            self.assertNotIn("heroInfection", {row["id"] for row in absent["state"]["live"]["rows"]})
            self.assertIsNone(adapter.state_for_error())

            with self.assertLogs(level="ERROR"):
                invalid = router.handle({"id": "invalid", "command": "live_set",
                                         "params": {"field": "not-a-field", "value": 1}})
            self.assertFalse(invalid["ok"])
            self.assertNotIn("state", invalid)
            self.assertTrue(write_money("exact", 19)["ok"])
            self.assertEqual(game.money, 19)
            game.preferences["gameSpeed"] = "1.2300000001"
            speed = router.handle({"id": "speed", "command": "live_set",
                                   "params": {"field": "gameSpeed", "value": 1.234}})
            self.assertTrue(speed["ok"])
            self.assertEqual(game.operations[-1], (EDITABLE["gameSpeed"][0], 123))

    def test_invisibility_arms_the_resident_toggle_and_disable_all_clears_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = GameFixture(root)

            def armed(reply):
                return next(row["value"] for row in reply["rows"] if row["id"] == "invisible")

            assert armed(session.state()) is False
            assert armed(session.change("invisible", True)) is True
            assert armed(session.change("invisible", False)) is False
            assert armed(session.change("invisible", True)) is True
            assert armed(session.disable_effects()) is False
            assert session.process.operations == [(0, 0), (131, 1), (131, 0), (131, 1), (DISABLE_EFFECTS, 0)]

    def test_disable_effects_is_one_acknowledged_command(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = GameFixture(root)
            assert session.state()["phase"] == "ready"
            assert session.disable_effects()["phase"] == "ready"
            assert session.process.operations == [(0, 0), (DISABLE_EFFECTS, 0)]

    def test_action_cannot_cross_into_a_new_run_in_the_same_process(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = GameFixture(root)
            assert session.state()["runId"] == 12
            session.process.run_id = 13
            with self.assertRaises(AdapterError) as stale:
                session.change("money", 50)
            assert stale.exception.code == "stale_run"
            assert session.process.operations == [(0, 0)]
            assert session.state()["runId"] == 13
            session.process.apply_money = True
            session.change("money", 60)
            assert session.process.operations[-1] == (EDITABLE["money"][0], 60)

    def test_area_kills_are_read_only_and_keep_native_biome_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game

            def kills():
                return next((row for row in session.state()["rows"] if row["id"] == "areaKills"), None)

            # A first observation can be a resumed mid-biome save.
            assert kills()["value"] == 20
            assert kills()["editable"] is False
            with self.assertRaisesRegex(ValueError, "Unknown Dead Cells live control"):
                session.change("areaKills", 99)

            game.scene += 1  # Inner room; stock counters still describe the same biome.
            assert kills()["value"] == 20
            game.remaining_enemies -= 1
            assert kills()["value"] == 21

            game.biome = "Promenade"
            game.scene += 1
            game.remaining_enemies = game.total_enemies = 50
            assert kills()["value"] == 0

            game.remaining_enemies = game.total_enemies = "-"
            assert kills() is None

    def test_malaise_is_editable_only_when_the_game_reports_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            test = live.DeadCellsLiveSession(None, root)
            test.directory = root
            game = GameFixture(root)
            test.process = game

            assert all(row["id"] != "heroInfection" for row in test.state()["rows"])
            with self.assertRaises(AdapterError) as unavailable:
                test.change("heroInfection", 126.75)
            assert unavailable.exception.code == "malaise_unavailable"

            game.malaise = "126.75"
            test.state()
            with self.assertRaises(live.LiveValueMismatch) as unchanged:
                test.change("heroInfection", 142.25)
            self.assertEqual(unchanged.exception.code, "action_unavailable")
            assert game.operations[-1] == (EDITABLE["heroInfection"][0], 14225)
            observed = next(row for row in unchanged.exception.state["rows"] if row["id"] == "heroInfection")
            assert observed["value"] == 126.75
            assert observed["editable"] is True

    def test_malaise_immunity_requires_observed_flag_and_disable_all_clears_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game
            game.malaise = "126.75"

            def rows(result):
                return {row["id"]: row["value"] for row in result["rows"]}

            assert rows(session.state())["noMalaise"] is False
            assert rows(session.set_immune_malaise(True))["noMalaise"] is True
            assert game.operations[-1] == (IMMUNE_MALAISE, 1)
            assert rows(session.state())["heroInfection"] == 126.75
            assert rows(session.set_immune_malaise(False))["noMalaise"] is False
            game.confirm_immunity = False
            with self.assertRaises(AdapterError) as unapplied:
                session.set_immune_malaise(True)
            assert unapplied.exception.code == "action_unavailable"
            game.confirm_immunity = True
            session.set_immune_malaise(True)
            assert rows(session.disable_effects())["noMalaise"] is False
            assert game.operations[-1] == (DISABLE_EFFECTS, 0)

    def test_inventory_reads_and_edits_use_the_observed_item_and_run(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = GameFixture(root)
            initial = session.state()
            assert initial["ownedDlc"] == ["TheBadSeed"]
            run = initial["runId"]
            session.require_observed_run(run)
            assert session.mutation("add", "P_CDR_Kill")["mutations"] == ["P_CDR_Kill"]
            assert session.mutation("remove", "P_CDR_Kill")["mutations"] == []
            item = initial["loadout"][0]
            assert item["compatibleAffixes"] == ["FireDamage"]
            session.process.token += 1
            with self.assertRaises(AdapterError) as changed:
                session.affix("add", item["slot"], item["token"], "FireDamage")
            assert changed.exception.code == "stale_item"
            assert session.process.affixes == []
            current = session.affix("add", item["slot"], session.process.token, "FireDamage")
            assert current["loadout"][0]["affixes"] == ["FireDamage"]
            assert current["loadout"][0]["compatibleAffixes"] == ["Pierce"]
            second = session.affix("add", item["slot"], session.process.token, "Pierce")
            assert second["loadout"][0]["affixes"] == ["FireDamage", "Pierce"]
            assert second["loadout"][0]["compatibleAffixes"] == []
            removed = session.affix("remove", item["slot"], session.process.token, "Pierce")
            assert removed["loadout"][0]["compatibleAffixes"] == ["Pierce"]
            assert session.process.operations[-3:] == [(ADD_AFFIX, 0), (ADD_AFFIX, 0), (REMOVE_AFFIX, 0)]

    def test_compatible_affix_descriptors_appear_once_and_keep_per_slot_order(self):
        context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {})
        adapter = DeadCellsAdapter(context)
        choices = {
            key: {"id": key, "title": "Fixture Affix " + key, "category": "common",
                  "names": {"en": "Fixture effect " * 9 + key, "zh-CN": "测试词条效果" * 10 + key}}
            for key in (f"Affix{ordinal}" for ordinal in range(60))
        }
        adapter._live_catalog["affixes"] = choices
        orders = [list(choices)[start:start + 35][::direction] for start, direction in enumerate((1, -1, 1, -1, 1))]
        loadout = [
            {"slot": slot, "token": 2, "itemId": "FixtureItem", "level": 3, "affixes": [],
             "inactiveAffixes": [], "compatibleAffixes": order}
            for slot, order in zip(("weapon1", "weapon2", "skill1", "skill2", "amulet"), orders)
        ]
        reply = adapter._live_payload({
            "phase": "ready", "pid": 1234, "runId": 12, "encounter": {"levelId": "PrisonStart"},
            "mutations": [], "ownedDlc": [], "loadout": loadout,
        })["live"]
        table = reply["compatibleAffixChoices"]
        self.assertEqual(set(table), {key for order in orders for key in order})
        for item, order in zip(reply["equipment"], orders):
            self.assertEqual([table[key] for key in item["compatibleAffixes"]], [choices[key] for key in order])
        repeated = {**reply, "equipment": [
            {**item, "compatibleAffixes": [table[key] for key in item["compatibleAffixes"]]}
            for item in reply["equipment"]
        ]}
        del repeated["compatibleAffixChoices"]

        def encoded_bytes(value):
            return len(json.dumps(value, ensure_ascii=False).encode("utf-8"))

        self.assertLess(encoded_bytes(reply), encoded_bytes(repeated) // 2)

    def test_ground_equipment_is_one_scene_bound_preset_independent_of_loadout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter.desired = dict(DESIRED_DEFAULTS)
            adapter._live_catalog = {"equipment": {
                key: {"id": key, "title": key, "names": {}, "category": category, "dlc": dlc}
                for key, category, dlc in (
                    ("QuickSword", "weapon", ""), ("WolfTrap", "skill", ""), ("Locked", "skill", "OtherDLC"),
                )
            }}
            before = session.state()["loadout"]
            params = {"runId": game.run_id, "sceneId": game.scene, "id": "WolfTrap", "level": 9, "quality": 2}
            for patch in ({"id": "Locked"}, {"id": "Unknown"}, {"sceneId": 0}, {"runId": 0}):
                with self.assertRaises(AdapterError):
                    adapter._dispatch_live("live_spawn_equipment", params | patch)
            for level, quality in ((0, 0), (51, 1), (1, 4), (1, -1), (True, 1)):
                with self.assertRaises(ValueError):
                    session.spawn_equipment(game.scene, "WolfTrap", level, quality)
            self.assertIsNone(game.spawn_receipt)
            for index, item in enumerate(("WolfTrap", "QuickSword"), 1):
                result = adapter._dispatch_live("live_spawn_equipment", params | {"id": item})["live"]
                self.assertEqual([choice["id"] for choice in result["spawnChoices"]], ["QuickSword", "WolfTrap"])
                self.assertEqual(game.spawn_receipt, (game.run_id, game.scene, item, 9, 2))
                self.assertEqual(result["loadout"], before)
                self.assertEqual([op for op, _ in game.operations if op], [SPAWN_EQUIPMENT] * index)
            game.scene += 1
            with self.assertRaises(AdapterError) as moved:
                adapter._dispatch_live("live_spawn_equipment", params)
            self.assertEqual(moved.exception.code, "stale_scene")

    def test_equipment_spawn_does_not_replay_unknown_writes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for outcome in ("blocked", "outcome_unknown", "ok_no_change", "wrong_quality"):
                with self.subTest(outcome=outcome):
                    (root / "request").unlink(missing_ok=True)
                    (root / "response").unlink(missing_ok=True)
                    session = live.DeadCellsLiveSession(None, root)
                    session.directory = root
                    session.process = game = GameFixture(root)
                    game.spawn_outcome = outcome
                    session.state()
                    with self.assertRaises(AdapterError) as refusal:
                        session.spawn_equipment(game.scene, "AssaultShield", 5, 2)
                    assert refusal.exception.code == ("blocked" if outcome == "blocked" else "outcome_unknown")
                    assert session.uncertain is (outcome != "blocked")
                    if session.uncertain:
                        with self.assertRaises(AdapterError):
                            session.spawn_equipment(game.scene, "AssaultShield", 5, 2)
                        assert len(game.operations) == 2

    def test_no_knockback_changes_only_the_observed_toggle_and_disable_all_clears_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game

            def value(result):
                return next(row["value"] for row in result["rows"] if row["id"] == "noKnockback")

            assert value(session.state()) is False
            assert value(session.change("noKnockback", True)) is True
            assert game.operations[-1] == (128, 1)
            assert value(session.change("noKnockback", False)) is False
            game.confirm_knockback = False
            with self.assertRaises(AdapterError) as unapplied:
                session.change("noKnockback", True)
            assert unapplied.exception.code == "action_unavailable"
            game.confirm_knockback = True
            session.change("noKnockback", True)
            assert value(session.disable_effects()) is False
            assert game.operations[-1] == (DISABLE_EFFECTS, 0)


    def test_one_missed_read_keeps_the_owned_run_and_does_not_replay(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter._live_catalog = {}
            adapter.desired = dict(DESIRED_DEFAULTS)
            adapter.preferences_pending = False
            initial = adapter._dispatch_live("live_state", {})["live"]
            armed = adapter._dispatch_live("live_set", {"field": "oneHitKills", "value": True})["live"]
            adapter.preferences_pending = True
            game.accepting = False
            with patch.object(live, "STATE_REPLY_SECONDS", 0.05):
                missed = adapter._dispatch_live("live_state", {})
            self.assertEqual(missed["live"], {
                "phase": "stale", "pid": initial["pid"], "runId": initial["runId"], "rows": [],
            })
            self.assertTrue(missed["connected"])
            self.assertEqual(missed.target, {"kind": "process", "pid": game.pid})
            self.assertTrue(adapter.preferences_pending)
            self.assertEqual(session.run_id, initial["runId"])
            self.assertEqual(session.observed["rows"], armed["rows"])
            self.assertTrue(game.one_hit)
            self.assertEqual(game.operations, [(0, 0), (EDITABLE["oneHitKills"][0], 1)])

            game.accepting = True
            adapter.preferences_pending = False
            resumed = adapter._dispatch_live("live_state", {})["live"]
            self.assertEqual(resumed, armed)
            with patch.object(game, "poll", return_value=0):
                stopped = adapter._dispatch_live("live_state", {})
            self.assertEqual(stopped["live"], {"phase": "stopped", "rows": []})
            self.assertFalse(stopped["connected"])
            self.assertIsNone(session.run_id)

    def test_recovered_settings_wait_for_owned_ready_state_and_verify_once(self):
        for outcome in ("success", "mismatch", "lost"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as directory:
                path = Path(directory)
                context = GameAdapterContext("deadcells", "Dead Cells", 1, ROOT / "Modules/deadcells", {}, home=path)
                adapter = DeadCellsAdapter(context)
                snapshot = {**DESIRED_DEFAULTS, "infiniteHealth": True, "movementSpeed": 1.75}
                adapter.dispatch("restore_desired", snapshot, None)
                self.assertIsNone(adapter._live)
                session = adapter.live
                session.directory = path
                game = GameFixture(path)
                game.confirm_preferences = outcome != "mismatch"
                game.drop_preferences_receipt = outcome == "lost"
                session.process = game
                with patch.object(session, "launch", return_value=session._waiting()), patch(
                    "games.deadcells.workshop.live_catalog.read_live_catalog", return_value={}
                ):
                    adapter.dispatch("live_launch", {}, None)
                self.assertEqual(game.operations, [])
                with self.assertRaises(AdapterError):
                    adapter.dispatch("restore_desired", DESIRED_DEFAULTS, None)
                owner = {"pid": game.pid, "runId": game.run_id}
                with self.assertRaises(AdapterError):
                    adapter.dispatch("live_apply_preferences", owner, None)  # No ready observation yet.
                read = adapter.dispatch("live_state", {"readOnly": True}, None)
                self.assertNotIn("preferencesPending", read["live"])
                for _ in range(2):
                    ready = adapter.dispatch("live_state", {}, None)
                    self.assertTrue(ready["live"]["preferencesPending"])
                    self.assertEqual(ready.target, {"kind": "process", "pid": game.pid})
                for wrong in ({"pid": 4321}, {"runId": 13}):
                    with self.assertRaises(AdapterError) as stale:
                        adapter.dispatch("live_apply_preferences", {**owner, **wrong}, None)
                    self.assertEqual(stale.exception.code, "stale_run")
                self.assertEqual(game.operations, [(0, 0)] * 3)
                if outcome == "success":
                    state = adapter.dispatch("live_apply_preferences", owner, None)["live"]
                    self.assertIs(live._observed_value(state, "lifeLock"), True)
                    self.assertEqual(live._observed_value(state, "movementSpeed"), 1.75)
                    self.assertFalse(adapter.preferences_pending)
                else:
                    with patch.object(live, "REPLY_SECONDS", 0.05), self.assertRaises(AdapterError) as unknown:
                        adapter.dispatch("live_apply_preferences", owner, None)
                    self.assertEqual(unknown.exception.code, "outcome_unknown")
                    self.assertTrue(session.uncertain)
                # A late read can show the write took effect without clearing the latch.
                for _ in range(2):
                    observed = adapter.dispatch("live_state", {}, None)["live"]
                    self.assertNotIn("preferencesPending", observed)
                    self.assertEqual(live._observed_value(observed, "movementSpeed"),
                                     1 if outcome == "mismatch" else 1.75)
                with self.assertRaises(AdapterError):
                    adapter.dispatch("live_apply_preferences", owner, None)
                self.assertEqual(session.uncertain, outcome != "success")
                self.assertEqual([op for op, _ in game.operations], [0, 0, 0, APPLY_PREFERENCES, 0, 0])

    def test_prelaunch_preferences_replay_in_one_request_and_leave_action_values_alone(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter._live_catalog = {}
            adapter.desired = dict(DESIRED_DEFAULTS)
            for field in ("infiniteHealth", "noMalaise", "infiniteGold", "stopGameTime", "freeMovement", "ignoreDoorConditions", "revealHidden"):
                adapter.dispatch("set_desired", {"feature": field, "value": True}, None)
            adapter.dispatch("set_desired", {"feature": "gameSpeed", "value": 0.25}, None)
            adapter.dispatch("set_desired", {"feature": "movementSpeed", "value": 1.75}, None)
            adapter.dispatch("set_desired", {"feature": "damageMultiplier", "value": 2.0}, None)
            adapter.dispatch("set_desired", {"feature": "blueprintDropChance", "value": 20}, None)
            loot = {"equipmentDropChance": 0, "extraFoodDropChance": 39, "extraGemDropChance": 100}
            for field, value in loot.items():
                adapter.dispatch("set_desired", {"feature": field, "value": value}, None)
            adapter.dispatch("set_desired", {"feature": "cellsMultiplier", "value": 20}, None)
            self.assertEqual(game.operations, [])
            selected = {"lifeLock", "noMalaise", "infiniteGold", "stopGameTime", "freeMovement", "ignoreDoorConditions", "revealHidden"}
            ready = adapter._dispatch_live("live_state", {})["live"]
            self.assertTrue(ready["preferencesPending"])
            state = adapter._dispatch_live("live_apply_preferences", {"pid": ready["pid"], "runId": ready["runId"]})["live"]
            observed = {row["id"]: row["value"] for row in state["rows"]}
            self.assertEqual({name for name in PREFERENCE_FLAGS if observed[name]}, selected)
            self.assertEqual(observed["gameSpeed"], 0.25)
            self.assertEqual(observed["movementSpeed"], 1.75)
            self.assertEqual(observed["damageMultiplier"], 2.0)
            self.assertEqual(game.packed_multipliers, 25 | (175 << 9) | (200 << 18))
            self.assertEqual(observed["blueprintDropChance"], 20)
            self.assertEqual({name: observed[name] for name in LOOT_CHANCES}, loot)
            self.assertEqual(observed["cellsMultiplier"], 20)
            self.assertEqual(observed["money"], 7)
            adapter._dispatch_live("live_state", {})
            self.assertEqual([operation for operation, _ in game.operations], [0, APPLY_PREFERENCES, 0])
            for field, opcode in (("freeMovement", 144), ("ignoreDoorConditions", 159), ("revealHidden", 170)):
                for enabled in (False, True):
                    reply = session.change(field, enabled)
                    self.assertIs(live._observed_value(reply, field), enabled)
                    self.assertEqual(game.operations[-1], (opcode, int(enabled)))
            changed = session.change("movementSpeed", 2.25)
            self.assertEqual(game.operations[-1], (153, 225))
            changed_values = {row["id"]: row["value"] for row in changed["rows"]}
            self.assertEqual(changed_values["movementSpeed"], 2.25)
            self.assertEqual(changed_values["gameSpeed"], 0.25)
            damage = session.change("damageMultiplier", 0.75)
            self.assertEqual(game.operations[-1], (154, 75))
            observed = {row["id"]: row["value"] for row in damage["rows"]}
            self.assertEqual((observed["movementSpeed"], observed["damageMultiplier"]), (2.25, 0.75))
            for cap in (0, 5, 99):
                self.assertEqual(live._observed_value(session.change("extraJumps", cap), "extraJumps"), cap)
                self.assertEqual(game.operations[-1], (169, cap))
            for invalid in (-1, 100, 1.5, True):
                with self.assertRaises(ValueError):
                    session.change("extraJumps", invalid)
            for invalid in (0, 21, 1.5, True):
                with self.assertRaises(ValueError):
                    session.change("cellsMultiplier", invalid)
            changed = session.change("cellsMultiplier", 4)
            self.assertEqual(game.operations[-1], (155, 4))
            self.assertEqual(live._observed_value(changed, "cellsMultiplier"), 4)
            for op, field in enumerate(LOOT_CHANCES, 156):
                for invalid in (True, 1.5, -2, 101):
                    with self.assertRaises(ValueError):
                        session.change(field, invalid)
                changed = session.change(field, 65)
                self.assertEqual(game.operations[-1], (op, 65))
                self.assertEqual(live._observed_value(changed, field), 65)
            disabled = session.disable_effects()
            cleared = {row["id"]: row["value"] for row in disabled["rows"]}
            self.assertIs(cleared["freeMovement"], False)
            self.assertIs(cleared["ignoreDoorConditions"], False)
            self.assertIs(cleared["revealHidden"], False)
            self.assertEqual(cleared["movementSpeed"], 1.0)
            self.assertEqual(cleared["damageMultiplier"], 1.0)
            self.assertEqual(cleared["cellsMultiplier"], 1)
            self.assertTrue(all(cleared[name] == -1 for name in DROP_CHANCES))

    def test_blueprint_and_cell_preference_bits_are_independent_for_all_legal_values(self):
        fields = {field: True for field in PREFERENCE_FLAGS}
        fields.update(gameSpeed=0.25, movementSpeed=3.0, damageMultiplier=1.75,
                      equipmentDropChance=0, extraFoodDropChance=59, extraGemDropChance=100)
        session = live.DeadCellsLiveSession(None, Path("."))
        pin = (1 << len(PREFERENCE_FLAGS)) - 1

        def apply(operation, mask, payload, sliders):
            self.assertEqual(operation, APPLY_PREFERENCES)
            self.assertEqual(payload, struct.pack("<i", 1 | 60 << 7 | 101 << 14))
            self.assertEqual(mask & pin, pin)
            self.assertEqual(sliders, 25 | (300 << PREFERENCE_MULTIPLIER_BITS) | (175 << (2 * PREFERENCE_MULTIPLIER_BITS)))
            self.assertLess(mask, 2 ** 31)
            options = fields | {
                "blueprintDropChance": ((mask >> BLUEPRINT_CHANCE_SHIFT) & DROP_CHANCE_MASK) - 1,
                "cellsMultiplier": (mask >> CELL_DROP_BONUS_SHIFT) + 1,
            }
            return {"rows": [{"id": name, "value": value} for name, value in options.items()]}, "-"

        with patch.object(session, "_require_ready"), patch.object(session, "_attempt", side_effect=apply):
            for chance, cells in itertools.product(range(-1, 101), range(1, 21)):
                fields.update(blueprintDropChance=chance, cellsMultiplier=cells)
                session.apply_preferences(fields)

    def test_diagnostics_use_the_owned_runtime_without_issuing_a_request(self):
        from types import SimpleNamespace

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            game = GameFixture(path)
            session.process = game
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter.profiles = SimpleNamespace(list=lambda: [])
            adapter.desired = dict(DESIRED_DEFAULTS)

            def connection():
                checks = adapter.dispatch("diagnostics", {}, None)["diagnostics"]["checks"]
                return next(check for check in checks if check["id"] == "game_connection")

            self.assertEqual(connection()["detail"], "deadcells.status.waiting")
            session.state()
            self.assertTrue(connection()["ok"])
            self.assertEqual(connection()["detail"], "host.connected")
            session.uncertain = True
            self.assertFalse(connection()["ok"])
            self.assertEqual(connection()["detail"], "host.backend.admission.targetRestartRequired")
            self.assertEqual([opcode for opcode, _ in game.operations], [0])

    def test_rune_grant_requires_current_profile_and_changes_only_the_selected_rune(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            runes = session.state()["permanentRunes"]
            assert runes["profileGeneration"] == 41
            assert [rune["id"] for rune in runes["grants"]] == list(PERMANENT_RUNES)
            assert all(rune["available"] for rune in runes["grants"])
            # A different save can have the same run ID in the same game process.
            game.profile_generation = 42
            with self.assertRaises(AdapterError) as stale:
                session.grant_rune(12, 41, "LadderKey")
            assert stale.exception.code == "stale_profile"
            assert not game.rune_grants

            for ordinal, selected in ((2, "BreakableGroundKey"), (0, "LadderKey"),
                                      (3, "WallJumpKey"), (1, "TeleportKey")):
                before = session.observed["permanentRunes"]
                state = session.grant_rune(12, 42, selected)
                runes = state["permanentRunes"]
                assert runes["profileGeneration"] == 42
                assert game.operations[-1] == (GRANT_RUNE, ordinal)
                assert runes["grants"][ordinal] == {
                    "id": selected, "available": False, "owned": True, "active": True,
                }
                assert [entry for entry in runes["grants"] if entry["id"] != selected] == [
                    entry for entry in before["grants"] if entry["id"] != selected
                ]

            operations = len(game.operations)
            with self.assertRaises(AdapterError) as duplicate:
                session.grant_rune(12, 42, "TeleportKey")
            assert duplicate.exception.code == "blocked"
            with self.assertRaises(ValueError):
                session.grant_rune(12, 42, "BossRune1")
            assert len(game.operations) == operations

    def test_rune_grant_requires_both_permanent_and_current_run_readback(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.confirm_rune_inventory = False
            session.state()
            with self.assertRaises(AdapterError) as uncertain:
                session.grant_rune(12, 41, "TeleportKey")
            assert uncertain.exception.code == "outcome_unknown"
            with self.assertRaises(AdapterError):
                session.grant_rune(12, 41, "TeleportKey")
            assert game.rune_grants == [(12, 41, "TeleportKey")]

    def test_explicit_discovery_is_profile_owned_and_never_purchases(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            session.process = game = GameFixture(path)
            session.state()
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter.desired = dict(DESIRED_DEFAULTS)
            adapter._live_catalog = {"discoverableBlueprints": {
                "IceShield": {"id": "IceShield", "title": "Ice Shield"},
                "Whip": {"id": "Whip", "title": "Valmont's Whip"},
            }}
            params = {"runId": 12, "profileGeneration": 41}
            game.held_blueprints.add("Whip")
            before = [row.copy() for row in session.observed["rows"]]
            read = adapter._dispatch_live("live_state", {"readOnly": True})["live"]
            after = session.mutation("add", "P_CDR_Kill")
            assert after["blueprintDiscovery"]["choiceIDs"] == ["IceShield"]
            assert read["blueprintDiscovery"]["choices"] == [{"id": "IceShield", "title": "Ice Shield"}]
            assert not game.blueprint_actions and game.held_blueprints == {"Whip"}
            with self.assertRaises(AdapterError):
                adapter._dispatch_live("live_blueprint_discovery", {**params, "action": "discover", "id": "QuestOutfit"})
            with self.assertRaises(AdapterError):
                adapter._dispatch_live("live_blueprint_discovery", {**params, "action": "discover", "id": "Whip"})
            state = adapter._dispatch_live("live_blueprint_discovery", {**params, "action": "discover", "id": "IceShield"})["live"]
            assert state["blueprintDiscovery"]["choices"] == []
            assert state["rows"] == before and state["collectorSelection"] is None
            assert game.discovered_ids == {"IceShield"} and game.held_blueprints == {"Whip"}
            assert game.blueprint_actions == ["IceShield"] and game.collector_actions == []
            with self.assertRaises(AdapterError) as refusal:
                session.discover_blueprint(12, 41, "IceShield")
            assert refusal.exception.code == "blocked" and game.blueprint_actions == ["IceShield"]
            assert (DISCOVER_BLUEPRINT, -1) not in game.operations

    def test_outfit_discovery_and_collector_purchase_are_distinct_receipts(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            session.process = game = GameFixture(path)
            game.discoverable_ids = {"GuillainThief", "IceShield"}
            session.state()
            adapter = DeadCellsAdapter.__new__(DeadCellsAdapter)
            adapter._live = session
            adapter.desired = dict(DESIRED_DEFAULTS)
            outfit = {"id": "GuillainThief", "title": "Robber Outfit", "category": "outfit"}
            adapter._live_catalog = {"items": {"GuillainThief": outfit}, "discoverableBlueprints": {
                "GuillainThief": outfit, "IceShield": {"id": "IceShield", "title": "Ice Shield", "category": "gear"},
            }}
            params = {"runId": 12, "profileGeneration": 41}
            listed = adapter._dispatch_live("live_blueprint_discovery", {**params, "action": "options"})["live"]
            assert outfit in listed["blueprintDiscovery"]["choices"]
            adapter.preferences_pending = False
            refreshed = adapter._dispatch_live("live_state", {})["live"]
            assert refreshed["blueprintDiscovery"] == listed["blueprintDiscovery"]
            discovered = adapter._dispatch_live("live_blueprint_discovery", {
                **params, "action": "discover", "id": "GuillainThief",
            })["live"]
            assert [choice["id"] for choice in discovered["blueprintDiscovery"]["choices"]] == ["IceShield"]
            assert game.operations.count((DISCOVER_BLUEPRINT, -1)) == 1
            assert game.blueprint_actions == ["GuillainThief"]
            assert game.discovered_ids == {"GuillainThief"} and not game.collector_purchased
            assert game.collector_actions == [] and game.current_outfit == "SkinBase"

            game.held_blueprints.add("IceShield")
            assert adapter._dispatch_live("live_state", {})["live"]["blueprintDiscovery"]["choices"] == []
            with self.assertRaises(AdapterError) as stale:
                session.discover_blueprint(12, 41, "IceShield")
            assert stale.exception.code == "blocked" and game.operations[-1] == (0, 0)

            game.collector_menu = 66
            game.collector_item = "GuillainThief"
            game.collector_cost = 1
            game.collector_invested = 0
            ready = session.state()["collectorSelection"]
            assert not ready["unlocked"] and ready["investedCells"] == 0
            purchase = adapter._dispatch_live("live_complete_collector", {
                **params, "menuID": 66, "id": "GuillainThief",
            })["live"]
            assert purchase["collectorSelection"]["unlocked"]
            assert game.collector_actions == ["GuillainThief"] and game.current_outfit == "SkinBase"

    def test_blueprint_discovery_revalidates_profile_and_never_retries_uncertain_outcome(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            session = live.DeadCellsLiveSession(None, path)
            session.directory = path
            session.process = game = GameFixture(path)
            session.state()
            session.discover_blueprint(12, 41)
            game.profile_generation = 42
            with self.assertRaises(AdapterError) as stale:
                session.discover_blueprint(12, 41, "IceShield")
            assert stale.exception.code == "stale_profile" and not game.discovered_ids
            session.discover_blueprint(12, 42)
            game.blueprint_ack = "Whip"
            for _ in range(2):
                with self.assertRaises(AdapterError) as uncertain:
                    session.discover_blueprint(12, 42, "IceShield")
                assert uncertain.exception.code == "outcome_unknown"
            assert game.discovered_ids == {"IceShield"} and game.blueprint_actions == ["IceShield"]

    def test_collector_offers_only_the_selected_existing_blueprint_and_verifies_purchase(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            assert session.state()["collectorSelection"] is None
            game.collector_menu = 66
            game.collector_unlocked_prerequisite = False
            blocked = session.state()["collectorSelection"]
            assert blocked == {"menuID": 66, "id": "QuickSword", "cost": 20, "investedCells": 3,
                               "unlocked": False, "available": False}
            count = len(game.operations)
            with self.assertRaises(AdapterError) as error:
                session.complete_collector_blueprint(12, 41, 66, "QuickSword")
            assert error.exception.code == "blocked"
            assert len(game.operations) == count

            game.collector_unlocked_prerequisite = True
            session.state()
            game.profile_generation = 42
            with self.assertRaises(AdapterError) as error:
                session.complete_collector_blueprint(12, 41, 66, "QuickSword")
            assert error.exception.code == "stale_profile"
            game.collector_menu = 67
            with self.assertRaises(AdapterError) as error:
                session.complete_collector_blueprint(12, 42, 66, "QuickSword")
            assert error.exception.code == "stale_scene"
            game.collector_item = "HeavySword"
            with self.assertRaises(AdapterError) as error:
                session.complete_collector_blueprint(12, 42, 67, "QuickSword")
            assert error.exception.code == "stale_scene"
            assert game.collector_actions == []

            state = session.complete_collector_blueprint(12, 42, 67, "HeavySword")
            assert state["collectorSelection"] == {
                "menuID": 67, "id": "HeavySword", "cost": 20, "investedCells": 0,
                "unlocked": True, "available": False,
            }
            assert game.collector_actions == ["HeavySword"]
            count = len(game.operations)
            with self.assertRaises(AdapterError) as error:
                session.complete_collector_blueprint(12, 42, 67, "HeavySword")
            assert error.exception.code == "blocked"
            assert len(game.operations) == count

    def test_collector_never_retries_an_unconfirmed_purchase(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.collector_menu = 66
            game.collector_confirm = False
            session.state()
            for _ in range(2):
                with self.assertRaises(AdapterError) as error:
                    session.complete_collector_blueprint(12, 41, 66, "QuickSword")
                assert error.exception.code == "outcome_unknown"
            assert game.collector_actions == ["QuickSword"]

    def test_permanent_progress_reports_only_loaded_profile_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.accepting = False
            with patch.object(live, "STATE_REPLY_SECONDS", 0.05):
                assert session.state() == {"phase": "waiting", "pid": game.pid, "rows": []}
            game.accepting = True
            for gold_reserves in (3, 0):
                game.progression["goldReservesLevel"] = gold_reserves
                rows = session.state()["rows"]
                progress = [row for row in rows if row["category"] == "progression"]
                assert [row["id"] for row in progress] == [field.name for field in PROGRESSION_FIELDS]
                assert {row["id"]: row["value"] for row in progress} == game.progression
                assert all(row["editable"] is False for row in progress)
            status_requests = list(game.operations)
            with self.assertRaises(ValueError):
                session.change("bossStemCells", 5)
            assert status_requests and all(request == (0, 0) for request in status_requests)
            assert game.operations == status_requests


    def test_ammunition_is_per_main_item_and_not_part_of_gear_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.equipment.update({0: "2:MagicBow:5:-:-:0,6", 1: "3:BulletBlade:4:-:-:2,27", 5: "6:StartBow:2:-:-:-"})

            initial = session.state()
            assert initial["ammunition"] == {
                "weapon1": {"current": 0, "capacity": 6, "token": 2}, "weapon2": {"current": 2, "capacity": 27, "token": 3},
            }
            game.equipment[1] = "3:BulletBlade:4:-:-:0,27"
            fired = session.state()
            assert fired["ammunition"]["weapon2"] == {"current": 0, "capacity": 27, "token": 3}
            assert fired["loadout"] == initial["loadout"]
            game.equipment[0] = "4:QuickSword:5:-:-:-"
            game.run_id += 1
            game.equipment[1] = "-"
            assert session.state()["ammunition"] == {}
            assert game.operations == [(0, 0)] * 3

    def test_main_slot_ammo_edit_is_bound_to_the_displayed_magazine(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)
            game.equipment.update({0: "2:MagicBow:5:-:-:0,6", 1: "3:BulletBlade:4:-:-:2,27"})
            session.state()
            edited = session.set_ammunition(12, "weapon1", 2, 5)
            assert edited["ammunition"]["weapon1"]["current"] == 5
            assert edited["ammunition"]["weapon2"]["current"] == 2
            with self.assertRaises(ValueError):
                session.set_ammunition(12, "weapon2", 3, 28)
            game.equipment[1] = "4:MagicBow:6:-:-:2,6"
            with self.assertRaises(live.LiveTargetChanged) as swapped:
                session.set_ammunition(12, "weapon2", 3, 5)
            assert swapped.exception.state["ammunition"]["weapon2"] == {"token": 4, "current": 2, "capacity": 6}
            assert game.operations == [(0, 0), (SET_AMMO["weapon1"], 5), (SET_AMMO["weapon2"], 5)]

    def test_run_values_edit_tiers_time_and_fragments_but_not_active_difficulty(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = game = GameFixture(root)

            def counters():
                rows = {row["id"]: row for row in session.state()["rows"]}
                return {name: (rows[name]["value"], rows[name]["editable"]) for name in
                        ("scrollFragments", "activeBossCells", "bossStemCells")}

            assert counters() == {"scrollFragments": (3, True), "activeBossCells": (2, False),
                                  "bossStemCells": (4, False)}

            game.run_counters["scrollFragments"] = 0  # Native fourth pickup consumes the fragment inventory.
            assert counters()["scrollFragments"] == (0, True)
            game.run_id += 1
            game.run_counters["activeBossCells"] = 0
            assert counters() == {"scrollFragments": (0, True), "activeBossCells": (0, False),
                                  "bossStemCells": (4, False)}
            for name, value in (("activeBossCells", 1), ("scrollFragments", 4), ("tacticTier", 0)):
                with self.assertRaises(ValueError):
                    session.change(name, value)
            assert game.operations == [(0, 0)] * 3
            for name, value in (("scrollFragments", 3), ("gameTimeS", 1.25), ("brutalityTier", 14),
                                ("tacticTier", 7), ("survivalTier", 3), ("brutalityTier", 2)):
                reply = session.change(name, value)
                assert next(row["value"] for row in reply["rows"] if row["id"] == name) == value
            assert game.tiers == {"brutalityTier": 2, "tacticTier": 7, "survivalTier": 3}

    def test_one_hit_flag_has_readback_and_disable_all(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game

            def enabled(result):
                return next(row["value"] for row in result["rows"] if row["id"] == "oneHitKills")

            assert enabled(session.state()) is False
            assert enabled(session.change("oneHitKills", True)) is True
            assert game.operations[-1] == (130, 1)
            assert enabled(session.change("oneHitKills", False)) is False
            game.confirm_one_hit = False
            with self.assertRaises(AdapterError) as unapplied:
                session.change("oneHitKills", True)
            assert unapplied.exception.code == "action_unavailable"
            game.confirm_one_hit = True
            session.change("oneHitKills", True)
            assert enabled(session.disable_effects()) is False


    def test_exit_repositioning_keeps_the_current_scene(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            session.process = GameFixture(root)
            scene = session.state()["encounter"]["sceneId"]
            portals = session.encounter("teleporters", scene)
            assert portals["activatedTeleporters"] == 2
            assert portals["encounter"]["sceneId"] == scene
            receipt = session.encounter("exit", scene, "T_Courtyard")
            assert receipt["encounter"]["levelId"] == "PrisonStart"
            assert receipt["exitReached"] == "T_Courtyard"
            assert receipt["encounter"]["sceneId"] == scene
            with self.assertRaises(AdapterError) as missing:
                session.encounter("exit", scene, "T_NoPhysicalDoor")
            assert missing.exception.code == "exit_unavailable"
            assert session.state()["encounter"]["sceneId"] == scene
            session.process.scene += 1
            session.process.biome = "T_Courtyard"
            with self.assertRaises(AdapterError) as changed:
                session.encounter("exit", scene, "T_Courtyard")
            assert changed.exception.code == "stale_scene"
            with self.assertRaises(AdapterError) as stale:
                session.encounter("teleporters", scene)
            assert stale.exception.code == "stale_scene"
            assert session.state()["encounter"]["levelId"] == "T_Courtyard"

    def test_status_miss_retains_last_known_equipment_options(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            session = live.DeadCellsLiveSession(None, root)
            session.directory = root
            game = GameFixture(root)
            session.process = game
            item = session.state()["loadout"][0]
            game.accepting = False
            ticks = itertools.count(step=1.0)
            with patch.object(live.time, "monotonic", side_effect=lambda: next(ticks)), patch.object(live.time, "sleep"):
                assert session.state()["phase"] == "stale"
            assert session.observed["loadout"][0]["compatibleAffixes"] == ["FireDamage"]
            game.accepting = True
            assert session.affix("add", item["slot"], item["token"], "FireDamage")["loadout"][0]["affixes"] == [
                "FireDamage"
            ]


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--fixture":
        mailbox = Path(sys.argv[2])
        game = GameFixture(mailbox)
        game.apply_money = True
        game.shop_present = True
        (mailbox / "fixture-ready").touch()
        while True:
            game.poll()
            time.sleep(0.005)
    else:
        unittest.main()
