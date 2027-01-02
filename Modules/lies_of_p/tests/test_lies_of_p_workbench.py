"""Exercise the pack's real Swift business logic against a deterministic transport."""
from __future__ import annotations

import json
import platform
import plistlib
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from build_support_fixture import compile_build_tool
from module_contract_helpers import check_pack_contract
from portable_worker_fixture import worker_exchange
from supported_build import validate_supported_build


def read(path: Path):
    return json.loads(path.read_text())


def build(base: Path) -> Path:
    spec = read(MODULE / "module.json")
    source = base / spec["id"]
    source.mkdir()
    spec.pop("nativeLibraries")
    # This fake transport can run on either CI host. Keep the real product's
    # declared arm64 platform intact; only the isolated mock has host arch.
    host = platform.machine()
    spec["buildRequirements"]["architectures"] = ["arm64" if host == "aarch64" else host]
    spec["hostCapabilities"].pop("sidebarIconResource")
    spec["appResources"] = [f for f in spec["appResources"] if f["destination"] != "SidebarIcon.icns"]
    (source / "module.json").write_text(json.dumps(spec))
    (source / spec["supportedBuild"]["referenceDirectory"]).mkdir(parents=True)
    for relative in ["commands.json", spec["supportedBuild"]["nativeUUIDHeader"],
                     spec["buildRequirements"]["entitlements"],
                     *(resource["source"] for resource in spec["appResources"])]:
        target = source / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(MODULE / relative, target)
    shutil.copytree(MODULE / "worker", source / "worker", ignore=shutil.ignore_patterns("Transport"))
    shutil.copyfile(MODULE / "worker/Transport/LiesOfPWire.swift", source / "worker/LiesOfPWire.swift")
    shutil.copyfile(MODULE / "tests/fixtures/WorkerTransport.swift", source / "worker/WorkerTransport.swift")
    tool = compile_build_tool(base / "mgt-build-tool")
    pack = base / "pack"
    subprocess.run([tool, "build-pack", "--module-dir", source, "--output", pack,
                    "--compiler", ROOT / "tests/fixtures/fixture-swiftc"], cwd=ROOT, check=True, timeout=240)
    subprocess.run([tool, "verify-pack", pack], cwd=ROOT, check=True, timeout=60)
    return pack


def call(command, token=None, **params):
    request = {"command": command, "params": params}
    if token is not None:
        request["id"] = token
    return request


def legacy_settings(**changes):
    return dict({"health": False, "stamina": False, "fable": False, "legion": False, "durability": False,
                 "speed": 1, "attributes": dict.fromkeys(("vitality", "vigor", "capacity", "motivity", "technique", "advance"), 0)}, **changes)


def vital(value, maximum, weapon=False):
    """An editable vital of the first character, with the limit the game has now."""
    return {"value": value, "ceiling": maximum, "binding": {"player": "1", **({"weaponOwner": "101"} if weapon else {})}}


def progression(value, lowest=9, highest=100):
    """The level or an attribute, with the limits its invested points leave."""
    return {"value": value, "minimum": lowest, "ceiling": highest, "binding": {"player": "1"}}


# Every number of the character that one absolute command sets.
ABSOLUTE = {"health": (1, 999999999), "stamina": (0, 999999999), "fable": (0, 999999999), "legion": (0, 999999999),
            "durability": (1, 999999999), "humanity": (0, 1800), "humanityLevel": (1, 10), "level": (10, 561),
            **dict.fromkeys(("vitality", "vigor", "capacity", "motivity", "technique", "advance"), (1, 300))}
MAXIMUMS = {"health": "maxHealth", "stamina": "maxStamina", "fable": "maxFable", "legion": "maxLegion", "durability": "maxDurability"}


def refused(receipt, code, *, earlier=False):
    assert receipt["ok"] is False, receipt
    assert receipt["error"]["code"] == code, receipt
    assert receipt["error"].get("earlierAction", False) is earlier, receipt


def page(receipt):
    assert receipt["ok"] is True, receipt
    return receipt["result"]["workbench"]


class ModuleContracts(unittest.TestCase):
    def test_shared_source_contracts(self):
        check_pack_contract("lies_of_p", namespace="liesOfP")
        self.assertEqual(validate_supported_build(MODULE / "module.json"),
                         read(MODULE / "module.json")["supportedBuild"])


class LocalizationContract(unittest.TestCase):
    def test_bilingual_pack_contract(self):
        # Pure stdlib contract check within the existing suite; running this
        # class alone does not invoke Workbench.setUpClass or compile a pack.
        subprocess.run([sys.executable, MODULE / "tests/fixtures/localization_contract.py"],
                       cwd=ROOT, check=True)


class Workbench(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory(prefix="lies-of-p-worker-")
        cls.addClassCleanup(temp.cleanup)
        cls.base = Path(temp.name).resolve()
        cls.pack = build(cls.base)

    def exchange(self, *requests, home=None, scenario=None):
        worker = self.pack / "worker/lies_of_p-worker"
        home = home or self.base / self._testMethodName
        if scenario is not None:
            data = home / "Library/Application Support/MacGamingTrainer/lies_of_p"
            data.mkdir(parents=True, exist_ok=True)
            (data / "worker-fixture-scenario.txt").write_text(scenario)
        records = [{"id": f"r-{i}", **request} for i, request in enumerate(requests)]
        result = worker_exchange(worker, self.pack / "pack.json", home, records)
        self.assertEqual(len(result), len(requests))
        return result

    def trace(self, home=None):
        data = (home or self.base / self._testMethodName) / "Library/Application Support/MacGamingTrainer/lies_of_p"
        return (data / "worker-fixture-trace.txt").read_text().splitlines()

    @staticmethod
    def connect():
        return [call("status"), call("launch"), call("status"), call("connect", "connect"), call("status")]

    def test_fixture_worker_has_no_native_helper(self):
        worker = self.pack / "worker/lies_of_p-worker"
        result = subprocess.run([worker, self.pack / "pack.json", "--bootstrap-mailbox"],
                                stdin=subprocess.DEVNULL, timeout=30)
        self.assertEqual(result.returncode, 64)

    def test_declared_locks_prearm_and_move_only_locked_factors_to_new_owner(self):
        groups = [g for s in read(MODULE / "workbench.json")["sections"] for g in s["groups"]]
        cards = {m["id"]: m for g in groups for m in g.get("metrics", [])}
        factors = {"damageMultiplier", "defenseMultiplier", "ergoGainMultiplier", "attackSpeedMultiplier",
                   "movementSpeedMultiplier", "perfectGuardMultiplier", "enemyAnimationMultiplier"}
        self.assertEqual({k for k, card in cards.items() if "lock" in card}, factors | {"ergo"})
        self.assertEqual({k for k, card in cards.items() if "edit" in card}, factors | {"ergo"} | set(ABSOLUTE))

        def lock(metric, enabled, **params):
            command = cards[metric]["lock"]["action"]
            values = {**command.get("params", {}), **params, command["valueParam"]: enabled}
            return call(command["command"], **values)

        ids = sorted(factors)
        results = self.exchange(*(lock(metric, True) for metric in ids),
            *self.connect(), lock("ergo", True, player="1"), call("set_ergo", player="1", value=0),
            lock("ergo", False, player="1"), call("disable_all"), scenario="acq-ordinary-mounted")
        for i, metric in enumerate(ids):
            key = cards[metric]["lock"]["id"]
            pending = page(results[i])["controls"][key]
            self.assertTrue(pending["value"])
            self.assertFalse(pending["active"])
            self.assertTrue(page(results[len(ids) + 4])["controls"][key]["active"])
            self.assertFalse(page(results[-1])["controls"][key]["value"])
        self.assertTrue(page(results[-4])["controls"]["ergoLock"]["active"])
        self.assertEqual(page(results[-3])["controls"]["ergo"]["value"], 0)
        self.assertTrue(page(results[-3])["controls"]["ergoLock"]["active"])
        self.assertFalse(page(results[-2])["controls"]["ergoLock"]["value"])

        (*_, old, new, stale, same, off) = self.exchange(*self.connect(),
            call("set_damage_multiplier", factor=1.5), call("set_defense_multiplier", factor=.5),
            lock("damageMultiplier", True), lock("ergo", True, player="1"),
            call("status"), lock("ergo", True, player="1"),
            call("set_feature", feature="stamina", enabled=True), call("disable_all"),
            home=self.base / "owner-replacement", scenario="lock-replacement")
        self.assertTrue(page(old)["controls"]["ergoLock"]["active"])
        refused(stale, "stale_action")
        for report in (new, same):
            state = page(report)["controls"]
            self.assertEqual(state["ergo"]["binding"], {"player": "2"})
            self.assertFalse(state["ergoLock"]["value"])
            self.assertEqual(state["damageMultiplier"]["readback"]["value"], 1.5)
            self.assertTrue(state["damageMultiplierLock"]["active"])
            self.assertEqual(state["defenseMultiplier"]["readback"]["value"], 1)
            self.assertEqual(state["defenseMultiplier"]["value"], 1)
        self.assertFalse(page(off)["controls"]["damageMultiplierLock"]["active"])

    def test_detached(self):
        # Dispatch the actual declared controls. A miswired label can pass a
        # hand-written Worker command test even while flipping its neighbour.
        groups = [g for section in read(MODULE / "workbench.json")["sections"] for g in section["groups"]]
        rows = {row["id"]: row for group in groups for row in group.get("rows", [])}
        metrics = {card["id"]: card for group in groups for card in group.get("metrics", [])}

        def declared(control, value):
            entry = metrics[control]["edit"] if control in metrics else rows[control]
            action = entry["action"]
            return call(action["command"], **action.get("params", {}), **{action["valueParam"]: value})

        features = {
            "health": "keepHealth", "stamina": "keepStamina", "fable": "keepFable", "legion": "keepLegion",
            "durability": "keepDurability", "invulnerability": "preventDamage", "consumables": "keepConsumables",
            "pulseCells": "keepPulseCells", **{key: key for key in ("visualConcealment", "retainDeathErgo",
            "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger",
            "keepReinforcementMaterials", "keepSpecialGrindstone", "flight", "dropRate100")}}
        factors = [("gameSpeed", "speed", 1.5), ("ergoGainMultiplier", "ergoGain", 1.5),
                   ("enemyAnimationMultiplier", "enemyAnimationFactor", .5),
                   ("damageMultiplier", "damageFactor", 1.5), ("defenseMultiplier", "defenseFactor", 1.5),
                   ("movementSpeedMultiplier", "movementFactor", 1.5), ("perfectGuardMultiplier", "guardFactor", 1.5),
                   ("attackSpeedMultiplier", "attackSpeedFactor", 1.5)]
        self.assertEqual({card["id"]: card["feature"] for card in metrics.values() if "feature" in card},
                         {name: features[name] for name in ("health", "stamina", "legion", "fable", "durability")})
        self.assertEqual({name for name, row in rows.items() if row["kind"] == "toggle"},
                         set(features.values()) | {"removeWeightPenalty"})
        self.assertEqual({name for name, card in metrics.items() if "edit" in card},
                         {name for name, _, _ in factors if name != "gameSpeed"} | {"ergo"} | set(ABSOLUTE))
        initial, *receipts = self.exchange(call("status"),
            *(declared(toggle, True) for toggle in features.values()),
            *(declared(control, amount) for control, _, amount in factors),
            declared("criticalRate", 0), declared("criticalRate", None),
            call("set_weight_penalty", player="1", enabled=True), call("set_ergo", player="1", value=200),
            call("query_selected_item", player="1"), call("query_humanity", player="1", amount=1), call("status"))
        self.assertEqual(page(initial)["connectionMode"], "launchOwned")
        enabled = set()
        for (feature, toggle), receipt in zip(features.items(), receipts):
            enabled.add(feature)
            report = page(receipt)
            self.assertEqual(report["shortcutFeedback"], "deferred")
            self.assertEqual({key for key in features if report["settings"][key]}, enabled)
            self.assertTrue(report["controls"][toggle]["value"])
            self.assertFalse(report["controls"][toggle]["active"])
            self.assertNotIn("issue", report["controls"][toggle])
        expected = {key: 1 for _, key, _ in factors}
        for (row, key, amount), receipt in zip(factors, receipts[len(features):]):
            expected[key] = amount
            self.assertEqual({name: page(receipt)["settings"][name] for name in expected}, expected)
            control = page(receipt)["controls"][row]
            self.assertEqual(control, {"value": amount, "readback": {"kind": "setting"}})
            self.assertEqual(page(receipt)["shortcutFeedback"], "deferred")
        zero, native, weight, wallet, item, humanity, retained = receipts[-7:]
        self.assertEqual(page(zero)["controls"]["criticalRate"], {"value": 0})
        self.assertEqual(page(native)["controls"]["criticalRate"], {"value": None})
        self.assertEqual(page(zero)["shortcutFeedback"], "deferred")
        for receipt in (weight, wallet, item, humanity): refused(receipt, "not_ready")
        self.assertEqual(page(retained)["settings"], page(native)["settings"])
        controls = page(retained)["controls"]
        for row in ("removeWeightPenalty", "ergo", "querySelectedItem", "increaseHumanity"):
            self.assertNotIn("binding", controls[row])
            self.assertIn("issue", controls[row])
        self.assertNotIn("value", controls["health"])
        self.assertEqual(self.trace(), ["status", "status"])

    def test_infinite_choices_are_independent_and_never_initialize_a_gauge(self):
        # Exercise actual Worker inputs, settings, and receipt projection. The
        # in-memory target deliberately cannot prove what happens during a
        # commercial-game action; it returns no observed Legion effect.
        features = (
            ("stamina", "keepStamina"), ("fable", "keepFable"),
            ("legion", "keepLegion"), ("durability", "keepDurability"),
            ("consumables", "keepConsumables"), ("pulseCells", "keepPulseCells"),
            ("holdConsumableBuffs", "holdConsumableBuffs"),
            ("keepSpecialGrindstone", "keepSpecialGrindstone"),
            ("keepReinforcementMaterials", "keepReinforcementMaterials"),
            ("health", "keepHealth"),
        )
        on = [call("set_feature", f"infinite-{feature}-on", feature=feature, enabled=True)
              for feature, _ in features]
        off = [call("set_feature", f"infinite-{feature}-off", feature=feature, enabled=False)
               for feature, _ in reversed(features)]
        opening = self.connect()
        replies = self.exchange(*opening, *on, on[-1], call("passive_status"),
                                call("status"), *off, call("status"),
                                scenario="eligible-durability")
        original = page(replies[len(opening) - 1])
        n = len(features)
        enabled = replies[len(opening):len(opening) + n]
        replay, passive, refreshed = replies[len(opening) + n:len(opening) + n + 3]
        disabled = replies[-n - 1:-1]
        gauges = ("health", "stamina", "fable", "legion", "durability", "ergo")
        self.assertEqual(original["controls"]["health"], vital(20, 100))
        self.assertEqual(original["controls"]["stamina"], vital(-2, 80))
        self.assertEqual(original["controls"]["fable"], vital(0, 300))
        self.assertEqual(original["controls"]["legion"], vital(35, 100))
        self.assertEqual(original["controls"]["durability"], vital(30, 50, weapon=True))
        states = set()

        def check(receipt):
            report = page(receipt)
            for feature, toggle in features:
                selected = feature in states
                self.assertEqual(report["settings"][feature], selected)
                self.assertEqual(report["controls"][toggle]["value"], selected)
                self.assertEqual(report["controls"][toggle]["active"], selected and feature != "legion")
            self.assertFalse(report["controls"]["preventDamage"]["active"])
            for gauge in gauges:
                expected = original["controls"][gauge]
                self.assertEqual(report["controls"][gauge], expected, gauge)
            for pseudo_gauge in ("consumables", "pulseCells", "buffDuration",
                                 "reinforcementMaterials", "specialGrindstoneCharges", "refill"):
                self.assertNotIn(pseudo_gauge, report["controls"])

        check(replies[len(opening) - 1])
        for (feature, _), receipt in zip(features, enabled):
            states.add(feature)
            check(receipt)
            self.assertEqual(page(receipt)["shortcutFeedback"],
                             "unconfirmed" if feature == "legion" else "enabled")
        self.assertEqual(enabled[-1], replay)
        for receipt in (passive, refreshed):
            check(receipt)
        for (feature, _), receipt in zip(reversed(features), disabled):
            states.remove(feature)
            check(receipt)
            self.assertEqual(page(receipt)["shortcutFeedback"], "disabled")
        check(replies[-1])
        self.assertEqual(self.trace(), ["status", "launch", "status", "connect", "status"] +
                         ["apply:" + request["id"] for request in on] + ["passive", "status"] +
                         ["apply:" + request["id"] for request in off] + ["status"])

    def test_direct_receipt_fields_keep_exact_omission_and_request_metadata(self):
        detached, launching, available, menu, selected, unchanged, ready, active, checked, rejected, after = self.exchange(
            call("status"), call("launch"), call("status"), call("connect"),
            call("set_feature", "select-health", feature="health", enabled=True), call("passive_status"), call("status"),
            call("set_feature", "select-stamina", feature="stamina", enabled=True), call("status"),
            call("set_ergo_gain", "definite-value", factor=1.5), call("status"),
        )
        ordinary_keys = {"connected", "waiting", "status", "detail", "controls", "settings", "connectionMode", "sessionIssues"}
        self.assertEqual(set(page(detached)), ordinary_keys)
        self.assertEqual(set(detached["result"]), {"workbench"})
        self.assertEqual(page(detached)["controls"]["health"], {"issue": {"key": "liesOfP.status.detail.notRunning"}})
        chosen = dict(page(selected))
        self.assertEqual(chosen.pop("shortcutFeedback"), "deferred")
        self.assertEqual(chosen, page(unchanged), "one-shot metadata leaked into a status receipt")
        self.assertEqual(page(available)["waiting"], True)
        self.assertNotIn("value", page(menu)["controls"]["stamina"])
        self.assertEqual(page(ready)["controls"]["stamina"], vital(-2, 80))
        self.assertEqual(page(ready)["controls"]["vitality"], progression(11))
        self.assertEqual(page(ready)["controls"]["ergo"], {"value": 4321, "binding": {"player": "1"}})
        self.assertNotIn("refill", page(ready)["controls"])
        effect = dict(page(active))
        self.assertEqual(effect.pop("shortcutFeedback"), "enabled")
        self.assertEqual(effect, page(checked))
        refused(rejected, "invalid_value")
        state = dict(rejected["state"]["workbench"])
        self.assertEqual(state.pop("notice"), {"text": {"key": "liesOfP.error.ergoGain", "arguments": []}, "tone": "warning"})
        self.assertEqual(state, page(after), "error metadata leaked or confirmed state changed")
        self.assertEqual(rejected["targetScope"], {"kind": "process", "pid": 42})
        self.assertNotIn("shortcutFeedback", state)
        self.assertNotIn("profiles", rejected["state"])

    def test_worker_debugger_entitlement(self):
        # Actual packaged fixture Worker, not merely a declaration. The Core
        # executable is untouched and is not part of this independent pack.
        expected = {"com.apple.security.cs.debugger": True}
        manifest = read(MODULE / "module.json")
        self.assertEqual(plistlib.loads((MODULE / manifest["buildRequirements"]["entitlements"]).read_bytes()), expected)

    def test_external_steam_launch_attach(self):
        # A running eligible copy is discoverable and attachable even though
        # this Worker did not launch or prepare it; no Trainer backup exists.
        # Passive discovery reads no
        # gameplay effect. A fresh default lease needs no redundant apply.
        status, passive, diagnostics, connected, ready = self.exchange(
            call("status"), call("passive_status"), call("diagnostics"), call("connect", "external-ready"), call("status"),
            scenario="external-debug-signed-no-record")
        for result in (status, passive):
            report = page(result)
            self.assertEqual(report["connectionMode"], "attachable")
            self.assertNotIn("connect", report.get("sessionIssues", {}))
            self.assertIn("issue", report["controls"]["prepareSignature"])
            self.assertIn("issue", report["controls"]["restoreSignature"])
        self.assertTrue(page(connected)["connected"])
        self.assertTrue(page(ready)["connected"])
        self.assertTrue(diagnostics["ok"], diagnostics)
        self.assertEqual(diagnostics["result"]["diagnostics"]["state"]["buildWarnings"],
                         ["Steam build metadata unavailable; executable UUID and bundle version verified."])
        self.assertEqual(self.trace(), ["status", "passive", "passive", "connect", "status"])

    def test_externally_signed_without_trainer_backup_cannot_restore(self):
        status, denied_restore, launched, available, connected = self.exchange(
            call("status"), call("restore"), call("launch"), call("status"), call("connect"),
            scenario="stopped-external-debug-signed-no-record")
        report = page(status)
        self.assertEqual(report["connectionMode"], "launchOwned")
        self.assertIn("issue", report["controls"]["prepareSignature"])
        self.assertEqual(report["controls"]["restoreSignature"]["issue"]["key"],
                         "liesOfP.manage.signing.conflict")
        refused(denied_restore, "incompatible")
        self.assertEqual(page(launched)["status"]["key"], "liesOfP.status.launching")
        self.assertEqual(page(available)["connectionMode"], "attachable")
        self.assertTrue(page(connected)["connected"])
        self.assertEqual(self.trace(), ["status", "restore-attempt", "launch", "status", "connect"])

    def test_external_unsigned_and_incompatible_are_distinct(self):
        for scenario, reason, error in (("external-stock", "signatureRequired", "attach_denied"),
                                         ("external-incompatible", "incompatible", "incompatible")):
            with self.subTest(scenario=scenario):
                home = self.base / self._testMethodName / scenario
                selected, status, offline_choice, retry, refused_prepare, after = self.exchange(
                    call("restore_settings", **legacy_settings(health=True)), call("status"),
                    call("set_feature", feature="health", enabled=False), call("connect"),
                    call("prepare"), call("status"), home=home, scenario=scenario)
                self.assertFalse(page(offline_choice)["settings"]["health"])
                refused(retry, error)
                self.assertEqual(retry["error"].get("code"), error)
                refused(refused_prepare, "game_running")
                for report in (page(status), retry["state"]["workbench"], page(after)):
                    self.assertEqual(report["status"]["key"], "liesOfP.status." + reason)
                    self.assertEqual(report["connectionMode"], "offlineOnly")
                    self.assertIn("connect", report["sessionIssues"])
                    self.assertEqual(report["currentIssues"][0]["text"]["key"], "liesOfP.status.detail." + reason)
                    self.assertEqual(report["currentIssues"][0]["id"] == "unsupportedGame", reason == "incompatible")
                    self.assertIn("issue", report["controls"]["prepareSignature"])
                    self.assertIn("issue", report["controls"]["restoreSignature"])
                self.assertTrue(page(selected)["settings"]["health"])
                self.assertFalse(page(after)["settings"]["health"])
                self.assertEqual(self.trace(home), ["status", "connect", "passive", "prepare-attempt", "status"])

    def test_speed_projects_native_float32_onto_the_exact_editor_grid(self):
        def wire(value):
            return struct.unpack("=f", struct.pack("=f", value))[0]
        *_, first, second = self.exchange(*self.connect(),
            call("set_game_speed", "float110", speed=1.1),
            call("set_game_speed", "float120", speed=1.2),
            scenario="speed-float32")
        for receipt, chosen in ((first, 1.1), (second, 1.2)):
            report = page(receipt)
            self.assertEqual(report["settings"]["speed"], chosen)
            self.assertEqual(report["controls"]["gameSpeed"]["value"], chosen)
            self.assertEqual(report["controls"]["gameSpeed"]["readback"], {"kind": "configured", "value": wire(chosen)})
            self.assertNotEqual(wire(chosen), chosen)
        *_, other = self.exchange(*self.connect(), scenario="speed-non-grid",
                                 home=self.base / "external-non-grid")
        report = page(other)
        observed = wire(1.105)
        self.assertEqual(report["settings"]["speed"], 1)
        self.assertEqual(report["controls"]["gameSpeed"]["value"], observed)
        self.assertEqual(report["controls"]["gameSpeed"]["readback"], {"kind": "configured", "value": observed})

    def test_one_time_explicit_preparation_and_ordinary_launch(self):
        chosen, status, prepared, repeated, refresh, launched, duplicate, available, connected, ready, explicit = self.exchange(
            call("restore_settings", **legacy_settings(health=True, speed=1.5)), call("status"),
            call("prepare"), call("prepare"), call("status"), call("launch"), call("launch"), call("status"),
            call("connect", "prepared-connect"), call("status"), call("set_game_speed", "explicit-speed", speed=1.5),
            scenario="stopped-stock")
        self.assertNotIn("issue", page(status)["controls"]["prepareSignature"])
        self.assertIn("issue", page(status)["controls"]["restoreSignature"])
        self.assertIn("issue", page(prepared)["controls"]["prepareSignature"])
        self.assertNotIn("issue", page(prepared)["controls"]["restoreSignature"])
        self.assertEqual(page(prepared)["settings"], page(chosen)["settings"])
        refused(repeated, "incompatible")
        self.assertNotIn("issue", page(refresh)["controls"]["restoreSignature"])
        self.assertEqual(page(launched)["status"]["key"], "liesOfP.status.launching")
        refused(duplicate, "game_running")
        self.assertEqual(page(available)["connectionMode"], "attachable")
        self.assertTrue(page(connected)["connected"])
        self.assertTrue(page(ready)["controls"]["keepHealth"]["active"])
        self.assertEqual(page(ready)["settings"]["speed"], 1.5)
        self.assertEqual(page(ready)["controls"]["gameSpeed"]["value"], 1)
        self.assertEqual(page(ready)["controls"]["gameSpeed"]["readback"]["value"], 1)
        self.assertEqual(page(explicit)["controls"]["gameSpeed"]["readback"]["value"], 1.5)
        trace = self.trace()
        self.assertEqual(trace.count("prepare-signature"), 1)
        self.assertEqual(trace.count("prepare-attempt"), 2)
        self.assertEqual(trace.count("launch"), 1)  # second request refused before dispatch
        self.assertEqual(trace.count("apply:prepared-connect"), 1)
        self.assertEqual(trace.count("connect"), 1)

    def test_restore_and_unprepared_or_unsupported_steam_launch(self):
        for scenario, reason in (("stopped-stock", "signatureRequired"), ("stopped-incompatible", "incompatible")):
            with self.subTest(scenario=scenario):
                home = self.base / self._testMethodName / scenario
                requests = [call("status")]
                if scenario == "stopped-stock": requests.extend([call("prepare"), call("restore")])
                results = self.exchange(*requests, call("launch"), call("status"), home=home, scenario=scenario)
                self.assertEqual(page(results[0])["connectionMode"], "launchOwned")
                if scenario == "stopped-stock":
                    self.assertIn("issue", page(results[-3])["controls"]["restoreSignature"])
                    self.assertNotIn("issue", page(results[-3])["controls"]["prepareSignature"])
                self.assertEqual(page(results[-2])["status"]["key"], "liesOfP.status.launching")
                self.assertEqual(page(results[-1])["status"]["key"], "liesOfP.status." + reason)
                self.assertEqual(page(results[-1])["connectionMode"], "offlineOnly")
                if scenario == "stopped-incompatible":  # Known while the game is closed.
                    self.assertEqual(page(results[0])["currentIssues"], [{"id": "unsupportedGame", "text": {
                        "key": "liesOfP.status.detail.incompatible", "arguments": ["9.9.9 · Steam 1"]}}])
                trace = self.trace(home)
                self.assertEqual(trace.count("launch"), 1)
                self.assertEqual(trace.count("prepare-signature"), int(scenario == "stopped-stock"))
                self.assertEqual(trace.count("restore-signature"), int(scenario == "stopped-stock"))
                self.assertNotIn("connect", trace)

    def test_connection_and_observed_effects(self):
        (offline, launching, available, menu, ready, enabled, unconfirmed, dormant,
         speed, invalid_speed, wallet, replay,
         stale, ergo, invalid_ergo, refresh, disabled) = self.exchange(
            *self.connect(),
            call("set_feature", "health-on", feature="health", enabled=True),
            call("set_feature", "legion-on", feature="legion", enabled=True),
            call("set_feature", "durability-on", feature="durability", enabled=True),
            call("set_game_speed", "speed", speed=2.75),
            call("set_game_speed", "invalid-speed", speed=1.234),
            call("set_ergo", "wallet", player="1", value=123), call("set_ergo", "wallet", player="1", value=123),
            call("set_ergo", "stale-owner", player="01", value=123),
            call("set_ergo", "zero-ergo", player="1", value=0),
            call("set_ergo", "invalid-ergo", player="1", value=-1),
            call("status"), call("disable_all", "disable"),
        )
        self.assertEqual(page(offline)["connectionMode"], "launchOwned")
        self.assertEqual(page(offline)["controls"]["gameSpeed"]["readback"], {"kind": "setting"})
        self.assertEqual(page(launching)["status"]["key"], "liesOfP.status.launching")
        self.assertEqual(page(available)["connectionMode"], "attachable")
        self.assertTrue(page(menu)["connected"])
        self.assertEqual(page(menu)["controls"]["gameSpeed"]["readback"], {"kind": "setting"})
        for key in ("health", "stamina", "fable", "legion", "ergo", "durability"):
            ctl = page(menu)["controls"][key]
            self.assertNotIn("value", ctl)
            self.assertNotIn("binding", ctl)
            self.assertIn("issue", ctl)
        controls = page(ready)["controls"]
        self.assertEqual(controls["health"]["value"], 20)
        self.assertEqual(controls["maxHealth"], {"value": 100, "binding": {"player": "1"}})
        self.assertEqual(controls["stamina"]["value"], -2)
        self.assertEqual(controls["fable"]["value"], 0)
        self.assertEqual(controls["vitality"], progression(11))
        self.assertNotIn("refill", controls)
        self.assertEqual(controls["ergo"]["binding"], {"player": "1"})
        self.assertEqual(page(enabled)["shortcutFeedback"], "enabled")
        self.assertTrue(page(enabled)["controls"]["keepHealth"]["active"])
        self.assertEqual(page(unconfirmed)["shortcutFeedback"], "unconfirmed")
        self.assertTrue(page(unconfirmed)["controls"]["keepLegion"]["value"])
        self.assertFalse(page(unconfirmed)["controls"]["keepLegion"]["active"])
        self.assertEqual(page(dormant)["shortcutFeedback"], "deferred")
        self.assertTrue(page(dormant)["controls"]["keepDurability"]["dormant"])
        self.assertFalse(page(dormant)["controls"]["keepDurability"]["active"])
        control = page(speed)["controls"]["gameSpeed"]
        self.assertEqual(control["value"], 2.75)
        self.assertEqual(control["readback"], {"kind": "configured", "value": 2.75})
        refused(invalid_speed, "invalid_value")
        for result in (speed, wallet):
            attrs = page(result)["controls"]
            self.assertEqual(attrs["vitality"], progression(11))
            self.assertEqual(attrs["vigor"], progression(12))
            self.assertEqual(attrs["capacity"], progression(13))
        self.assertEqual(page(wallet)["shortcutFeedback"], "completed")
        self.assertEqual(page(wallet)["controls"]["ergo"]["value"], 123)
        self.assertEqual(page(enabled)["controls"]["health"], vital(20, 100))
        for gauge in ("stamina", "fable", "legion"):
            self.assertEqual(page(enabled)["controls"][gauge], controls[gauge])
        self.assertEqual(wallet, replay)
        refused(stale, "stale_action")
        self.assertEqual(page(ergo)["controls"]["ergo"]["value"], 0)
        refused(invalid_ergo, "invalid_value")
        self.assertNotIn("shortcutFeedback", page(refresh))
        self.assertEqual(page(disabled)["shortcutFeedback"], "disabled")
        self.assertEqual(page(disabled)["controls"]["gameSpeed"]["readback"]["value"], 1)
        self.assertEqual(page(disabled)["controls"]["ergo"]["value"], 0)
        self.assertEqual(page(disabled)["controls"]["vitality"], progression(11))
        self.assertTrue(all(v == 0 for v in page(disabled)["settings"]["attributes"].values()))
        trace = self.trace()
        self.assertEqual(trace.count("ergo:wallet:1:123"), 1)
        self.assertIn("ergo:zero-ergo:1:0", trace)
        self.assertNotIn("apply:invalid-speed", trace)
        self.assertFalse(any("stale-owner" in line or "invalid-ergo" in line for line in trace))

    def test_unsupported_events_fail_closed_without_erasing_intent(self):
        resources = ("health", "stamina", "fable", "legion", "durability", "invulnerability", "consumables", "pulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone")
        attributes = ("vitality", "vigor", "capacity", "motivity", "technique", "advance")
        resources += ("dropRate100", "flight")
        retained = dict.fromkeys(resources, True)
        retained["criticalRate"] = 25
        retained.update(speed=1.5, ergoGain=2.5, damageFactor=2, defenseFactor=.5, movementFactor=1.5,
                        guardFactor=2, attackSpeedFactor=.75, enemyAnimationFactor=.5, weightPenalty=True, attributes=dict.fromkeys(attributes, 7))
        controls = ("keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability", "preventDamage",
                    "keepConsumables", "keepPulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone", "enemyAnimationMultiplier", "gameSpeed", "ergoGainMultiplier", "damageMultiplier", "defenseMultiplier",
                    "movementSpeedMultiplier", "perfectGuardMultiplier", "attackSpeedMultiplier")
        controls += ("dropRate100", "flight", "criticalRate")
        denials = [call("set_feature", feature=field, enabled=False) for field in resources]
        denials.append(call("set_critical_rate", value=None))
        denials += [call("set_game_speed", speed=1), call("set_ergo_gain", factor=1),
                    call("set_damage_multiplier", factor=1), call("set_defense_multiplier", factor=1),
                    call("set_movement_multiplier", factor=1), call("set_perfect_guard_multiplier", factor=1), call("set_attack_speed_multiplier", factor=1), call("set_enemy_animation_multiplier", factor=1)]
        issue_key = "liesOfP.error.eventUnavailable"

        def unavailable(receipt):
            report = page(receipt)
            self.assertEqual(report["settings"], retained)
            for control in controls:
                self.assertEqual(report["controls"][control]["issue"]["key"], issue_key)
                self.assertFalse(report["controls"][control].get("active", False))
                self.assertFalse(report["controls"][control].get("dormant", False))
            weight = report["controls"]["removeWeightPenalty"]
            self.assertFalse(weight["value"])
            self.assertNotIn("active", weight)
            self.assertNotIn("binding", weight)
            self.assertIn("issue", weight)
            return report

        replies = self.exchange(
            call("restore_settings", **retained), call("status"),
            call("set_game_speed", speed=0.24), call("status"),
            *self.connect(), *denials,
            call("set_ergo", "explicit-ergo", player="1", value=4322), call("status"),
            scenario="unsupported-events",
        )
        n = len(denials)
        for receipt in (replies[0], replies[1], replies[3]):
            report = page(receipt)
            self.assertEqual(report["settings"], retained)
            self.assertTrue(all("issue" not in report["controls"][row] for row in controls))
        refused(replies[2], "invalid_value")
        ready = unavailable(replies[8])
        self.assertTrue(ready["connected"])
        self.assertEqual(ready["controls"]["health"]["value"], 20)
        self.assertEqual(ready["settings"]["speed"], 1.5)
        self.assertEqual(ready["controls"]["gameSpeed"]["value"], 1)
        self.assertEqual(ready["controls"]["gameSpeed"]["readback"], {"kind": "configured", "value": 1})
        self.assertEqual(ready["controls"]["ergoGainMultiplier"]["value"], 2.5)
        self.assertEqual(ready["controls"]["ergoGainMultiplier"]["readback"], {"kind": "setting"})
        for control, value in (("damageMultiplier", 2), ("defenseMultiplier", .5), ("movementSpeedMultiplier", 1.5),
                               ("perfectGuardMultiplier", 2), ("attackSpeedMultiplier", .75), ("enemyAnimationMultiplier", .5)):
            self.assertEqual(ready["controls"][control]["value"], value)
            self.assertEqual(ready["controls"][control]["readback"], {"kind": "setting"})
        self.assertEqual(ready["controls"]["vitality"], progression(11))  # retained legacy target is not a reading
        for receipt in replies[9:9+n]:
            refused(receipt, "not_ready")
            self.assertEqual(receipt["error"]["presentation"], issue_key)
        ergo, last = replies[-2:]
        self.assertEqual(page(ergo)["shortcutFeedback"], "completed")
        self.assertEqual(page(ergo)["controls"]["ergo"]["value"], 4322)
        unavailable(last)
        trace = self.trace()
        self.assertFalse(any(line.startswith("apply:") for line in trace), trace)
        self.assertEqual(trace.count("ergo:explicit-ergo:1:4322"), 1)

    def test_detached_toggle_off_acknowledges_only_saved_intent(self):
        _, selected, cleared = self.exchange(
            call("status"), call("set_feature", "detached-on", feature="health", enabled=True),
            call("set_feature", "detached-off", feature="health", enabled=False))
        self.assertEqual(cleared["targetScope"], {"kind": "independent"})
        self.assertEqual(page(selected)["shortcutFeedback"], "deferred")
        self.assertFalse(page(cleared)["controls"]["keepHealth"]["value"])
        self.assertFalse(page(cleared)["controls"]["keepHealth"]["active"])
        self.assertEqual(page(cleared)["shortcutFeedback"], "disabled")
        self.assertEqual(self.trace(), ["status"])

    def test_invulnerability_is_independent_pure_pre_reaction_policy(self):
        # An old explicit preference can be admitted by a newly verified
        # lease, but remains pure dormant intent until a genuine owner.
        # Keep Health is a different debit policy; the mock has no hits.
        retained = {"health": False, "stamina": False, "fable": False, "legion": False,
                    "durability": False, "invulnerability": True, "speed": 1,
                    "attributes": dict.fromkeys(("vitality", "vigor", "capacity", "motivity", "technique", "advance"), 7)}
        (restored, initial, launching, available, menu, menu_off, menu_on, passive, ready,
         both, health_only, neither, prevent_only, both_again, cleared) = self.exchange(
            call("restore_settings", **retained), *self.connect()[:-1],
            call("set_feature", "menu-prevent-off", feature="invulnerability", enabled=False),
            call("set_feature", "menu-prevent-on", feature="invulnerability", enabled=True),
            call("passive_status"), call("status"),
            call("set_feature", "health-on", feature="health", enabled=True),
            call("set_feature", "prevent-off", feature="invulnerability", enabled=False),
            call("set_feature", "health-off", feature="health", enabled=False),
            call("set_feature", "prevent-on", feature="invulnerability", enabled=True),
            call("set_feature", "health-on-again", feature="health", enabled=True),
            call("disable_all", "disable-all"),
        )
        for receipt in (restored, initial, available):
            report = page(receipt)
            self.assertTrue(report["settings"]["invulnerability"])
            self.assertFalse(report["controls"]["preventDamage"]["active"])
            self.assertFalse(report["controls"]["preventDamage"]["dormant"])
            self.assertNotIn("issue", report["controls"]["preventDamage"])
        for receipt in (menu, menu_on, passive):
            report = page(receipt)
            self.assertTrue(report["settings"]["invulnerability"])
            self.assertTrue(report["controls"]["preventDamage"]["dormant"])
            self.assertNotIn("active", report["controls"]["preventDamage"])
            self.assertFalse(report["settings"]["health"])
            self.assertNotIn("active", report["controls"]["keepHealth"])
            self.assertNotIn("issue", report["controls"]["preventDamage"])
            self.assertNotIn("value", report["controls"]["health"])
        self.assertFalse(page(menu_off)["settings"]["invulnerability"])
        self.assertFalse(page(menu_off)["controls"]["preventDamage"]["dormant"])
        self.assertNotIn("active", page(menu_off)["controls"]["preventDamage"])
        self.assertEqual(page(menu_off)["shortcutFeedback"], "deferred")
        self.assertEqual(page(menu_on)["shortcutFeedback"], "deferred")
        self.assertNotIn("shortcutFeedback", page(passive))
        for receipt, invul, health in ((ready, True, False), (both, True, True),
                                      (health_only, False, True), (neither, False, False),
                                      (prevent_only, True, False), (both_again, True, True),
                                      (cleared, False, False)):
            report = page(receipt)
            self.assertEqual(report["settings"]["invulnerability"], invul)
            self.assertEqual(report["settings"]["health"], health)
            controls = report["controls"]
            self.assertNotIn("invulnerability", controls, "Prevention must not add a second health metric")
            self.assertEqual(controls["preventDamage"]["active"], invul)
            self.assertFalse(controls["preventDamage"]["dormant"])
            self.assertNotIn("issue", controls["preventDamage"])
            self.assertNotIn("readback", controls["preventDamage"])
            self.assertNotIn("maximum", controls["preventDamage"])
            self.assertEqual(controls["keepHealth"]["active"], health)
            self.assertEqual(controls["health"], vital(20, 100),
                             "Neither Infinite Health nor Invincibility should heal HP.")
        self.assertEqual(page(prevent_only)["shortcutFeedback"], "enabled")
        self.assertEqual(page(health_only)["shortcutFeedback"], "disabled")
        self.assertEqual(page(cleared)["shortcutFeedback"], "disabled")
        self.assertEqual(self.trace(), ["status", "launch", "status", "connect", "apply:connect",
                                       "apply:menu-prevent-off", "apply:menu-prevent-on", "passive", "status",
                                       "apply:health-on", "apply:prevent-off", "apply:health-off",
                                       "apply:prevent-on", "apply:health-on-again", "disable-all:disable-all"])

    def test_selected_inventory_explicit_capture_ceiling_and_one_shot(self):
        def query(token):
            return call("query_selected_item", token, player="1")
        def update(token, nonce, qty, player="1"):
            return call("set_selected_item_count", token, player=player, selectedNonce=nonce, value=qty)
        n1, n2, n3, n4 = (str(4294967301+i) for i in range(4))
        (detached, initial, launching, available, menu, menu_denied, ready,
         no_capture, query1, passive, excessive, fractional, wrong_owner, stale_nonce, first,
         repeat, absent, query2, race, query3, status, stale_after_status, query4, final) = self.exchange(
            query("detached-query"), *self.connect()[:-1], query("menu-query"), call("status"),
            update("no-capture", n1, 5), query("query1"), call("passive_status"),
            update("too-high", n1, 13), update("fraction", n1, 5.5),
            update("wrong-owner", n1, 5, player="2"), update("wrong-nonce", n2, 5),
            update("first-set", n1, 7), update("reuse", n1, 8), call("status"),
            query("query2"), update("selected-race", n2, 9),
            query("query3"), call("status"), update("stale-status", n3, 10),
            query("query4"), update("last-set", n4, 12),
            scenario="selected-ordinary",
        )
        for receipt in (detached, menu_denied):
            refused(receipt, "not_ready")
        for receipt in (initial, available, menu):
            controls = page(receipt)["controls"]
            self.assertIn("issue", controls["querySelectedItem"])
            self.assertNotIn("binding", controls["querySelectedItem"])
            self.assertNotIn("value", controls["selectedItemCount"])
        self.assertEqual(page(ready)["controls"]["querySelectedItem"]["binding"], {"player": "1"})
        self.assertIn("issue", page(ready)["controls"]["selectedItemCount"])
        refused(no_capture, "stale_action")
        def capture(receipt, nonce, count):
            controls = page(receipt)["controls"]
            self.assertEqual(controls["selectedItemCount"], {"value": count, "ceiling": 12})
            self.assertEqual(controls["setSelectedItemCount"]["binding"], {"player": "1", "selectedNonce": nonce})
            self.assertEqual(controls["querySelectedItem"]["subject"], {
                "id": "item18", "title": {"key": "liesOfP.feature.selectedItem.rule18",
                                         "arguments": [str(count), "12", "2"]}})
            self.assertNotIn("selectedNonce", page(receipt)["settings"])
            self.assertFalse(any("wheel" in key.lower() for key in controls))
        capture(query1, n1, 4)
        self.assertEqual(page(query1), dict(page(passive), shortcutFeedback="completed"))
        for receipt in (excessive, fractional): refused(receipt, "invalid_value")
        for receipt in (wrong_owner, stale_nonce, repeat, race, stale_after_status): refused(receipt, "stale_action")
        for receipt, count in ((first, 7), (final, 12)):
            report = page(receipt)
            control = report["controls"]["selectedItemCount"]
            self.assertEqual(control["value"], count)
            self.assertEqual(control["ceiling"], 12)
            self.assertNotIn("binding", report["controls"]["setSelectedItemCount"])
            self.assertEqual(control["issue"]["key"], "liesOfP.feature.selectedItem.savePending")
            self.assertEqual(report["notice"], {"text": {"key": "liesOfP.feature.selectedItem.savePending"}, "tone": "information"})
            self.assertEqual(report["controls"]["health"], vital(20, 100))
            self.assertEqual(report["controls"]["ergo"]["value"], 4321)
        for receipt in (absent, status):
            self.assertNotIn("value", page(receipt)["controls"]["selectedItemCount"])
            self.assertNotIn("binding", page(receipt)["controls"]["setSelectedItemCount"])
        capture(query2, n2, 7)
        capture(query3, n3, 7)
        capture(query4, n4, 7)
        self.assertEqual(self.trace(), ["status", "launch", "status", "connect", "status",
            "selected-query:query1:1", "passive", f"selected-set:first-set:1:{n1}:7", "status",
            "selected-query:query2:1", "selected-refused:selected-race", "status",
            "selected-query:query3:1", "status", "selected-query:query4:1", f"selected-set:last-set:1:{n4}:12"])

    def test_selected_inventory_unavailable_and_unknown_never_replays(self):
        for scenario, action in (("selected-no-cap", None), ("selected-ordinary", "selected-unavailable"),
                                 ("selected-ordinary", "selected-lost"), ("selected-ordinary", "selected-malformed")):
            with self.subTest(action=action):
                home = self.base / ("selected-" + str(action))
                if action is None:
                    (*_, ready, denied) = self.exchange(*self.connect(),
                        call("query_selected_item", "denied", player="1"), home=home, scenario=scenario)
                    refused(denied, "not_ready")
                    self.assertIn("issue", page(ready)["controls"]["querySelectedItem"])
                    self.assertFalse(any(row.startswith("selected-") for row in self.trace(home)))
                    continue
                if action == "selected-unavailable":
                    (*_, denied, after) = self.exchange(*self.connect(),
                        call("query_selected_item", action, player="1"), call("status"), home=home, scenario=scenario)
                    refused(denied, "not_ready")
                    self.assertTrue(page(after)["connected"])
                    self.assertNotIn("value", page(after)["controls"]["selectedItemCount"])
                    self.assertEqual(self.trace(home).count("selected-query:selected-unavailable:1"), 1)
                    continue
                nonce = "4294967301"
                (*_, query, failed, blocked) = self.exchange(*self.connect(),
                    call("query_selected_item", "query", player="1"),
                    call("set_selected_item_count", action, player="1", selectedNonce=nonce, value=6),
                    call("set_selected_item_count", "blocked", player="1", selectedNonce=nonce, value=7),
                    home=home, scenario=scenario)
                self.assertEqual(page(query)["controls"]["selectedItemCount"]["value"], 4)
                refused(failed, "outcome_unknown")
                if action == "selected-malformed":
                    self.assertTrue(failed["error"]["completedUnconfirmed"])
                    refused(blocked, "not_ready")
                    self.assertNotIn("binding", failed["state"]["workbench"]["controls"]["setSelectedItemCount"])
                else:
                    refused(blocked, "outcome_unknown", earlier=True)
                    self.assertEqual(blocked["error"]["earlierRequestID"], action)
                trace = self.trace(home)
                self.assertEqual(trace.count(f"selected-set:{action}:1:{nonce}:6"), 1)
                self.assertFalse(any("blocked" in row for row in trace))

    def test_acquisition_stages_without_native_packets_and_confirms_exact_amount(self):
        h, w = "8589934597", "8589934598"
        def stage_h(id, amount): return call("stage_humanity_increase",id,player="1",humanityNonce=h,value=amount)
        def increase(id, amount, confirmed=True):
            return call("increase_humanity",id,player="1",humanityNonce=h,amount=amount,confirmed=confirmed)
        def stage_w(id, amount): return call("stage_wheel_grant",id,player="1",wheelNonce=w,value=amount)
        def grant(id, amount, confirmed=True):
            return call("grant_wheel",id,player="1",wheelNonce=w,amount=amount,confirmed=confirmed)
        (initial, launching, available, menu, denied, ready, read_h, invalid_h, staged_h, passive, unconfirmed_h,
         confirmed_h, read_w, invalid_w, staged_w, unconfirmed_w, confirmed_w, next_status) = self.exchange(
            *self.connect()[:-1],call("query_humanity","menu",player="1"),call("status"),
            call("query_humanity","humanity-read",player="1"),stage_h("too-high",1682),
            stage_h("stage-h",1),call("passive_status"),increase("missing-confirm",1,False),increase("confirm-h",1),
            call("query_wheel","wheel-read",player="1"),stage_w("too-many",9),stage_w("stage-w",8),
            grant("unconfirmed-wheel",8,False),grant("confirm-w",8),call("status"),scenario="acq-ordinary")
        refused(denied,"not_ready")
        for receipt in (initial,available,menu):
            self.assertIn("issue",page(receipt)["controls"]["queryHumanity"])
            self.assertNotIn("binding",page(receipt)["controls"]["increaseHumanity"])
        self.assertEqual(page(ready)["controls"]["queryHumanity"]["binding"],{"player":"1"})
        self.assertNotIn("binding",page(ready)["controls"]["increaseHumanity"])
        h_controls=page(read_h)["controls"]
        self.assertNotIn("capturedHumanity", h_controls)
        self.assertEqual(h_controls["humanityIncreaseAmount"]["selected"],1)
        self.assertNotIn("value", h_controls["humanityIncreaseAmount"])
        self.assertEqual(h_controls["humanityIncreaseAmount"]["ceiling"],1681)
        self.assertNotIn("binding",h_controls["increaseHumanity"])
        self.assertEqual(page(staged_h),page(passive))
        hc=page(staged_h)["controls"]
        self.assertEqual(hc["humanityIncreaseAmount"]["value"],1)
        self.assertEqual(hc["increaseHumanity"]["binding"],{"player":"1","humanityNonce":h,"amount":1})
        self.assertEqual(hc["increaseHumanity"]["subject"]["title"]["arguments"],["119","120","2"])
        refused(invalid_h,"invalid_value");refused(invalid_w,"invalid_value")
        refused(unconfirmed_h,"invalid_request");refused(unconfirmed_w,"invalid_request")
        h_done=page(confirmed_h)["controls"]
        self.assertNotIn("capturedHumanity", h_done)
        self.assertEqual(h_done["humanity"]["value"],120)
        self.assertEqual(h_done["humanityLevel"]["value"],2)
        self.assertEqual(h_done["increaseHumanity"]["issue"]["key"], "liesOfP.feature.acquisition.humanityPending")
        self.assertNotIn("binding",h_done["humanityIncreaseAmount"])
        self.assertNotIn("binding",h_done["increaseHumanity"])
        self.assertEqual(page(confirmed_h)["notice"]["text"]["key"],"liesOfP.feature.acquisition.humanityPending")
        # Legacy transport commands must never reintroduce a dedicated wheel panel.
        for receipt in (read_w, staged_w, confirmed_w, next_status):
            self.assertFalse(any("wheel" in key.lower() for key in page(receipt)["controls"]))
        self.assertEqual(page(confirmed_w)["notice"]["text"]["key"], "liesOfP.feature.selectedItem.savePending")
        for result in (confirmed_h,confirmed_w,staged_h,staged_w):
            self.assertEqual(page(result)["settings"],page(ready)["settings"])
            self.assertEqual(page(result)["controls"]["health"]["value"],20)
        self.assertEqual(self.trace(),["status","launch","status","connect","status","humanity-query:humanity-read:1",
            "passive",f"humanity-increase:confirm-h:1:{h}:1","wheel-query:wheel-read:1",f"wheel-grant:confirm-w:1:{w}:8","status"])

    def test_humanity_edit_retires_the_preview_before_the_amount_can_change(self):
        first, second = map(str, (8589934597, 8589934598))
        *_, preview, edit, stale, changed, forged = self.exchange(*self.connect(),
            call("query_humanity", "preview", player="1", amount=2),
            call("query_humanity", "edit", player="1", editNonce=first, amount=2),
            call("increase_humanity", "stale", player="1", humanityNonce=first, amount=2, confirmed=True),
            call("query_humanity", "changed", player="1", amount=3),
            call("increase_humanity", "forged", player="1", humanityNonce=second, amount=2, confirmed=True),
            scenario="acq-ordinary")
        for receipt, amount, nonce in ((preview, 2, first), (changed, 3, second)):
            controls = page(receipt)["controls"]
            self.assertFalse(controls["humanityIncreaseAmount"]["inputEnabled"])
            self.assertTrue(controls["queryHumanity"]["latched"])
            self.assertEqual(controls["queryHumanity"]["binding"], {"player": "1", "editNonce": nonce})
            self.assertEqual(controls["increaseHumanity"]["binding"], {"player": "1", "humanityNonce": nonce, "amount": amount})
        controls = page(edit)["controls"]
        self.assertNotIn("inputEnabled", controls["humanityIncreaseAmount"])
        self.assertEqual(controls["humanityIncreaseAmount"]["selected"],1)
        self.assertNotIn("value", controls["humanityIncreaseAmount"])
        self.assertNotIn("latched", controls["queryHumanity"])
        self.assertNotIn("binding", controls["increaseHumanity"])
        for receipt in (stale, forged): refused(receipt, "stale_action")
        self.assertEqual([t for t in self.trace() if t.startswith("humanity-")],
                         ["humanity-query:preview:1", "humanity-query:changed:1"])

    def test_acquisition_stale_drafts_and_unknown_never_replay(self):
        n1,n2,n3=(str(8589934597+i) for i in range(3))
        (*_, ready, first, staged, refreshed, stale_h, wheel, wheel_stage, new_h, stale_w, last, unstaged) = self.exchange(
            *self.connect(),call("query_humanity","first",player="1"),
            call("stage_humanity_increase","stage",player="1",humanityNonce=n1,value=1),call("status"),
            call("increase_humanity","stale-h",player="1",humanityNonce=n1,amount=1,confirmed=True),
            call("query_wheel","wheel",player="1"),call("stage_wheel_grant","stage-w",player="1",wheelNonce=n2,value=1),
            call("query_humanity","new-h",player="1"),
            call("grant_wheel","stale-w",player="1",wheelNonce=n2,amount=1,confirmed=True),
            call("query_humanity","last",player="1"),
            call("increase_humanity","unstaged",player="1",humanityNonce=str(int(n3)+1),amount=1,confirmed=True),
            scenario="acq-ordinary")
        for result in (stale_h,stale_w,unstaged): refused(result,"stale_action")
        self.assertNotIn("binding",page(refreshed)["controls"]["increaseHumanity"])
        self.assertNotIn("grantWheel", page(new_h)["controls"])
        self.assertFalse(any("humanity-increase" in row or "wheel-grant" in row for row in self.trace()))
        # Native stale after a valid staged confirmation, outcome unknown, and
        # malformed positive receipt are distinct; no action may replay.
        for kind, action in (("humanity","acq-race"),("humanity","acq-lost"),("wheel","acq-malformed")):
            with self.subTest(kind=kind,action=action):
                home=self.base / ("acq-"+kind+"-"+action)
                query,stage,commit,key=(("query_humanity","stage_humanity_increase","increase_humanity","humanityNonce")
                                       if kind=="humanity" else ("query_wheel","stage_wheel_grant","grant_wheel","wheelNonce"))
                (*_, capture, staged, failed, retry) = self.exchange(*self.connect(),
                    call(query,"query",player="1"),call(stage,"stage",player="1",value=1,**{key:n1}),
                    call(commit,action,player="1",amount=1,confirmed=True,**{key:n1}),
                    call(commit,"repeat",player="1",amount=1,confirmed=True,**{key:n1}),
                    scenario="acq-ordinary",home=home)
                if action=="acq-race":
                    refused(failed,"stale_action");refused(retry,"stale_action")
                    self.assertIn("humanity-refused:acq-race",self.trace(home))
                else:
                    refused(failed, "outcome_unknown")
                    if action == "acq-malformed":
                        self.assertTrue(failed["error"]["completedUnconfirmed"])
                        refused(retry, "not_ready")
                    else:
                        refused(retry, "outcome_unknown", earlier=True)
                        self.assertEqual(retry["error"]["earlierRequestID"], action)
                    self.assertEqual(sum(action in r for r in self.trace(home)),1)
                self.assertFalse(any("repeat" in r for r in self.trace(home)))

    def test_only_admitted_native_preferences_are_projected(self):
        retained = {"health": True, "stamina": False, "fable": False, "legion": False,
                    "durability": False, "invulnerability": True, "speed": 1.5, "ergoGain": 3,
                    "damageFactor": 2, "defenseFactor": .5, "movementFactor": 1.5, "guardFactor": 2, "attackSpeedFactor": .75,
                    "weightPenalty": True, "consumables": True, "pulseCells": True,
                    "visualConcealment": True, "retainDeathErgo": True, "oneHitOrdinary": True, "lightDash": True,
                    "preventEnvironmentalBuildup": True, "holdConsumableBuffs": True, "ordinaryStagger": True, "keepReinforcementMaterials": True, "keepSpecialGrindstone": True, "enemyAnimationFactor": .5,
                    "attributes": dict.fromkeys(("vitality", "vigor", "capacity", "motivity", "technique", "advance"), 7)}
        (*_, ready, denied_invulnerability, denied_speed, denied_gain, denied_consumables, denied_damage, denied_defense,
         denied_movement, denied_guard, denied_attack, denied_weight, off) = self.exchange(
            call("restore_settings", **retained), *self.connect(),
            call("set_feature", "unavailable-invulnerability", feature="invulnerability", enabled=False),
            call("set_game_speed", "unavailable-speed", speed=1),
            call("set_ergo_gain", "unavailable-gain", factor=1),
            call("set_feature", "unavailable-consumables", feature="consumables", enabled=False),
            call("set_damage_multiplier", "unavailable-damage", factor=1), call("set_defense_multiplier", "unavailable-defense", factor=1),
            call("set_movement_multiplier", "unavailable-movement", factor=1), call("set_perfect_guard_multiplier", "unavailable-guard", factor=1),
            call("set_attack_speed_multiplier", "unavailable-attack-speed", factor=1),
            call("set_weight_penalty", "unavailable-weight", player="1", enabled=True),
            call("set_feature", "disable-health", feature="health", enabled=False),
            scenario="health-only")
        report = page(ready)
        retained.update(dropRate100=False, flight=False, criticalRate=None)
        self.assertEqual(report["settings"], retained)
        self.assertTrue(report["controls"]["keepHealth"]["active"])
        self.assertNotIn("issue", report["controls"]["keepHealth"])
        self.assertNotIn("active", report["controls"]["preventDamage"])
        self.assertEqual(report["controls"]["preventDamage"]["issue"]["key"], "liesOfP.error.eventUnavailable")
        refused(denied_invulnerability, "not_ready")
        refused(denied_speed, "not_ready")
        refused(denied_gain, "not_ready")
        refused(denied_consumables, "not_ready")
        refused(denied_damage, "not_ready")
        refused(denied_defense, "not_ready")
        for result in denied_movement, denied_guard, denied_attack, denied_weight: refused(result, "not_ready")
        for control in ("ergoGainMultiplier", "damageMultiplier", "defenseMultiplier", "movementSpeedMultiplier", "perfectGuardMultiplier", "attackSpeedMultiplier", "enemyAnimationMultiplier"):
            self.assertEqual(report["controls"][control]["readback"], {"kind": "setting"})
        self.assertNotIn("active", report["controls"]["keepConsumables"])
        self.assertNotIn("active", report["controls"]["keepPulseCells"])
        for control in ("visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone"):
            self.assertNotIn("active", report["controls"][control])
            self.assertIn("issue", report["controls"][control])
        self.assertFalse(report["controls"]["removeWeightPenalty"]["value"])
        self.assertNotIn("binding", report["controls"]["removeWeightPenalty"])
        self.assertNotIn("active", report["controls"]["removeWeightPenalty"])
        self.assertEqual(page(off)["settings"], dict(retained, health=False))
        self.assertFalse(page(off)["controls"]["keepHealth"]["active"])
        trace = self.trace()
        self.assertIn("apply:connect", trace)
        self.assertIn("apply:disable-health", trace)
        self.assertNotIn("apply:unavailable-invulnerability", trace)
        self.assertNotIn("apply:unavailable-speed", trace)
        self.assertNotIn("apply:unavailable-gain", trace)
        self.assertNotIn("apply:unavailable-consumables", trace)
        self.assertNotIn("apply:unavailable-damage", trace)
        self.assertNotIn("apply:unavailable-defense", trace)
        for token in ("unavailable-movement", "unavailable-guard", "unavailable-attack-speed"):
            self.assertNotIn("apply:"+token, trace)
        self.assertFalse(any(line.startswith("weight:") for line in trace))

    def test_menu_blocks_one_shots_and_reconnect_restores_only_intent(self):
        (initial, launching, available, menu, selected, item, ergo, passive, ready,
         disconnected, reconnected, next_ready) = self.exchange(
            *self.connect()[:-1], call("set_feature", "menu-choice", feature="fable", enabled=True),
            call("query_selected_item", "menu-item", player="1"), call("set_ergo", "menu-ergo", player="1", value=5),
            call("passive_status"), call("status"), call("disconnect", "menu-detach"),
            call("connect", "menu-reconnect"), call("status"),
        )
        self.assertEqual(page(selected)["shortcutFeedback"], "deferred")
        self.assertTrue(page(selected)["settings"]["fable"])
        self.assertTrue(page(selected)["controls"]["keepFable"]["dormant"])
        self.assertNotIn("active", page(menu)["controls"]["keepFable"])
        refused(item, "not_ready")
        refused(ergo, "not_ready")
        self.assertNotIn("binding", page(passive)["controls"]["ergo"])
        self.assertTrue(page(ready)["controls"]["keepFable"]["active"])
        self.assertFalse(page(disconnected)["connected"])
        self.assertTrue(page(reconnected)["settings"]["fable"])
        self.assertTrue(page(reconnected)["controls"]["keepFable"]["dormant"])
        self.assertEqual(page(next_ready)["controls"]["ergo"]["binding"], {"player": "2"})
        self.assertEqual(page(next_ready)["controls"]["ergo"]["value"], 4321)
        trace = self.trace()
        self.assertIn("apply:menu-choice", trace)
        self.assertTrue(all(not line.startswith(("selected-query:", "ergo:")) for line in trace))
        self.assertIn("disconnect:menu-detach", trace)
        self.assertIn("apply:menu-reconnect", trace)

    def test_local_session_cleanup_does_not_submit_live_work(self):
        for method in ("disconnect_local", "disable_all_local", "quit_local"):
            with self.subTest(method=method):
                home = self.base / method
                (*_, selected, lost, local, passive) = self.exchange(
                    *self.connect(), call("set_feature", "confirmed", feature="health", enabled=True),
                    call("set_feature", "unknown", feature="stamina", enabled=True),
                    call(method, "cleanup"), call("passive_status"), home=home)
                refused(lost, "outcome_unknown")
                self.assertTrue(page(selected)["settings"]["health"])
                self.assertEqual(page(local)["settings"]["health"], method == "disconnect_local")
                self.assertEqual(local["targetScope"], {"kind": "independent"})
                self.assertEqual(page(local)["notice"]["text"]["key"], "liesOfP.error.localCleanupOnly")
                self.assertEqual(page(passive)["status"]["key"], "host.status.restartRequired")
                self.assertFalse(page(passive)["connected"])
                self.assertNotIn("binding", page(passive)["controls"]["ergo"])
                trace = self.trace(home)
                self.assertEqual(trace[trace.index("apply:unknown")+1:], ["passive", "passive"])

    def test_unrelated_policy_preserves_exact_owned_clamped_speed(self):
        (*_, rejected, observed, toggle, explicit, cleared) = self.exchange(
            *self.connect(), call("set_game_speed", "speed-clamp", speed=3),
            call("status"), call("set_feature", "independent-toggle", feature="stamina", enabled=True),
            call("set_game_speed", "explicit-speed", speed=1.5), call("disable_all"))
        refused(rejected, "outcome_unknown")
        self.assertTrue(rejected["error"]["completedUnconfirmed"])
        self.assertEqual(page(observed)["controls"]["gameSpeed"]["readback"]["value"], 2)
        self.assertEqual(page(observed)["settings"]["speed"], 1)
        self.assertEqual(page(toggle)["controls"]["gameSpeed"]["readback"]["value"], 2)
        self.assertTrue(page(toggle)["controls"]["keepStamina"]["active"])
        self.assertEqual(page(explicit)["controls"]["gameSpeed"]["readback"]["value"], 1.5)
        self.assertEqual(page(cleared)["controls"]["gameSpeed"]["readback"]["value"], 1)

    def test_completed_edit_receipt_does_not_publish_retired_scene(self):
        (*_, completed, denied, passive, observed, stale, updated) = self.exchange(
            *self.connect(), call("set_ergo", "retired-success", player="1", value=100),
            call("set_ergo", "before-read", player="1", value=101),
            call("passive_status"), call("status"),
            call("set_ergo", "old-player", player="1", value=102),
            call("set_ergo", "new-player", player="2", value=103))
        self.assertEqual(page(completed)["shortcutFeedback"], "completed")
        for receipt in (completed, passive):
            report = page(receipt)
            self.assertEqual(report["status"]["key"], "liesOfP.status.awaitingObservation")
            self.assertNotIn("binding", report["controls"]["ergo"])
            self.assertNotIn("value", report["controls"]["ergo"])
        refused(denied, "not_ready")
        self.assertEqual(page(observed)["controls"]["ergo"]["binding"], {"player": "2"})
        self.assertEqual(page(observed)["controls"]["ergo"]["value"], 4321)
        refused(stale, "stale_action")
        self.assertEqual(page(updated)["controls"]["ergo"]["value"], 103)
        self.assertEqual([r for r in self.trace() if r.startswith("ergo:")],
                         ["ergo:retired-success:1:100", "ergo:new-player:2:103"])

    def test_loading_stops_new_writes_until_a_fresh_read(self):
        (*_, rejected, blocked, status, edited) = self.exchange(
            *self.connect(), call("set_feature", "loading-write", feature="stamina", enabled=True),
            call("set_ergo", "before-read", player="1", value=8), call("status"),
            call("set_ergo", "after-read", player="1", value=9))
        refused(rejected, "runtime_not_ready")
        self.assertEqual(rejected["state"]["workbench"]["status"]["key"], "liesOfP.status.awaitingObservation")
        refused(blocked, "not_ready")
        self.assertEqual(page(status)["controls"]["ergo"]["binding"], {"player": "1"})
        self.assertEqual(page(edited)["controls"]["ergo"]["value"], 9)
        self.assertEqual([r for r in self.trace() if r.startswith("ergo:")], ["ergo:after-read:1:9"])

    def test_unknown_fence_and_process_replacement(self):
        (*_, selected, performed, lost, denied, fenced, retry, replaced, menu, ready) = self.exchange(
            *self.connect(), call("set_feature", "confirmed", feature="health", enabled=True),
            call("set_ergo", "once", player="1", value=333),
            call("set_feature", "unknown", feature="stamina", enabled=True),
            call("set_game_speed", "blocked", speed=1.5), call("status"),
            call("connect", "fenced-connect"), call("status"), call("connect", "new-process"), call("status"),
        )
        self.assertTrue(page(selected)["settings"]["health"])
        self.assertEqual(page(performed)["controls"]["ergo"]["value"], 333)
        refused(lost, "outcome_unknown")
        self.assertEqual(lost["targetScope"], {"kind": "process", "pid": 42})
        error_page = lost["state"]["workbench"]
        self.assertTrue(error_page["settings"]["health"])
        self.assertFalse(error_page["settings"]["stamina"])
        self.assertNotIn("binding", error_page["controls"]["ergo"])
        self.assertNotIn("shortcutFeedback", error_page)
        # This independent preference is permitted but cannot touch that process.
        self.assertEqual(page(denied)["shortcutFeedback"], "deferred")
        self.assertEqual(page(denied)["settings"]["speed"], 1.5)
        self.assertEqual(denied["targetScope"], {"kind": "independent"})
        self.assertEqual(page(fenced)["status"]["key"], "host.status.restartRequired")
        self.assertEqual(page(fenced)["detail"]["key"], "liesOfP.status.detail.restartRequired")
        # The shared token lets Core de-duplicate its own process fence issue.
        # The per-game detailed explanation remains in the session state.
        self.assertEqual(page(fenced)["currentIssues"][0]["text"]["key"], "host.status.restartRequired")
        self.assertEqual(page(fenced)["controls"]["gameSpeed"]["readback"], {"kind": "setting"})
        self.assertNotIn("binding", page(fenced)["controls"]["ergo"])
        refused(retry, "outcome_unknown", earlier=True)
        self.assertEqual(retry["error"]["earlierRequestID"], "unknown")
        self.assertEqual(page(replaced)["connectionMode"], "attachable")
        self.assertTrue(page(menu)["settings"]["health"])
        self.assertFalse(page(menu)["settings"]["stamina"])
        self.assertEqual(page(ready)["controls"]["ergo"]["binding"], {"player": "2"})
        self.assertTrue(page(ready)["controls"]["keepHealth"]["active"])
        self.assertEqual(page(ready)["controls"]["health"]["value"], 20)
        self.assertEqual(page(ready)["controls"]["ergo"]["value"], 4321)
        trace = self.trace()
        self.assertEqual(trace.count("apply:unknown"), 1)
        self.assertEqual(trace.count("ergo:once:1:333"), 1)
        self.assertIn("apply:new-process", trace)
        self.assertNotIn("apply:blocked", trace)
        self.assertNotIn("apply:fenced-connect", trace)
        self.assertEqual(trace.count("status"), 6)  # explicit reads only, never recover an unknown write

    def test_scene_race_preserves_same_lease_and_rejects_old_binding(self):
        (*_, selected, rejected, stale, proper, observed) = self.exchange(
            *self.connect(), call("set_feature", "durable", feature="fable", enabled=True),
            call("set_ergo", "scene-race", player="1", value=10),
            call("set_ergo", "old-owner", player="1", value=5),
            call("set_ergo", "new-owner", player="2", value=5), call("status"),
        )
        self.assertTrue(page(selected)["settings"]["fable"])
        refused(rejected, "stale_action")
        recovered = rejected["state"]["workbench"]
        self.assertTrue(recovered["connected"])
        self.assertEqual(recovered["controls"]["ergo"]["binding"], {"player": "2"})
        self.assertTrue(recovered["controls"]["keepFable"]["active"])
        self.assertEqual(rejected["targetScope"], {"kind": "process", "pid": 42})
        refused(stale, "stale_action")
        self.assertEqual(page(proper)["controls"]["ergo"]["value"], 5)
        self.assertEqual(page(observed)["controls"]["ergo"]["binding"], {"player": "2"})
        trace = self.trace()
        self.assertIn("stale:scene-race", trace)
        self.assertNotIn("ergo:scene-race:1:10", trace)
        self.assertNotIn("ergo:old-owner:1:5", trace)
        self.assertIn("ergo:new-owner:2:5", trace)
        self.assertEqual(trace.count("connect"), 1)
        self.assertEqual(trace[trace.index("stale:scene-race") + 1], "status")

    def test_refusal_refresh_retires_only_the_replaced_players_unlocked_factors(self):
        for token, owner in (("scene-race", "2"), ("gauge-race", "1")):
            with self.subTest(token=token):
                home = self.base / token
                *_, rejected, fresh = self.exchange(
                    *self.connect(), call("set_damage_multiplier", factor=1.5),
                    call("set_defense_multiplier", factor=.5),
                    call("lock_multiplier", metric="damageMultiplier", locked=True),
                    call("set_ergo", token, player="1", value=10),
                    call("set_feature", "other", feature="stamina", enabled=True), home=home,
                )
                refused(rejected, "stale_action" if owner == "2" else "not_ready")
                for report in (rejected["state"]["workbench"], page(fresh)):
                    controls = report["controls"]
                    self.assertEqual(controls["ergo"]["binding"], {"player": owner})
                    self.assertTrue(controls["damageMultiplierLock"]["active"])
                    self.assertEqual(controls["damageMultiplier"]["readback"]["value"], 1.5)
                    expected = 1 if owner == "2" else .5
                    self.assertEqual(controls["defenseMultiplier"]["value"], expected)
                    self.assertEqual(controls["defenseMultiplier"]["readback"]["value"], expected)
                self.assertNotIn(f"ergo:{token}:1:10", self.trace(home))

    def test_ergo_edits_preserve_the_original_unknown_request(self):
        *_, lost, set_ergo, lock, unlock = self.exchange(
            *self.connect(), call("set_feature", "unknown", feature="stamina", enabled=True),
            call("set_ergo", "blocked-edit", player="1", value=30),
            call("lock_ergo", "blocked-lock", player="1", locked=True),
            call("lock_ergo", "blocked-unlock", player="1", locked=False),
        )
        refused(lost, "outcome_unknown")
        for receipt in (set_ergo, lock, unlock):
            refused(receipt, "outcome_unknown", earlier=True)
            self.assertEqual(receipt["error"]["earlierRequestID"], "unknown")
        self.assertFalse(any(line.startswith(("ergo:", "balance-lock:")) for line in self.trace()))

    def test_definite_business_refusals_retain_only_fresh_current_lease(self):
        (*_, chosen, invalid, invalid_value, unavailable, proper) = self.exchange(
            *self.connect(), call("set_feature", "chosen", feature="health", enabled=True),
            call("set_feature", "definite-invalid", feature="stamina", enabled=True),
            call("set_ergo_gain", "definite-value", factor=1.5),
            call("set_feature", "definite-not-ready", feature="fable", enabled=True),
            call("set_ergo", "after-refusal", player="1", value=90),
        )
        for rejected, code, token in [(invalid, "invalid_request", "definite-invalid"),
                                      (invalid_value, "invalid_value", "definite-value"),
                                      (unavailable, "not_ready", "definite-not-ready")]:
            refused(rejected, code)
            state = rejected["state"]["workbench"]
            self.assertTrue(state["connected"])
            self.assertEqual(state["controls"]["ergo"]["binding"], {"player": "1"})
            self.assertEqual(state["settings"], page(chosen)["settings"])
            trace = self.trace()
            self.assertEqual(trace.count("apply:" + token), 1)
            self.assertEqual(trace[trace.index("apply:" + token) + 1], "status")
        self.assertEqual(page(proper)["controls"]["ergo"]["value"], 90)
        self.assertEqual(self.trace().count("connect"), 1)

    def test_disable_all_refusals_keep_the_usable_lease_without_repeating_cleanup(self):
        cases = (("disable-refused", "not_ready"), ("disable-loading", "runtime_not_ready"),
                 ("disable-unconfirmed", "outcome_unknown"))
        for token, code in cases:
            with self.subTest(token=token):
                home = self.base / token
                *_, failed, observed, edited = self.exchange(
                    *self.connect(), call("set_feature", "enable", feature="health", enabled=True),
                    call("disable_all", token), call("status"),
                    call("set_ergo", "after", player="1", value=19), home=home,
                )
                refused(failed, code)
                self.assertEqual(failed["error"].get("completedUnconfirmed", False), token == "disable-unconfirmed")
                report = failed["state"]["workbench"]
                self.assertTrue(report["connected"])
                self.assertFalse(report["settings"]["health"])
                self.assertNotIn("shortcutFeedback", report)
                if token == "disable-refused":
                    self.assertEqual(report["controls"]["ergo"]["binding"], {"player": "1"})
                else:
                    self.assertEqual(report["status"]["key"], "liesOfP.status.awaitingObservation")
                    self.assertNotIn("binding", report["controls"]["ergo"])
                self.assertEqual(page(observed)["controls"]["ergo"]["binding"], {"player": "1"})
                self.assertEqual(page(edited)["controls"]["ergo"]["value"], 19)
                trace = self.trace(home)
                self.assertEqual(trace.count("connect"), 1)
                self.assertEqual(trace.count("disable-all:" + token), 1)
                self.assertEqual(trace[-3:], ["status" if token == "disable-refused" else "passive", "status", "ergo:after:1:19"])

    def test_refusal_recovery_does_not_retain_replaced_or_poisoned_lease(self):
        for token, code, status_after, recovery_read in [
            ("refusal-replaced", "not_ready", "liesOfP.status.unchecked", True),
            ("refusal-poisoned", "not_ready", "liesOfP.status.transportUnavailable", True),
            ("refusal-read-unavailable", "not_ready", "liesOfP.status.awaitingObservation", True),
            ("refusal-read-loading", "not_ready", "liesOfP.status.awaitingObservation", True),
            ("refusal-read-unknown", "not_ready", "liesOfP.status.transportUnavailable", True),
            ("target-changed", "target_changed", "liesOfP.status.unchecked", False),
        ]:
            with self.subTest(token=token):
                home = self.base / (self._testMethodName + "-" + token)
                (*_, rejected, follow) = self.exchange(
                    *self.connect(), call("set_feature", token, feature="health", enabled=True),
                    call("set_ergo", "after-retirement", player="1", value=8), home=home,
                )
                refused(rejected, code)
                state = rejected["state"]["workbench"]
                self.assertEqual(state["connected"], status_after == "liesOfP.status.awaitingObservation")
                self.assertEqual(state["status"]["key"], status_after)
                self.assertNotIn("binding", state["controls"]["ergo"])
                refused(follow, "not_ready")
                trace = self.trace(home)
                after = ["status"] if recovery_read else []
                if token.startswith("refusal-read-"):
                    after.append("passive")
                self.assertEqual(trace[trace.index("apply:" + token) + 1:], after)
                self.assertEqual(trace.count("connect"), 1)
                self.assertFalse(any(line.startswith("ergo:") for line in trace))

    def test_health_activation_is_independent_of_missing_legion(self):
        (*_, ready, selected) = self.exchange(
            *self.connect(), call("set_feature", "health-still-available", feature="health", enabled=True),
            scenario="missing-legion",
        )
        controls = page(ready)["controls"]
        self.assertEqual(controls["health"]["value"], 20)
        self.assertNotIn("value", controls["legion"])
        self.assertNotIn("refill", controls)
        self.assertTrue(page(selected)["controls"]["keepHealth"]["active"])
        self.assertEqual(page(selected)["controls"]["health"]["value"], 20)
        self.assertNotIn("value", page(selected)["controls"]["legion"])
        self.assertIn("apply:health-still-available", self.trace())

    def test_gauge_loss_during_owner_write_is_a_definite_refusal(self):
        (*_, ready, rejected, followup) = self.exchange(
            *self.connect(), call("set_ergo", "gauge-race", player="1", value=80),
            call("set_ergo", "follow-up", player="1", value=90),
        )
        self.assertEqual(page(ready)["controls"]["ergo"]["binding"], {"player": "1"})
        refused(rejected, "not_ready")
        state = rejected["state"]["workbench"]
        self.assertTrue(state["connected"])
        self.assertNotIn("value", state["controls"]["legion"])
        self.assertIn("issue", state["controls"]["legion"])
        self.assertEqual(state["controls"]["health"]["value"], 20)
        self.assertEqual(state["controls"]["ergo"]["value"], 4321)
        self.assertEqual(page(followup)["controls"]["ergo"]["value"], 90)
        self.assertIn("refused:gauge-race", self.trace())
        self.assertNotIn("ergo:gauge-race:1:80", self.trace())
        self.assertEqual(self.trace().count("ergo:follow-up:1:90"), 1)

    def test_durability_edits_require_the_observed_weapon(self):
        (*_, ready, missing, wrong, wrong_max) = self.exchange(
            *self.connect(),
            call("set_metric", "missing-weapon", metric="durability", value=20, player="1"),
            call("set_metric", "wrong-weapon", metric="durability", value=20, player="1", weaponOwner="102"),
            call("set_metric", "wrong-maximum", metric="maxDurability", value=100, player="1", weaponOwner="102"),
            scenario="eligible-durability")
        self.assertEqual(page(ready)["controls"]["durability"], vital(30, 50, weapon=True))
        self.assertEqual(page(ready)["controls"]["maxDurability"]["binding"], {"player": "1", "weaponOwner": "101"})
        refused(missing, "invalid_request")
        refused(wrong, "stale_action")
        refused(wrong_max, "stale_action")
        self.assertFalse(any(line.startswith("metric:") for line in self.trace()))

    def test_absolute_edits_set_one_number_within_its_current_limits(self):
        def metric(name, value, token, player="1"):
            return call("set_metric", token, metric=name, value=value, player=player,
                        **({"weaponOwner": "101"} if name in ("durability", "maxDurability") else {}))

        edits = [("health", 100), ("stamina", 0), ("fable", 300), ("legion", 1), ("durability", 50)]
        (*_, ready, kept, hp, stamina, fable, legion, weapon, low, high, floor, fraction, unknown, loose, stale,
         humanity_low) = self.exchange(
            *self.connect(), call("set_feature", "keep", feature="health", enabled=True),
            *(metric(name, value, "set-" + name) for name, value in edits),
            metric("health", 0, "bad-low"), metric("legion", 101, "bad-high"), metric("durability", 0, "bad-floor"),
            metric("fable", 2.0, "bad-fraction"), metric("nextLevelErgo", 20, "bad-unknown"),
            call("set_metric", "bad-loose", metric="health", value=5),
            metric("health", 50, "bad-owner", player="2"), metric("humanity", 200, "bad-capability"),
            scenario="eligible-durability")
        limits = {"health": 100, "stamina": 80, "fable": 300, "legion": 100, "durability": 50}
        for (name, value), receipt in zip(edits, (hp, stamina, fable, legion, weapon)):
            self.assertEqual(page(receipt)["controls"][name], vital(value, limits[name], weapon=name == "durability"))
            self.assertEqual(page(receipt)["shortcutFeedback"], "completed")
            self.assertEqual(page(receipt)["settings"], page(kept)["settings"], "a one-shot edit is not a setting")
        self.assertTrue(page(hp)["controls"]["keepHealth"]["active"])
        for name, value in edits:
            self.assertEqual(page(weapon)["controls"][name]["value"], value)
        for receipt in (low, high, floor, fraction): refused(receipt, "invalid_value")
        for receipt in (unknown, loose): refused(receipt, "invalid_request")
        refused(stale, "stale_action")
        refused(humanity_low, "not_ready")
        controls = page(ready)["controls"]
        self.assertEqual(controls["humanity"], {"value": 2, "issue": {"key": "liesOfP.error.eventUnavailable"}})
        self.assertEqual(controls["level"], {**progression(10, 10, 543),
                                             "detail": {"key": "liesOfP.metric.level.next", "arguments": ["500"]}})
        self.assertNotIn("nextLevelErgo", controls)
        self.assertEqual([line for line in self.trace() if line.startswith("metric:")],
                         [f"metric:set-{name}:1:{name}:{value}" for name, value in edits])

        home = self.base / "humanity-edit"
        (*_, ready, points, same_band, lower, higher, lower_band, over, lost, blocked) = self.exchange(
            *self.connect(), metric("humanity", 130, "points"), metric("humanityLevel", 2, "same-band"),
            metric("humanity", 100, "lower"), metric("humanityLevel", 4, "higher"), metric("humanityLevel", 3, "lower-band"),
            metric("humanity", 1801, "over"),
            metric("humanity", 400, "metric-lost"), metric("humanity", 500, "blocked"), home=home, scenario="acq-ordinary")
        self.assertEqual(page(ready)["controls"]["humanity"],
                         {"value": 119, "binding": {"player": "1"}})
        self.assertEqual(page(ready)["controls"]["humanityLevel"],
                         {"value": 1, "binding": {"player": "1"}})
        for receipt, value, band in ((points, 130, 2), (same_band, 130, 2), (lower, 100, 1), (higher, 371, 4), (lower_band, 243, 3)):
            self.assertEqual(page(receipt)["controls"]["humanity"]["value"], value)
            self.assertEqual(page(receipt)["controls"]["humanityLevel"]["value"], band)
        self.assertEqual(page(points)["notice"]["text"]["key"], "liesOfP.feature.acquisition.humanityPending")
        self.assertNotIn("notice", page(same_band))
        refused(over, "invalid_value")
        refused(lost, "outcome_unknown")
        refused(blocked, "outcome_unknown", earlier=True)
        self.assertEqual(sum(line.startswith("metric:metric-lost:") for line in self.trace(home)), 1)

    def test_maximums_and_coupled_progression(self):
        def metric(name, value, token):
            return call("set_metric", token, metric=name, value=value, player="1",
                        **({"weaponOwner": "101"} if name in ("durability", "maxDurability") else {}))

        (*_, raised, lowered, skipped, afterSkipped, zero, over, vigor, level, low, high, gear) = self.exchange(
            *self.connect(), metric("maxHealth", 500, "raise"), metric("maxLegion", 10, "lower"),
            metric("maxLegion", 11, "metric-skipped"), call("status"),
            metric("maxFable", 0, "zero"), metric("maxStamina", 1000000, "over"),
            metric("vigor", 20, "vigor"), metric("level", 30, "level"),
            metric("level", 9, "low"), metric("level", 544, "high"), metric("vitality", 8, "gear"),
            scenario="eligible-durability")
        self.assertEqual(page(raised)["controls"]["maxHealth"], {"value": 500, "binding": {"player": "1"}})
        self.assertEqual(page(raised)["controls"]["health"], vital(20, 500))
        self.assertEqual(page(lowered)["controls"]["legion"], vital(10, 10))
        # An unrepresentable maximum is refused; the old exact reading remains usable.
        refused(skipped, "invalid_value")
        self.assertEqual(page(afterSkipped)["controls"]["maxLegion"]["value"], 10)
        self.assertEqual(page(afterSkipped)["controls"]["legion"], vital(10, 10))
        self.assertEqual(page(vigor)["controls"]["vigor"], progression(20))
        self.assertEqual(page(vigor)["controls"]["level"]["value"], 18)
        self.assertEqual(page(level)["controls"]["level"]["value"], 30)
        for receipt in (zero, over, low, high, gear): refused(receipt, "invalid_value")

        # Gear- and buff-boosted attributes can exceed 100 up to their reported ceiling (at most 300).
        boost_home = self.base / "gear-boosted-attributes"
        (*_, boosted_ready, boosted_ok, boosted_over) = self.exchange(
            *self.connect(), metric("vitality", 103, "boost-ok"), metric("vitality", 105, "boost-over"),
            home=boost_home, scenario="acq-ordinary-mounted")
        self.assertEqual(page(boosted_ready)["controls"]["vitality"], progression(11, 11, 104))
        self.assertEqual(page(boosted_ok)["controls"]["vitality"], progression(103, 11, 104))
        refused(boosted_over, "invalid_value")

        # In a mode that does not save invested points the numbers stay readable, without an edit.
        home = self.base / "unsaved-progression"
        (*_, ready, refusal) = self.exchange(*self.connect(), metric("level", 30, "unsaved"), home=home,
                                             scenario="unsaved-progression")
        for name, value in (("level", 10), ("vitality", 11), ("advance", 16)):
            control = page(ready)["controls"][name]
            self.assertEqual((control["value"], control["issue"]), (value, {"key": "liesOfP.error.progression"}))
            self.assertNotIn("binding", control)
        refused(refusal, "not_ready")
        self.assertFalse(any(line.startswith("metric:") for line in self.trace(home)))

    def test_declared_numeric_boundaries_and_invalid_tokens(self):
        good = [call("set_game_speed", "speed-normal", speed=1.5),
                call("set_game_speed", "speed-min", speed=0.25), call("set_game_speed", "speed-max", speed=3),
                call("set_ergo_gain", "gain-min", factor=1), call("set_ergo_gain", "gain-normal", factor=1.5),
                call("set_ergo_gain", "gain-max", factor=10),
                call("set_ergo", "ergo-max", player="1", value=999999999), call("set_ergo", "ergo-min", player="1", value=0)]
        bad = []
        for i, value in enumerate([0, 0.24, 3.01, 0.251, 150, True, "1.5"]):
            bad.append(call("set_game_speed", f"bad-speed-{i}", speed=value))
        for i, value in enumerate([0, 0.99, 10.01, 1.505, 150, True, "1.5"]):
            bad.append(call("set_ergo_gain", f"bad-gain-{i}", factor=value))
        for i, value in enumerate([-1, 1000000000, 2.0, False, "2"]):
            bad.append(call("set_ergo", f"bad-ergo-{i}", player="1", value=value))
        replies = self.exchange(*self.connect(), *good, *bad, call("status"))
        ordinary_speed, min_speed, max_speed, min_gain, ordinary_gain, max_gain, max_ergo, min_ergo = map(page, replies[5:13])
        for report, selected in ((ordinary_speed, 1.5), (min_speed, .25), (max_speed, 3)):
            self.assertEqual(report["controls"]["gameSpeed"]["value"], selected)
            self.assertEqual(report["controls"]["gameSpeed"]["readback"]["value"], selected)
        for report, selected in ((min_gain, 1), (ordinary_gain, 1.5), (max_gain, 10)):
            self.assertEqual(report["controls"]["ergoGainMultiplier"]["value"], selected)
            self.assertEqual(report["controls"]["ergoGainMultiplier"]["readback"], {"kind": "configured", "value": selected})
            self.assertEqual(report["controls"]["ergo"]["value"], 4321, "Reward factor must not set balance")
        self.assertEqual(max_ergo["controls"]["ergo"]["value"], 999999999)
        self.assertEqual(min_ergo["controls"]["ergo"]["value"], 0)
        self.assertEqual(min_ergo["controls"]["ergoGainMultiplier"]["readback"]["value"], 10)
        for result in replies[13:-1]: refused(result, "invalid_value")
        self.assertEqual(page(replies[-1])["controls"]["ergo"]["value"], 0)
        self.assertEqual(page(replies[-1])["controls"]["advance"], progression(16))
        self.assertFalse(any("bad-" in line for line in self.trace()))

    def test_consumption_and_pulse_choices_have_only_policy_readiness_not_gauges(self):
        # Menu intent can configure verified pure resident policies, not a
        # speed coefficient. On the first owner, the stored pure choices bind
        # without an extra apply or silently reapplying historical speed.
        (prior, initial, launch, available, menu, choose, pulse, gain, replay, denied_speed, passive, ready,
         off, speed, other, disabled) = self.exchange(
            call("restore_settings", **legacy_settings(speed=1.75)), *self.connect()[:-1],
            call("set_feature", "ordinary-menu", feature="consumables", enabled=True),
            call("set_feature", "pulse-menu", feature="pulseCells", enabled=True),
            call("set_ergo_gain", "gain-once", factor=2.25), call("set_ergo_gain", "gain-once", factor=2.25),
            call("set_game_speed", "menu-speed", speed=1.25), call("passive_status"), call("status"),
            call("set_feature", "ordinary-off", feature="consumables", enabled=False),
            call("set_game_speed", "explicit-ready-speed", speed=1.75),
            call("set_feature", "pulse-off", feature="pulseCells", enabled=False), call("disable_all", "disable"),
        )
        self.assertEqual(page(initial)["controls"]["ergoGainMultiplier"]["readback"], {"kind": "setting"})
        self.assertNotIn("issue", page(initial)["controls"]["keepConsumables"])
        self.assertNotIn("issue", page(initial)["controls"]["gameSpeed"])
        for key in ("keepHealth", "keepConsumables", "keepPulseCells", "ergoGainMultiplier"):
            self.assertNotIn("issue", page(menu)["controls"][key])
        self.assertIn("issue", page(menu)["controls"]["gameSpeed"])
        self.assertEqual(page(choose)["shortcutFeedback"], "deferred")
        self.assertTrue(page(choose)["controls"]["keepConsumables"]["dormant"])
        self.assertTrue(page(pulse)["controls"]["keepPulseCells"]["dormant"])
        self.assertNotIn("active", page(pulse)["controls"]["keepConsumables"])
        self.assertNotIn("active", page(pulse)["controls"]["keepPulseCells"])
        self.assertEqual(page(gain)["shortcutFeedback"], "deferred")
        self.assertEqual(page(gain)["controls"]["ergoGainMultiplier"]["value"], 2.25)
        self.assertEqual(page(gain)["controls"]["ergoGainMultiplier"]["readback"], {"kind": "setting"})
        self.assertEqual(gain, replay)
        refused(denied_speed, "not_ready")
        self.assertEqual(page(passive)["settings"]["speed"], 1.75)
        self.assertEqual(page(passive)["controls"]["gameSpeed"]["readback"], {"kind": "setting"})
        self.assertTrue(page(ready)["controls"]["keepConsumables"]["active"])
        self.assertTrue(page(ready)["controls"]["keepPulseCells"]["active"])
        self.assertEqual(page(ready)["controls"]["ergoGainMultiplier"]["readback"], {"kind": "configured", "value": 2.25})
        self.assertEqual(page(ready)["controls"]["ergo"]["value"], 4321)
        self.assertEqual(page(ready)["controls"]["gameSpeed"]["readback"]["value"], 1)
        self.assertEqual(page(off)["settings"]["speed"], 1.75)
        self.assertEqual(page(off)["controls"]["gameSpeed"]["value"], 1)
        self.assertEqual(page(off)["controls"]["gameSpeed"]["readback"]["value"], 1, "Pure choice must not reapply historical speed")
        self.assertFalse(page(off)["controls"]["keepConsumables"]["active"])
        self.assertTrue(page(off)["controls"]["keepPulseCells"]["active"])
        self.assertEqual(page(speed)["controls"]["gameSpeed"]["readback"]["value"], 1.75)
        self.assertEqual(page(other)["controls"]["gameSpeed"]["readback"]["value"], 1.75, "Existing owned speed must remain unchanged")
        self.assertFalse(page(other)["controls"]["keepPulseCells"]["active"])
        self.assertEqual(page(disabled)["shortcutFeedback"], "disabled")
        self.assertEqual(page(disabled)["settings"]["ergoGain"], 1)
        self.assertEqual(page(disabled)["controls"]["ergoGainMultiplier"]["readback"]["value"], 1)
        self.assertEqual(page(disabled)["controls"]["gameSpeed"]["readback"]["value"], 1)
        for receipt in (initial, menu, choose, pulse, gain, passive, ready, off, speed, disabled):
            report = page(receipt)
            self.assertNotIn("consumables", report["controls"])
            self.assertNotIn("pulseCells", report["controls"])
            for control in ("keepConsumables", "keepPulseCells"):
                self.assertNotIn("maximum", report["controls"][control])
        self.assertEqual(self.trace(), ["status", "launch", "status", "connect", "apply:ordinary-menu", "apply:pulse-menu",
                                       "apply:gain-once", "passive", "status", "apply:ordinary-off", "apply:explicit-ready-speed", "apply:pulse-off", "disable-all:disable"])

    def test_ordinary_events_independent_pure_menu_intent(self):
        # The mock proves admission and owner transitions, not actual sight,
        # death, damage, dodge, abnormal or stagger. No fake gameplay event.
        initial, launch, available, menu, sight, death, onehit, dash, env, buffs, stagger, reinforcement, grindstone, enemy, low, high, fractional, passive, ready, diagnostic, off, oneoff, buffoff, detached, reconnected, next_ready, neutral = self.exchange(
            *self.connect()[:-1],
            call("set_feature", "sight-menu", feature="visualConcealment", enabled=True),
            call("set_feature", "death-menu", feature="retainDeathErgo", enabled=True),
            call("set_feature", "onehit-menu", feature="oneHitOrdinary", enabled=True),
            call("set_feature", "dash-menu", feature="lightDash", enabled=True),
            call("set_feature", "environment-menu", feature="preventEnvironmentalBuildup", enabled=True),
            call("set_feature", "buffs-menu", feature="holdConsumableBuffs", enabled=True),
            call("set_feature", "stagger-menu", feature="ordinaryStagger", enabled=True),
            call("set_feature", "reinforcement-menu", feature="keepReinforcementMaterials", enabled=True),
            call("set_feature", "grindstone-menu", feature="keepSpecialGrindstone", enabled=True),
            call("set_enemy_animation_multiplier", "enemy-menu", factor=.5),
            call("set_enemy_animation_multiplier", "enemy-low", factor=.24),
            call("set_enemy_animation_multiplier", "enemy-high", factor=1.01),
            call("set_enemy_animation_multiplier", "enemy-fractional", factor=.255),
            call("passive_status"), call("status"), call("diagnostics"),
            call("set_feature", "sight-off", feature="visualConcealment", enabled=False),
            call("set_feature", "onehit-off", feature="oneHitOrdinary", enabled=False),
            call("set_feature", "buffs-off", feature="holdConsumableBuffs", enabled=False),
            call("disconnect", "pure-detach"), call("connect", "pure-reconnect"), call("status"),
            call("disable_all", "pure-neutral"),
        )
        for feature in ("visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone"):
            self.assertFalse(page(initial)["controls"][feature]["active"])
            self.assertNotIn("issue", page(initial)["controls"][feature])
            self.assertFalse(page(menu)["controls"][feature]["value"])
            self.assertNotIn("issue", page(menu)["controls"][feature])
            self.assertTrue(page(enemy)["controls"][feature]["value"])
            self.assertTrue(page(enemy)["controls"][feature]["dormant"])
            self.assertNotIn("active", page(enemy)["controls"][feature])
            self.assertEqual(page(passive)["controls"][feature], page(enemy)["controls"][feature])
            self.assertTrue(page(ready)["controls"][feature]["active"])
            self.assertFalse(page(ready)["controls"][feature]["dormant"])
            self.assertNotIn("readback", page(ready)["controls"][feature])
            self.assertNotIn("binding", page(ready)["controls"][feature])
            self.assertFalse(page(neutral)["controls"][feature]["active"])
            self.assertFalse(page(neutral)["settings"][feature])
        self.assertFalse(page(sight)["settings"]["retainDeathErgo"])
        self.assertEqual(page(sight)["shortcutFeedback"], "deferred")
        self.assertEqual(page(death)["shortcutFeedback"], "deferred")
        self.assertFalse(page(onehit)["settings"]["lightDash"])
        self.assertEqual(page(onehit)["shortcutFeedback"], "deferred")
        self.assertEqual(page(dash)["shortcutFeedback"], "deferred")
        self.assertFalse(page(env)["settings"]["holdConsumableBuffs"])
        self.assertFalse(page(buffs)["settings"]["ordinaryStagger"])
        self.assertEqual(page(stagger)["shortcutFeedback"], "deferred")
        self.assertFalse(page(stagger)["settings"]["keepReinforcementMaterials"])
        self.assertEqual(page(reinforcement)["shortcutFeedback"], "deferred")
        self.assertFalse(page(reinforcement)["settings"]["keepSpecialGrindstone"])
        self.assertEqual(page(grindstone)["shortcutFeedback"], "deferred")
        self.assertEqual(page(enemy)["shortcutFeedback"], "deferred")
        self.assertEqual(page(enemy)["controls"]["enemyAnimationMultiplier"]["readback"], {"kind": "setting"})
        self.assertEqual(page(enemy)["settings"]["enemyAnimationFactor"], .5)
        for rejected in (low, high, fractional):
            refused(rejected, "invalid_value")
            self.assertEqual(rejected["error"]["presentation"], "liesOfP.error.enemyAnimationFactor")
        self.assertEqual(page(ready)["controls"]["enemyAnimationMultiplier"]["readback"], {"kind": "configured", "value": .5})
        self.assertEqual(page(ready)["controls"]["gameSpeed"]["readback"], {"kind": "configured", "value": 1})
        self.assertEqual(page(neutral)["settings"]["enemyAnimationFactor"], 1)
        self.assertEqual(page(neutral)["controls"]["enemyAnimationMultiplier"]["readback"], {"kind": "configured", "value": 1})
        self.assertTrue(diagnostic["ok"], diagnostic)
        state = diagnostic["result"]["diagnostics"]["state"]
        self.assertTrue(state["durabilityOrdinaryVerified"])
        self.assertFalse(state["lightDashObserved"], "An armed policy is not proof of a native light action")
        self.assertFalse(page(off)["controls"]["visualConcealment"]["active"])
        self.assertTrue(page(off)["controls"]["retainDeathErgo"]["active"])
        self.assertTrue(page(off)["controls"]["oneHitOrdinary"]["active"])
        self.assertFalse(page(oneoff)["controls"]["oneHitOrdinary"]["active"])
        self.assertTrue(page(oneoff)["controls"]["lightDash"]["active"])
        self.assertFalse(page(buffoff)["controls"]["holdConsumableBuffs"]["active"])
        self.assertTrue(page(buffoff)["controls"]["preventEnvironmentalBuildup"]["active"])
        self.assertTrue(page(buffoff)["controls"]["ordinaryStagger"]["active"])
        self.assertFalse(page(detached)["connected"])
        self.assertTrue(page(reconnected)["controls"]["retainDeathErgo"]["dormant"])
        self.assertTrue(page(next_ready)["controls"]["retainDeathErgo"]["active"])
        self.assertFalse(page(next_ready)["controls"]["visualConcealment"]["active"])
        self.assertTrue(page(next_ready)["controls"]["lightDash"]["active"])
        self.assertFalse(page(next_ready)["controls"]["oneHitOrdinary"]["active"])
        self.assertFalse(page(next_ready)["controls"]["holdConsumableBuffs"]["active"])
        self.assertTrue(page(next_ready)["controls"]["ordinaryStagger"]["active"])
        self.assertTrue(page(next_ready)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertTrue(page(next_ready)["controls"]["keepSpecialGrindstone"]["active"])
        self.assertEqual(page(next_ready)["controls"]["enemyAnimationMultiplier"]["readback"], {"kind": "configured", "value": .5})
        self.assertEqual(page(next_ready)["controls"]["ergo"]["value"], 4321)
        self.assertEqual(page(ready)["controls"]["health"]["value"], 20)
        self.assertEqual(page(neutral)["shortcutFeedback"], "disabled")
        self.assertEqual(self.trace(), ["status", "launch", "status", "connect",
            "apply:sight-menu", "apply:death-menu", "apply:onehit-menu", "apply:dash-menu", "apply:environment-menu",
            "apply:buffs-menu", "apply:stagger-menu", "apply:reinforcement-menu", "apply:grindstone-menu", "apply:enemy-menu", "passive", "status", "passive", "apply:sight-off",
            "apply:onehit-off", "apply:buffs-off", "disconnect:pure-detach", "connect", "apply:pure-reconnect", "status", "disable-all:pure-neutral"])

    def test_reinforcement_and_grindstone_independent_disable_and_no_cap(self):
        (*_, ready, chosen, both, grindstone_only, off) = self.exchange(*self.connect(),
            call("set_feature","reinforcement-on",feature="keepReinforcementMaterials",enabled=True),
            call("set_feature","grindstone-on",feature="keepSpecialGrindstone",enabled=True),
            call("set_feature","reinforcement-off",feature="keepReinforcementMaterials",enabled=False),
            call("set_feature","grindstone-off",feature="keepSpecialGrindstone",enabled=False))
        self.assertTrue(page(chosen)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertEqual(page(chosen)["shortcutFeedback"],"enabled")
        self.assertFalse(page(chosen)["controls"]["keepSpecialGrindstone"]["active"])
        self.assertTrue(page(both)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertTrue(page(both)["controls"]["keepSpecialGrindstone"]["active"])
        self.assertFalse(page(grindstone_only)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertTrue(page(grindstone_only)["controls"]["keepSpecialGrindstone"]["active"])
        self.assertFalse(page(off)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertFalse(page(off)["controls"]["keepSpecialGrindstone"]["active"])
        self.assertEqual(page(off)["shortcutFeedback"],"disabled")
        for receipt in (ready,chosen,both,grindstone_only,off):
            self.assertEqual(page(receipt)["controls"]["ergo"]["value"],4321)
            self.assertNotIn("reinforcementMaterials",page(receipt)["controls"])
            self.assertNotIn("specialGrindstoneCharges",page(receipt)["controls"])
        self.assertEqual(self.trace(),["status","launch","status","connect","status",
                                      "apply:reinforcement-on","apply:grindstone-on","apply:reinforcement-off","apply:grindstone-off"])
        home=self.base / "reinforcement-no-cap"
        (*_, current, refused_toggle, chosen_health)=self.exchange(*self.connect(),
            call("set_feature","unavailable-reinforcement",feature="keepReinforcementMaterials",enabled=True),
            call("set_feature","health-only",feature="health",enabled=True),
            home=home,scenario="reinforcement-no-cap")
        refused(refused_toggle,"not_ready")
        self.assertEqual(page(current)["controls"]["keepReinforcementMaterials"]["issue"]["key"],"liesOfP.error.eventUnavailable")
        self.assertTrue(page(chosen_health)["controls"]["keepHealth"]["active"])
        self.assertNotIn("active", page(chosen_health)["controls"]["keepReinforcementMaterials"])
        self.assertNotIn("apply:unavailable-reinforcement",self.trace(home))
        home=self.base / "grindstone-no-cap"
        (*_, current, refused_toggle, chosen_reinforcement)=self.exchange(*self.connect(),
            call("set_feature","unavailable-grindstone",feature="keepSpecialGrindstone",enabled=True),
            call("set_feature","reinforcement-only",feature="keepReinforcementMaterials",enabled=True),
            home=home,scenario="grindstone-no-cap")
        refused(refused_toggle,"not_ready")
        self.assertEqual(page(current)["controls"]["keepSpecialGrindstone"]["issue"]["key"],"liesOfP.error.eventUnavailable")
        self.assertTrue(page(chosen_reinforcement)["controls"]["keepReinforcementMaterials"]["active"])
        self.assertNotIn("active", page(chosen_reinforcement)["controls"]["keepSpecialGrindstone"])
        self.assertNotIn("apply:unavailable-grindstone",self.trace(home))

    def test_damage_defense_independent_factors_and_menu_owner_transition(self):
        # The deterministic fixture reports admitted policy factors, not
        # fabricated damage totals, native attack classes or forced defeat.
        bad = [call(command, f"bad-{command}-{idx}", factor=value)
               for command in ("set_damage_multiplier", "set_defense_multiplier")
               for idx, value in enumerate([0, .24, 3.01, 1.005, 150, True, "1.5"])]
        replies = self.exchange(
            *self.connect()[:-1], call("set_damage_multiplier", "menu-damage", factor=2),
            call("set_defense_multiplier", "menu-defense", factor=.5), call("set_defense_multiplier", "menu-defense", factor=.5),
            call("passive_status"), call("status"),
            call("set_damage_multiplier", "damage-min", factor=.25), call("set_damage_multiplier", "damage-max", factor=3),
            call("set_defense_multiplier", "defense-min", factor=.25), call("set_defense_multiplier", "defense-max", factor=3),
            call("set_damage_multiplier", "damage-step", factor=1.01), call("set_defense_multiplier", "defense-step", factor=1.01),
            *bad, call("status"), call("disable_all", "neutral"),
        )
        initial, launch, available, menu, damage, defense, replay, passive, ready, dmin, dmax, fmin, fmax, dstep, fstep = replies[:15]
        for control in ("damageMultiplier", "defenseMultiplier"):
            self.assertNotIn("issue", page(initial)["controls"][control])
            self.assertNotIn("issue", page(menu)["controls"][control])
            self.assertEqual(page(menu)["controls"][control]["readback"], {"kind": "setting"})
        for receipt in (damage, defense): self.assertEqual(page(receipt)["shortcutFeedback"], "deferred")
        self.assertEqual(page(damage)["settings"]["defenseFactor"], 1)
        self.assertEqual(page(defense)["settings"]["damageFactor"], 2)
        self.assertEqual(defense, replay)
        self.assertEqual(page(passive)["controls"]["damageMultiplier"]["readback"], {"kind": "setting"})
        self.assertEqual(page(passive)["controls"]["defenseMultiplier"]["readback"], {"kind": "setting"})
        for receipt, outgoing, incoming in [(ready, 2, .5), (dmin, .25, .5), (dmax, 3, .5), (fmin, 3, .25),
                                             (fmax, 3, 3), (dstep, 1.01, 3), (fstep, 1.01, 1.01), (replies[-2], 1.01, 1.01),
                                             (replies[-1], 1, 1)]:
            report = page(receipt)
            self.assertEqual((report["settings"]["damageFactor"], report["settings"]["defenseFactor"]), (outgoing, incoming))
            for control, expected in (("damageMultiplier", outgoing), ("defenseMultiplier", incoming)):
                self.assertEqual(report["controls"][control]["value"], expected)
                self.assertEqual(report["controls"][control]["readback"], {"kind": "configured", "value": expected})
            self.assertEqual(report["controls"]["health"], vital(20, 100))
            self.assertEqual(report["controls"]["ergo"]["value"], 4321)
        for result in replies[15:-2]:
            refused(result, "invalid_value")
            self.assertEqual(result["error"]["presentation"], "liesOfP.error.factor")
        self.assertEqual(page(replies[-1])["shortcutFeedback"], "disabled")
        trace = self.trace()
        self.assertEqual(trace.count("apply:menu-defense"), 1)
        self.assertNotIn("apply:connect", trace)
        self.assertFalse(any(line.startswith("apply:bad-") for line in trace))

    def test_movement_attack_and_guard_policies_are_independent(self):
        # Admitted policy factors are not measured motion, attack animation or
        # auto-perfect-guard effects. Previously accepted native action/window
        # duration may complete normally after the policy is neutralized.
        specs = [("movementSpeedMultiplier", "movementFactor", "set_movement_multiplier", 1.5),
                 ("attackSpeedMultiplier", "attackSpeedFactor", "set_attack_speed_multiplier", .5),
                 ("perfectGuardMultiplier", "guardFactor", "set_perfect_guard_multiplier", 2)]
        menu_choices = [call(command, f"menu-{setting}", factor=factor) for _, setting, command, factor in specs]
        cases = [(control, setting, command, factor) for control, setting, command, _ in specs for factor in (.25, 3, 1.01)]
        valid = [call(command, f"valid-{setting}-{i}", factor=factor) for i, (_, setting, command, factor) in enumerate(cases)]
        bad = [call(command, f"bad-{setting}-{i}", factor=value) for _, setting, command, _ in specs
               for i, value in enumerate([0, .24, 3.01, 1.005, 150, True, "1.5"])]
        replies = self.exchange(call("restore_settings", **legacy_settings(speed=1.75)), *self.connect()[:-1], *menu_choices,
                                menu_choices[-1], call("passive_status"), call("status"), *valid, *bad, call("status"),
                                call("disable_all", "neutral"))
        prior, initial, launch, available, menu, movement, attack, guard, replay, passive, ready = replies[:11]
        for control, _, _, _ in specs:
            self.assertNotIn("issue", page(initial)["controls"][control])
            self.assertNotIn("issue", page(menu)["controls"][control])
            self.assertEqual(page(menu)["controls"][control]["readback"], {"kind": "setting"})
        for receipt in (movement, attack, guard): self.assertEqual(page(receipt)["shortcutFeedback"], "deferred")
        self.assertEqual(guard, replay)
        wanted = {setting: 1 for _, setting, _, _ in specs}
        for receipt, (_, setting, _, selected) in zip((movement, attack, guard), specs):
            wanted[setting] = selected
            for control, key, _, _ in specs:
                self.assertEqual(page(receipt)["settings"][key], wanted[key])
                self.assertEqual(page(receipt)["controls"][control]["readback"], {"kind": "setting"})
        self.assertEqual(page(passive)["controls"]["gameSpeed"]["readback"], {"kind": "setting"})
        def check(receipt, factors, *, neutral=False):
            report = page(receipt)
            for control, setting, _, _ in specs:
                value = factors[setting]
                self.assertEqual(report["settings"][setting], value)
                self.assertEqual(report["controls"][control]["value"], value)
                self.assertEqual(report["controls"][control]["readback"], {"kind": "configured", "value": value})
            self.assertEqual(report["settings"]["speed"], 1 if neutral else 1.75)
            self.assertEqual(report["controls"]["gameSpeed"]["readback"]["value"], 1, "No implicit world speed change")
            for control in ("ergoGainMultiplier", "damageMultiplier", "defenseMultiplier"):
                self.assertEqual(report["controls"][control]["value"], 1)
            self.assertEqual(report["controls"]["health"], vital(20, 100))
        check(ready, wanted)
        for receipt, (_, setting, _, factor) in zip(replies[11:11+len(valid)], cases):
            wanted[setting] = factor
            check(receipt, wanted)
        for result in replies[11+len(valid):-2]:
            refused(result, "invalid_value")
            self.assertEqual(result["error"]["presentation"], "liesOfP.error.factor")
        check(replies[-2], wanted)
        check(replies[-1], dict.fromkeys(wanted, 1), neutral=True)
        self.assertEqual(page(replies[-1])["shortcutFeedback"], "disabled")
        self.assertNotIn("apply:connect", self.trace())
        self.assertEqual(self.trace().count("apply:menu-guardFactor"), 1)
        self.assertFalse(any(line.startswith("apply:bad-") for line in self.trace()))

    def test_weight_requires_explicit_current_binding_and_never_rearms_from_profile(self):
        # The fixture reports weight policy state and an affected/not-affected
        # row, not any invented load value or dodge/attack effect.
        (prior, saved, initial, launch, available, menu, ready, loaded, invalid, missing, stale, armed, replay, pure,
         retired, after, loaded_again, rearmed, off) = self.exchange(
            call("restore_settings", **legacy_settings(health=True, weightPenalty=True)), call("save_profile", name="Stored"),
            *self.connect(), call("load_profile", "load-weight-pref", name="Stored"),
            call("set_weight_penalty", "bad-weight-token", enabled=1, player="1"),
            call("set_weight_penalty", "missing-weight-owner", enabled=True),
            call("set_weight_penalty", "stale-weight-owner", enabled=True, player="01"),
            call("set_weight_penalty", "weight-on", enabled=True, player="1"), call("set_weight_penalty", "weight-on", enabled=True, player="1"),
            call("set_feature", "pure-stamina", feature="stamina", enabled=True),
            call("set_weight_penalty", "scene-race", enabled=False, player="1"), call("status"),
            call("load_profile", "load-after-owner-change", name="Stored"),
            call("set_weight_penalty", "weight-rearm", enabled=True, player="2"),
            call("set_weight_penalty", "weight-off", enabled=False, player="2"), scenario="weight-heavy",
        )
        self.assertTrue(saved["ok"])
        for receipt in (prior, initial, menu):
            report = page(receipt)
            control = report["controls"]["removeWeightPenalty"]
            self.assertTrue(report["settings"]["weightPenalty"], "Retain saved preference without adopting it")
            self.assertFalse(control["value"])
            self.assertNotIn("active", control)
            self.assertNotIn("binding", control)
            self.assertIn("issue", control)
        for receipt in (ready, loaded):
            report = page(receipt)
            self.assertTrue(report["settings"]["weightPenalty"])
            self.assertEqual(report["controls"]["removeWeightPenalty"], {"value": False, "active": False, "dormant": False, "binding": {"player": "1"}})
            self.assertTrue(report["controls"]["keepHealth"]["active"])
        refused(invalid, "invalid_request")
        refused(missing, "invalid_request")
        refused(stale, "stale_action")
        self.assertEqual(page(armed)["shortcutFeedback"], "enabled")
        self.assertEqual(armed, replay)
        self.assertEqual(page(armed)["controls"]["removeWeightPenalty"], {"value": True, "active": True, "dormant": False, "binding": {"player": "1"}})
        self.assertEqual(page(pure)["controls"]["removeWeightPenalty"], page(armed)["controls"]["removeWeightPenalty"])
        self.assertTrue(page(pure)["controls"]["keepStamina"]["active"])
        # Actual Capacity is untouched by toggling the penalty row.
        self.assertEqual(page(armed)["controls"]["capacity"], progression(13))
        refused(retired, "stale_action")
        for report in (retired["state"]["workbench"], page(after), page(loaded_again)):
            self.assertTrue(report["settings"]["weightPenalty"])
            self.assertEqual(report["controls"]["removeWeightPenalty"], {"value": False, "active": False, "dormant": False, "binding": {"player": "2"}})
        self.assertEqual(page(rearmed)["shortcutFeedback"], "enabled")
        self.assertEqual(page(off)["shortcutFeedback"], "disabled")
        self.assertFalse(page(off)["settings"]["weightPenalty"])
        self.assertFalse(page(off)["controls"]["removeWeightPenalty"]["active"])
        self.assertEqual([line for line in self.trace() if line.startswith("weight:")],
                         ["weight:weight-on:1:true", "weight:weight-rearm:2:true", "weight:weight-off:2:false"])
        self.assertIn("stale:scene-race", self.trace())

    def test_weight_normal_row_is_armed_but_unaffected(self):
        (*_, ready, armed, cleared) = self.exchange(*self.connect(), call("set_weight_penalty", "arm-normal", player="1", enabled=True),
                                                    call("disable_all", "normal-cleanup"), scenario="weight-normal")
        self.assertEqual(page(armed)["shortcutFeedback"], "deferred")
        self.assertEqual(page(armed)["controls"]["removeWeightPenalty"], {"value": True, "active": False, "dormant": True, "binding": {"player": "1"}})
        self.assertEqual(page(armed)["controls"]["capacity"], page(ready)["controls"]["capacity"])
        self.assertEqual(page(cleared)["shortcutFeedback"], "disabled")
        self.assertFalse(page(cleared)["controls"]["removeWeightPenalty"]["value"])
        self.assertIn("disable-all:normal-cleanup", self.trace())

    def test_weight_known_cleanup_pending_is_never_confirmed_as_disabled(self):
        (*_, ready, chosen, armed, pending, replay, observed, blocked, all_pending, all_replay, cleanup_ready, released) = self.exchange(
            *self.connect(), call("set_feature", "keep-health", feature="health", enabled=True),
            call("set_weight_penalty", "weight-on", player="1", enabled=True), call("set_weight_penalty", "weight-off", player="1", enabled=False),
            call("set_weight_penalty", "weight-off", player="1", enabled=False), call("status"),
            call("set_weight_penalty", "blocked-rearm", player="1", enabled=True),
            call("disable_all", "all-pending"), call("disable_all", "all-pending"),
            call("status"), call("disable_all", "cleanup-after-ready"),
            scenario="weight-cleanup-pending")
        self.assertTrue(page(armed)["controls"]["removeWeightPenalty"]["active"])
        self.assertEqual(pending, replay)
        self.assertEqual(all_pending, all_replay)
        for receipt in (pending, all_pending):
            refused(receipt, "cleanup_pending")
            self.assertEqual(receipt["error"]["presentation"], "liesOfP.error.weightCleanupPending")
            self.assertEqual(receipt["targetScope"], {"kind": "process", "pid": 42})
            report = receipt["state"]["workbench"]
            self.assertTrue(report["connected"])
            self.assertNotIn("shortcutFeedback", report)
            self.assertEqual(report["notice"]["text"]["key"], "liesOfP.error.weightCleanupPending")
            self.assertFalse(report["settings"]["weightPenalty"])
        for report in (pending["state"]["workbench"], page(observed), all_pending["state"]["workbench"]):
            control = report["controls"]["removeWeightPenalty"]
            self.assertFalse(control["value"])
            self.assertFalse(control["dormant"])
            self.assertNotIn("active", control, "Unknown affected state must not be reported as false/confirmed")
            self.assertNotIn("binding", control)
            self.assertEqual(control["issue"]["key"], "liesOfP.error.weightCleanupPending")
            self.assertEqual(report["currentIssues"][0]["text"]["key"], "liesOfP.error.weightCleanupPending")
        self.assertTrue(pending["state"]["workbench"]["controls"]["keepHealth"]["active"], "Separate weight cleanup does not alter pure choice")
        self.assertFalse(all_pending["state"]["workbench"]["controls"]["keepHealth"]["active"], "DisableAll reaches neutral pure state despite pending cleanup")
        refused(blocked, "not_ready")
        # Only a genuine fixture lifecycle transition to a new ready owner
        # clears the warning; a subsequent explicit safety action may succeed.
        self.assertNotIn("currentIssues", page(cleanup_ready))
        self.assertEqual(page(cleanup_ready)["controls"]["removeWeightPenalty"], {"value": False, "active": False, "dormant": False, "binding": {"player": "2"}})
        self.assertEqual(page(released)["shortcutFeedback"], "disabled")
        self.assertNotIn("currentIssues", page(released))
        self.assertEqual(page(released)["controls"]["removeWeightPenalty"], page(cleanup_ready)["controls"]["removeWeightPenalty"])
        trace = self.trace()
        self.assertEqual(trace.count("weight:weight-off:1:false"), 1)
        self.assertEqual(trace.count("disable-all:all-pending"), 1)
        self.assertEqual(trace.count("weight-cleanup-proven:2"), 1)
        self.assertEqual(trace.count("disable-all:cleanup-after-ready"), 1)
        self.assertLess(trace.index("weight-cleanup-proven:2"), trace.index("disable-all:cleanup-after-ready"))
        self.assertFalse(any("blocked-rearm" in line for line in trace))

    def test_weight_disconnect_pending_closes_without_restoration_success(self):
        (*_, armed, pending, after) = self.exchange(*self.connect(), call("set_weight_penalty", "arm", player="1", enabled=True),
                                                    call("disconnect", "detach-pending"), call("status"), scenario="weight-disconnect-pending")
        self.assertTrue(page(armed)["controls"]["removeWeightPenalty"]["active"])
        refused(pending, "cleanup_pending")
        report = pending["state"]["workbench"]
        self.assertFalse(report["connected"])
        self.assertNotIn("shortcutFeedback", report)
        self.assertEqual(report["notice"]["text"]["key"], "liesOfP.error.weightCleanupPending")
        for current in (report, page(after)):
            weight = current["controls"]["removeWeightPenalty"]
            self.assertFalse(weight["value"])
            self.assertNotIn("active", weight)
            self.assertNotIn("binding", weight)
        self.assertIn("disconnect:detach-pending", self.trace())
        self.assertEqual(self.trace().count("connect"), 1)

    def test_weight_unknown_fences_new_actions_and_does_not_replay(self):
        (*_, ready, lost, replay, blocked, off) = self.exchange(*self.connect(),
            call("set_weight_penalty", "weight-lost", player="1", enabled=True), call("set_weight_penalty", "weight-lost", player="1", enabled=True),
            call("set_weight_penalty", "new-weight", player="1", enabled=True), call("disable_all", "blocked-cleanup"), scenario="weight-heavy")
        refused(lost, "outcome_unknown")
        self.assertEqual(lost, replay)
        refused(blocked, "outcome_unknown", earlier=True)
        self.assertEqual(blocked["error"]["earlierRequestID"], "weight-lost")
        self.assertEqual(page(off)["shortcutFeedback"], "unconfirmed")
        self.assertEqual(page(off)["notice"]["text"]["key"], "liesOfP.error.localCleanupOnly")
        self.assertEqual(off["targetScope"], {"kind": "independent"})
        report = lost["state"]["workbench"]
        self.assertEqual(report["status"]["key"], "host.status.restartRequired")
        self.assertNotIn("binding", report["controls"]["removeWeightPenalty"])
        self.assertNotIn("active", report["controls"]["removeWeightPenalty"])
        self.assertFalse(report["settings"]["weightPenalty"])
        self.assertEqual([line for line in self.trace() if line.startswith("weight:")], ["weight:weight-lost:1:true"])
        self.assertNotIn("disable-all:blocked-cleanup", self.trace())

    def test_partial_durability_requires_current_positive_point_balance(self):
        for scenario, point, active in (("eligible-durability", 30, True), ("zero-durability", 0, False)):
            with self.subTest(scenario=scenario):
                home = self.base / self._testMethodName / scenario
                (*_, before, chosen) = self.exchange(*self.connect(),
                    call("set_feature", "durability-on", feature="durability", enabled=True), home=home, scenario=scenario)
                control = page(chosen)["controls"]["keepDurability"]
                self.assertEqual(control["active"], active)
                self.assertEqual(control["dormant"], not active)
                self.assertEqual(page(chosen)["shortcutFeedback"], "enabled" if active else "deferred")
                expected = vital(point, 50, weapon=True) if active else {"value": 0, "issue": {"key": "liesOfP.error.weaponBroken"}}
                self.assertEqual(page(before)["controls"]["durability"], expected)
                self.assertEqual(page(chosen)["controls"]["durability"], page(before)["controls"]["durability"])

    def test_declared_actions_and_editable_numbers(self):
        workbench = read(MODULE / "workbench.json")
        sections = workbench["sections"]
        rows = {row["id"]: row for section in sections for group in section["groups"] for row in group.get("rows", [])}
        self.assertEqual([s["id"] for s in sections], ["values", "common", "combat", "selectedInventory", "management"])
        by_section = {s["id"]:s for s in sections}
        value_groups = by_section["values"]["groups"]
        self.assertEqual(len(value_groups),2)
        self.assertFalse(value_groups[0].get("collapsed",False))
        self.assertEqual(value_groups[0].get("columns",4),4)
        self.assertEqual([m["id"] for m in value_groups[0]["metrics"]],["health","stamina","fable","legion"])
        self.assertTrue(value_groups[1]["collapsed"])
        metrics = {m["id"]:m for m in value_groups[1]["metrics"]}
        common = by_section["common"]["groups"]
        self.assertEqual([r["id"] for r in common[-1]["rows"]],["gameSpeed"])
        expected_common = ["preventDamage", "keepHealth", "keepStamina", "keepFable", "keepLegion", "keepPulseCells",
                           "keepDurability", "keepConsumables", "oneHitOrdinary", "ordinaryStagger"]
        self.assertEqual([row["id"] for row in common[0]["rows"]], expected_common)
        self.assertTrue(all(row["kind"] == "toggle" and row["shortcut"] for row in common[0]["rows"]))
        self.assertEqual(rows["gameSpeed"]["kind"], "speed")
        self.assertEqual(len(common), 2)
        self.assertEqual([r["id"] for g in by_section["combat"]["groups"] for r in g["rows"]],
                         ["criticalRate", "removeWeightPenalty", "lightDash", "visualConcealment", "preventEnvironmentalBuildup", "flight"])
        self.assertEqual([[r["id"] for r in g["rows"]] for g in by_section["selectedInventory"]["groups"]], [
            ["dropRate100", "retainDeathErgo", "holdConsumableBuffs", "keepSpecialGrindstone", "keepReinforcementMaterials"],
            ["querySelectedItem", "setSelectedItemCount"], ["queryHumanity", "increaseHumanity"],
        ])
        self.assertTrue(rows["querySelectedItem"]["shortcut"])
        self.assertNotIn("wheel", json.dumps(sections).lower())
        self.assertNotIn("refill", json.dumps(sections))
        self.assertEqual(rows["setSelectedItemCount"]["inputs"][0]["param"], "value")
        self.assertEqual(rows["queryHumanity"]["inputs"][0]["param"], "amount")
        self.assertEqual(rows["increaseHumanity"]["action"]["params"], {"confirmed": True})
        self.assertIn("confirmation", rows["increaseHumanity"])
        self.assertEqual(rows["criticalRate"]["kind"], "percent")
        self.assertEqual(rows["criticalRate"]["percent"], {
            "meaning": "absoluteProbability", "minimum": 0, "maximum": 100, "factor": False, "step": 1, "reset": None})
        self.assertEqual(rows["criticalRate"]["action"], {"command": "set_critical_rate", "valueParam": "value"})
        self.assertEqual(workbench["shortcuts"], {"retired": ["refill"], "speedPrecision": "float32"})
        for control, feature in (("keepConsumables", "consumables"), ("keepPulseCells", "pulseCells")):
            self.assertEqual(rows[control]["action"], {"command": "set_feature", "params": {"feature": feature}, "valueParam": "enabled"})
            self.assertTrue(rows[control]["shortcut"])
        for feature in ("visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup",
                        "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone",
                        "dropRate100", "flight"):
            self.assertEqual(rows[feature]["kind"], "toggle")
            self.assertEqual(rows[feature]["action"], {"command": "set_feature", "params": {"feature": feature}, "valueParam": "enabled"})
            self.assertTrue(rows[feature]["shortcut"])
        gain = metrics["ergoGainMultiplier"]
        self.assertEqual(gain["style"], "percent")
        self.assertEqual(gain["edit"]["action"], {"command": "set_ergo_gain", "valueParam": "factor"})
        self.assertEqual(gain["edit"]["percent"], {"meaning": "relativeScale", "minimum": 100, "maximum": 1000,
                                                  "step": 1, "factor": True, "reset": 1})
        for control, command in (("damageMultiplier", "set_damage_multiplier"), ("defenseMultiplier", "set_defense_multiplier"),
                                 ("movementSpeedMultiplier", "set_movement_multiplier"), ("perfectGuardMultiplier", "set_perfect_guard_multiplier"),
                                 ("attackSpeedMultiplier", "set_attack_speed_multiplier")):
            factor = metrics[control]
            self.assertEqual(factor["style"], "percent")
            self.assertEqual(factor["edit"]["action"], {"command": command, "valueParam": "factor"})
            self.assertEqual(factor["edit"]["percent"], {"meaning": "relativeScale", "minimum": 25, "maximum": 300,
                                                        "step": 1, "factor": True, "reset": 1})
        enemy = metrics["enemyAnimationMultiplier"]
        self.assertEqual(enemy["style"], "percent")
        self.assertEqual(enemy["edit"]["action"], {"command": "set_enemy_animation_multiplier", "valueParam": "factor"})
        self.assertEqual(enemy["edit"]["percent"], {"meaning": "relativeScale", "minimum": 25, "maximum": 100, "step": 1, "factor": True, "reset": 1})
        self.assertEqual({id for id,m in metrics.items() if m.get("style")=="percent"},
                         {"ergoGainMultiplier","damageMultiplier","defenseMultiplier","movementSpeedMultiplier","perfectGuardMultiplier","attackSpeedMultiplier","enemyAnimationMultiplier"})
        for metric in metrics.values():
            if metric.get("style")=="percent":
                self.assertEqual(metric["resetTitle"],"host.control.reset")
                self.assertNotIn(metric["id"],rows)
        weight = rows["removeWeightPenalty"]
        self.assertEqual(weight["kind"], "toggle")
        self.assertEqual(weight["action"], {"command": "set_weight_penalty", "valueParam": "enabled"})
        self.assertTrue(weight["shortcut"])
        commands = {entry["name"]: entry for entry in read(MODULE / "commands.json")}
        self.assertEqual({name for name, row in commands.items() if row.get("pureObservation")}, {
            "status", "passive_status", "diagnostics", "list_profiles",
            "query_selected_item", "query_humanity", "query_wheel",
            "stage_humanity_increase", "stage_wheel_grant",
            "save_editor_inventory", "save_editor_open", "save_editor_query", "save_editor_detail",
            "save_editor_review",
        })
        for name in ("query_selected_item", "query_humanity", "query_wheel",
                     "stage_humanity_increase", "stage_wheel_grant"):
            self.assertTrue(commands[name]["requiresTrustedTarget"] and commands[name]["requiresTargetOwnership"])
        for name in ("prepare", "restore"):
            self.assertTrue(commands[name]["requiresTargetOwnership"])
            self.assertFalse(commands[name]["requiresTrustedTarget"] or commands[name]["supportsOfflineIntent"])
        self.assertTrue(commands["status"]["requiresTargetOwnership"])
        for name in ("passive_status", "diagnostics"):
            self.assertFalse(commands[name]["requiresTrustedTarget"] or commands[name]["requiresTargetOwnership"])
        self.assertTrue(commands["set_weight_penalty"]["requiresTargetOwnership"])
        self.assertFalse(commands["set_weight_penalty"]["supportsOfflineIntent"])
        self.assertNotIn("refill", commands)
        everything = {**{m["id"]: m for m in value_groups[0]["metrics"]}, **metrics}
        for name, (minimum, maximum) in ABSOLUTE.items():
            self.assertEqual(everything[name]["edit"], {
                "count": {"minimum": minimum, "maximum": maximum},
                "action": {"command": "set_metric", "params": {"metric": name}, "valueParam": "value"}})
        for name, maximum in MAXIMUMS.items():
            edit = everything[name]["maximumEdit"]
            self.assertEqual((edit["id"], edit["count"], edit["action"]["params"]),
                             (maximum, {"minimum": 1, "maximum": 999999}, {"metric": maximum}))
        self.assertTrue(commands["set_metric"]["requiresTrustedTarget"] and commands["set_metric"]["requiresTargetOwnership"])
        self.assertFalse(commands["set_metric"]["supportsOfflineIntent"])
        readings = value_groups[1]["metrics"][-9:]
        self.assertEqual([metric["id"] for metric in readings], [
            "level", "humanity", "humanityLevel",
            "vitality", "vigor", "capacity", "motivity", "technique", "advance"])

    def test_default_connect_skips_mutating_apply_only_for_proven_fresh_lease(self):
        for scenario in ("menu", "ready-on-connect"):
            with self.subTest(scenario=scenario):
                home = self.base / (self._testMethodName + "-" + scenario)
                (*_, ready) = self.exchange(*self.connect(), home=home, scenario=scenario)
                self.assertTrue(page(ready)["connected"])
                self.assertEqual(page(ready)["settings"]["speed"], 1)
                self.assertEqual(self.trace(home), ["status", "launch", "status", "connect", "status"])
        for scenario in ("unproven-ready", "conflicting-active", "conflicting-attributes", "conflicting-speed", "conflicting-gain", "conflicting-damage", "conflicting-defense",
                         "conflicting-movement", "conflicting-guard", "conflicting-attack-speed", "conflicting-enemy-animation", "conflicting-critical-rate"):
            with self.subTest(scenario=scenario):
                home = self.base / (self._testMethodName + "-" + scenario)
                (*_, ready) = self.exchange(*self.connect(), home=home, scenario=scenario)
                self.assertTrue(page(ready)["connected"])
                self.assertIn("apply:connect", self.trace(home))
        home = self.base / (self._testMethodName + "-repeat")
        (*_, existing) = self.exchange(*self.connect(), call("connect", "existing"), home=home, scenario="ready-on-connect")
        self.assertTrue(page(existing)["connected"])
        self.assertNotIn("apply:connect", self.trace(home))
        self.assertIn("apply:existing", self.trace(home))
        home = self.base / (self._testMethodName + "-intent")
        (*_, desired) = self.exchange(call("restore_settings", **legacy_settings(health=True)),
                                     *self.connect(), home=home, scenario="ready-on-connect")
        self.assertTrue(page(desired)["controls"]["keepHealth"]["active"])
        self.assertIn("apply:connect", self.trace(home))

    def test_passive_discovery_does_not_drop_existing_lease(self):
        (*_, ready, passive, chosen, disconnected) = self.exchange(
            *self.connect(), call("passive_status"),
            call("set_feature", "after-passive", feature="health", enabled=True),
            call("disconnect", "detach"),
        )
        # The passive probe must not send native read or change which lease the
        # next active action is operating against.
        trace = self.trace()
        self.assertEqual(trace, ["status", "launch", "status", "connect", "status",
                                 "passive", "apply:after-passive", "disconnect:detach"])
        self.assertEqual(page(passive), page(ready))
        self.assertTrue(page(chosen)["controls"]["keepHealth"]["active"])
        self.assertFalse(page(disconnected)["connected"])

    def test_durable_settings_and_profile_round_trip(self):
        home = self.base / self._testMethodName
        shortcut = {"keyCode": 18, "modifiers": 512, "keyLabel": "1"}
        legacy_choices = {"health": False, "stamina": False, "fable": False, "legion": False,
                          "durability": False, "invulnerability": True, "speed": 1,
                          "attributes": dict(vitality=0, vigor=0, capacity=8, motivity=0, technique=0, advance=0)}
        # Profile persistence is independent from connection. Restore saved
        # choices, not fictitious detached native capability.
        prior, initial, chosen, saved, reset, loaded = self.exchange(
            call("restore_settings", **legacy_choices), call("status"),
            call("restore_settings", **dict(legacy_choices, health=True, speed=1.75, ergoGain=2.5, damageFactor=2.5, defenseFactor=.5,
                                            movementFactor=1.5, guardFactor=2, attackSpeedFactor=.75, weightPenalty=True, consumables=True, pulseCells=True, visualConcealment=True, retainDeathErgo=True, oneHitOrdinary=True, lightDash=True, preventEnvironmentalBuildup=True, holdConsumableBuffs=True, ordinaryStagger=True, keepReinforcementMaterials=True, keepSpecialGrindstone=True, enemyAnimationFactor=.5, criticalRate=0, dropRate100=True, flight=True)),
            call("save_profile", name="Fixture", shortcuts={"keepHealth": shortcut}),
            call("disable_all"), call("load_profile", name="Fixture"), home=home,
        )
        self.assertEqual(page(prior)["settings"], dict(legacy_choices, dropRate100=False, flight=False, criticalRate=None, ergoGain=1, damageFactor=1, defenseFactor=1, movementFactor=1, guardFactor=1, attackSpeedFactor=1, weightPenalty=False, consumables=False, pulseCells=False, visualConcealment=False, retainDeathErgo=False, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1))
        self.assertNotIn("value", page(initial)["controls"]["capacity"], "Old temporary setting is not a live stat")
        self.assertTrue(saved["ok"], saved)
        for key in ("health", "invulnerability", "consumables", "pulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone"):
            self.assertFalse(page(reset)["settings"][key])
        self.assertFalse(page(reset)["settings"]["flight"])
        self.assertFalse(page(reset)["settings"]["dropRate100"])
        self.assertIsNone(page(reset)["settings"]["criticalRate"])
        self.assertEqual(page(reset)["settings"]["ergoGain"], 1)
        self.assertEqual(page(reset)["settings"]["damageFactor"], 1)
        self.assertEqual(page(reset)["settings"]["defenseFactor"], 1)
        for field in ("movementFactor", "guardFactor", "attackSpeedFactor", "enemyAnimationFactor"):
            self.assertEqual(page(reset)["settings"][field], 1)
        self.assertFalse(page(reset)["settings"]["weightPenalty"])
        self.assertEqual(page(reset)["shortcutFeedback"], "deferred")
        self.assertEqual(page(loaded)["settings"], page(chosen)["settings"])
        self.assertTrue(page(loaded)["settings"]["weightPenalty"])
        self.assertFalse(page(loaded)["controls"]["removeWeightPenalty"]["value"])
        self.assertNotIn("binding", page(loaded)["controls"]["removeWeightPenalty"])
        self.assertEqual(loaded["result"]["shortcuts"]["keepHealth"], shortcut)
        self.assertNotIn("shortcutFeedback", page(loaded))
        self.assertEqual(self.trace(home), ["status"])
        files = list((home / "Library/Application Support/MacGamingTrainer/lies_of_p/profiles").glob("*.json"))
        self.assertEqual(len(files), 1)
        stored = read(files[0])
        self.assertEqual(stored["settings"], page(chosen)["settings"])
        self.assertEqual(set(stored["settings"]), {"health", "stamina", "fable", "legion", "durability", "invulnerability",
                                                   "speed", "ergoGain", "damageFactor", "defenseFactor", "movementFactor", "guardFactor", "attackSpeedFactor", "weightPenalty", "consumables", "pulseCells", "visualConcealment", "retainDeathErgo", "oneHitOrdinary", "lightDash", "preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "keepReinforcementMaterials", "keepSpecialGrindstone", "enemyAnimationFactor", "attributes", "dropRate100", "flight", "criticalRate"})
        self.assertTrue(stored["settings"]["invulnerability"])
        self.assertEqual(stored["settings"]["attributes"]["capacity"], 8)
        self.assertTrue(stored["settings"]["keepReinforcementMaterials"])
        self.assertTrue(stored["settings"]["keepSpecialGrindstone"])
        self.assertEqual(stored["settings"]["criticalRate"], 0)
        self.assertTrue(stored["settings"]["dropRate100"])
        self.assertTrue(stored["settings"]["flight"])
        # Released 1.0 settings lacked all three choices. Never turn them on at import.
        old_settings = dict(stored["settings"])
        for field in ("dropRate100", "flight", "criticalRate"):
            del old_settings[field]
        files[0].write_text(json.dumps(dict(stored, settings=old_settings)))
        migrated_profile, = self.exchange(call("load_profile", name="Fixture"), home=home)
        self.assertEqual(page(migrated_profile)["settings"], dict(old_settings, dropRate100=False, flight=False, criticalRate=None))
        self.assertEqual(migrated_profile["result"]["shortcuts"]["keepHealth"], shortcut)
        pre_grindstone = dict(stored["settings"])
        pre_grindstone.pop("keepSpecialGrindstone")
        pre_grindstone_migrated = dict(pre_grindstone, keepSpecialGrindstone=False)
        pre_reinforcement = dict(pre_grindstone)
        pre_reinforcement.pop("keepReinforcementMaterials")
        pre_reinforcement_migrated = dict(pre_reinforcement, keepReinforcementMaterials=False, keepSpecialGrindstone=False)
        pre_p2 = dict(pre_reinforcement)
        for key in ("preventEnvironmentalBuildup", "holdConsumableBuffs", "ordinaryStagger", "enemyAnimationFactor"): pre_p2.pop(key)
        pre_p2_migrated = dict(pre_p2, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        pre_ordinary = dict(pre_p2)
        for key in ("oneHitOrdinary", "lightDash"): pre_ordinary.pop(key)
        pre_ordinary_migrated = dict(pre_ordinary, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        pre_sight_death = dict(pre_ordinary)
        for key in ("visualConcealment", "retainDeathErgo"): pre_sight_death.pop(key)
        pre_sight_death_migrated = dict(pre_sight_death, visualConcealment=False, retainDeathErgo=False, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        pre_weight = dict(pre_sight_death)
        pre_weight.pop("weightPenalty")
        pre_weight_migrated = dict(pre_weight, weightPenalty=False, visualConcealment=False, retainDeathErgo=False, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        previous = dict(pre_weight)
        for key in ("movementFactor", "guardFactor", "attackSpeedFactor"): previous.pop(key)
        previous_migrated = dict(previous, movementFactor=1, guardFactor=1, attackSpeedFactor=1, weightPenalty=False, visualConcealment=False, retainDeathErgo=False, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        legacy = dict(previous)
        for key in ("invulnerability", "ergoGain", "damageFactor", "defenseFactor", "consumables", "pulseCells"): legacy.pop(key)
        migrated = dict(legacy, invulnerability=False, ergoGain=1, damageFactor=1, defenseFactor=1,
                        movementFactor=1, guardFactor=1, attackSpeedFactor=1, weightPenalty=False, consumables=False, pulseCells=False, visualConcealment=False, retainDeathErgo=False, oneHitOrdinary=False, lightDash=False, preventEnvironmentalBuildup=False, holdConsumableBuffs=False, ordinaryStagger=False, keepReinforcementMaterials=False, keepSpecialGrindstone=False, enemyAnimationFactor=1)
        for field, fallback in (("dropRate100", False), ("flight", False), ("criticalRate", None)):
            del legacy[field]
            migrated[field] = fallback
        # Simulate a pre-event profile on the test-owned storage only.
        files[0].write_text(json.dumps(dict(stored, settings=legacy)))
        # A replacement Worker preserves old fields but cannot adopt observed
        # values, malformed count tokens or invalid reward factors.
        bad = dict(stored["settings"], player="1")
        bad_count = dict(stored["settings"], attributes=dict(stored["settings"]["attributes"], capacity=1.5))
        bad_factor = dict(stored["settings"], ergoGain=10.5)
        bad_damage = dict(stored["settings"], damageFactor=1.005)
        bad_defense = dict(stored["settings"], defenseFactor=.24)
        bad_movement = dict(stored["settings"], movementFactor=.24)
        bad_guard = dict(stored["settings"], guardFactor=3.01)
        bad_attack = dict(stored["settings"], attackSpeedFactor=1.005)
        bad_weight = dict(stored["settings"], weightPenalty=1)
        bad_visual = dict(stored["settings"], visualConcealment=1)
        bad_death = dict(stored["settings"], retainDeathErgo="true")
        bad_onehit = dict(stored["settings"], oneHitOrdinary=1)
        bad_dash = dict(stored["settings"], lightDash="true")
        bad_p2 = [dict(stored["settings"], **{key: malformed}) for key, malformed in
                  [("preventEnvironmentalBuildup", 1), ("holdConsumableBuffs", "true"), ("ordinaryStagger", 0), ("keepReinforcementMaterials", 1), ("keepSpecialGrindstone", 1), ("enemyAnimationFactor", 1.01)]]
        (valid, pre_grind, pre_reinforce, pre_extra, pre_latest, pre_new, newest, recent, old, bad_owner, noninteger, invalid_factor, invalid_damage, invalid_defense, invalid_movement, invalid_guard,
         invalid_attack, invalid_weight, invalid_visual, invalid_death, invalid_onehit, invalid_dash, invalid_env, invalid_buff, invalid_stagger, invalid_reinforcement, invalid_grindstone, invalid_enemy, listed, loaded_again, deleted, missing) = self.exchange(
            call("restore_settings", **stored["settings"]), call("restore_settings", **pre_grindstone), call("restore_settings", **pre_reinforcement), call("restore_settings", **pre_p2), call("restore_settings", **pre_ordinary), call("restore_settings", **pre_sight_death), call("restore_settings", **pre_weight), call("restore_settings", **previous),
            call("restore_settings", **legacy), call("restore_settings", **bad),
            call("restore_settings", **bad_count), call("restore_settings", **bad_factor), call("restore_settings", **bad_damage),
            call("restore_settings", **bad_defense), call("restore_settings", **bad_movement), call("restore_settings", **bad_guard),
            call("restore_settings", **bad_attack), call("restore_settings", **bad_weight), call("restore_settings", **bad_visual), call("restore_settings", **bad_death), call("restore_settings", **bad_onehit), call("restore_settings", **bad_dash), *(call("restore_settings", **fields) for fields in bad_p2), call("list_profiles"),
            call("load_profile", name="Fixture"), call("delete_profile", name="Fixture"), call("load_profile", name="Fixture"), home=home,
        )
        self.assertEqual(page(valid)["settings"], stored["settings"])
        self.assertEqual(page(pre_grind)["settings"], pre_grindstone_migrated)
        self.assertEqual(page(pre_reinforce)["settings"], pre_reinforcement_migrated)
        self.assertEqual(page(pre_extra)["settings"], pre_p2_migrated)
        self.assertEqual(page(pre_latest)["settings"], pre_ordinary_migrated)
        self.assertEqual(page(pre_new)["settings"], pre_sight_death_migrated)
        self.assertEqual(page(newest)["settings"], pre_weight_migrated)
        self.assertEqual(page(recent)["settings"], previous_migrated)
        self.assertEqual(page(old)["settings"], migrated)
        self.assertFalse(bad_owner["ok"], bad_owner)
        self.assertFalse(noninteger["ok"], noninteger)
        self.assertFalse(invalid_factor["ok"], invalid_factor)
        self.assertFalse(invalid_damage["ok"], invalid_damage)
        self.assertFalse(invalid_defense["ok"], invalid_defense)
        self.assertFalse(invalid_movement["ok"], invalid_movement)
        self.assertFalse(invalid_guard["ok"], invalid_guard)
        self.assertFalse(invalid_attack["ok"], invalid_attack)
        self.assertFalse(invalid_weight["ok"], invalid_weight)
        self.assertFalse(invalid_visual["ok"], invalid_visual)
        self.assertFalse(invalid_death["ok"], invalid_death)
        self.assertFalse(invalid_onehit["ok"], invalid_onehit)
        self.assertFalse(invalid_dash["ok"], invalid_dash)
        for result in (invalid_env, invalid_buff, invalid_stagger, invalid_reinforcement, invalid_grindstone, invalid_enemy): self.assertFalse(result["ok"], result)
        self.assertEqual([row["name"] for row in listed["result"]["profiles"]], ["Fixture"])
        self.assertEqual(page(loaded_again)["settings"], migrated)
        self.assertEqual(loaded_again["result"]["shortcuts"]["keepHealth"], shortcut)
        self.assertEqual(deleted["result"]["profiles"], [])
        refused(missing, "profile_not_found")
        self.assertFalse(files[0].exists())

    def test_newer_profile_is_visible_and_ordinary_edit_preserves_it(self):
        home = self.base / self._testMethodName
        saved, = self.exchange(call("save_profile", name="Future"), home=home)
        self.assertTrue(saved["ok"], saved)
        path, = (home / "Library/Application Support/MacGamingTrainer/lies_of_p/profiles").glob("*.json")
        future = dict(read(path), schemaVersion=2, futureData={"opaque": [1, 2, 3]})
        payload = json.dumps(future, ensure_ascii=False, indent=2).encode()
        path.write_bytes(payload)
        listed, load, overwrite, delete = self.exchange(
            call("list_profiles"), call("load_profile", name="Future"),
            call("save_profile", name="Future"), call("delete_profile", name="Future"), home=home,
        )
        self.assertEqual(listed["result"]["profiles"][0]["name"], "Future")
        refused(load, "profile_unsupported_schema")
        refused(overwrite, "profile_unsupported_schema")
        refused(delete, "profile_unsupported_schema")
        self.assertEqual(path.read_bytes(), payload)
        self.assertEqual(self.trace(home), [])


if __name__ == "__main__":
    unittest.main()
