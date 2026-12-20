"""The Swift worker's Direct packets and receipts against the real Route C consumer.

The worker's portable Dead Cells live codec (DeadCellsLiveReceipt.swift) is
compiled into a small probe. Its packets drive the production CommandMailbox.c
on the model HL 1.10 JIT runtime of fixtures/direct_consumer.c, and its decoder
reads full 82-token receipts returned through the 8-global DirectOverlayABI
bridge. Constants are pinned to the overlay generator's tools/overlay_fields.py. No game, debugger or listener."""

import ctypes
import itertools
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Modules/deadcells/tools"), str(Path(__file__).with_name("fixtures"))]

from mailbox_abi import ERROR, INSTALL_SUCCESS, OK, SUCCESS, UNKNOWN, Receipt, bind_library  # noqa: E402
from overlay_fields import (  # noqa: E402
    DECIMAL_SCALE, DISCOVERABLE_GEAR_BLUEPRINTS, DISCOVERABLE_OUTFIT_BLUEPRINTS, DROP_CHANCES, EDITABLE,
    EQUIPMENT_SLOTS, FIELDS, LOOT_CHANCES, PERMANENT_RUNES, PREFERENCE_FLAGS, PREFERENCE_MULTIPLIERS,
    REQUEST_HEADER, REVEAL_MAP, RUNE_STATUS_KEYS,
)

MONEY = EDITABLE["money"][0]
GAME_TIME = EDITABLE["gameTimeS"][0]
STOP_GAME_TIME = EDITABLE["stopGameTime"][0]
INVINCIBLE = EDITABLE["invincible"][0]
INFINITE_GOLD = EDITABLE["infiniteGold"][0]
INDEX = {field.name: index for index, field in enumerate(FIELDS)}
KINDS = {field.name: field.kind for field in FIELDS}
READ = ("money", "cells", "debt", "life", "maxLife", "curseCounter", "gameTimeS", "stopGameTime")
WRITTEN = ("money", "gameTimeS", "stopGameTime", "invincible", "infiniteGold")
TRAIL = {name: index for index, name in enumerate(("item", "level", "outcome", "detail", "biome", "scene"))}
TRAIL["revealed"] = 8
NOT_IN_RUN, MALFORMED, LAYOUT_MISMATCH, EXECUTION_ABORTED, NOT_STARTED = range(5)

PROBE = r"""
import Foundation
#if canImport(Glibc)
import Glibc
#endif

func hex(_ data: Data) -> String {
    data.map { byte -> String in
        let digits = String(byte, radix: 16)
        return digits.count == 1 ? "0" + digits : digits
    }.joined()
}

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

func makeWrite(_ field: String, _ value: String) -> DeadCellsLiveWrite? {
    switch field {
    case "money": return Int(value).flatMap(DeadCellsLiveWrite.money)
    case "gameTimeS": return Double(value).flatMap(DeadCellsLiveWrite.gameTime)
    case "stopGameTime":
        guard value == "true" || value == "false" else { return nil }
        return DeadCellsLiveWrite.stopGameTime(value == "true")
    case "invincible", "infiniteGold":
        guard value == "true" || value == "false" else { return nil }
        return DeadCellsLiveWrite.toggle(field, enabled: value == "true")
    default: return nil
    }
}

while let line = readLine() {
    let words = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
    switch words[0] {
    case "constants":
        let kinds: [DeadCellsLiveValue.Kind: String] = [.integer: "integer", .number: "number", .boolean: "boolean"]
        emit([
            "tokenCount": DeadCellsLiveReceipt.tokenCount, "fieldCount": DeadCellsLiveReceipt.fieldCount,
            "trailingCount": DeadCellsLiveReceipt.trailingCount,
            "observed": DeadCellsLiveReceipt.observedFields.map { [$0.name, $0.index, kinds[$0.kind]!] as [Any] },
            "toggleIndices": DeadCellsLiveReceipt.toggleFieldIndices,
            "profileGeneration": DeadCellsLiveReceipt.profileGenerationField,
            "outcome": DeadCellsLiveReceipt.outcomeToken, "level": DeadCellsLiveReceipt.levelToken,
            "scene": DeadCellsLiveReceipt.sceneToken, "revealed": DeadCellsLiveReceipt.mapRevealedToken,
            "status": Int(DeadCellsLivePacket.status),
            "operations": DeadCellsLiveWrite.operations.mapValues { Int($0) },
            "moneyRange": [DeadCellsLiveWrite.moneyRange.lowerBound, DeadCellsLiveWrite.moneyRange.upperBound],
            "gameTimeRange": [DeadCellsLiveWrite.gameTimeRange.lowerBound,
                              DeadCellsLiveWrite.gameTimeRange.upperBound],
            "decimalScale": DeadCellsLiveWrite.decimalScale,
        ] as [String: Any])
    case "fields":
        emit([
            "fields": DeadCellsLiveFields.fields.map { field -> [Any] in
                [field.id, field.category, field.kind.rawValue,
                 field.minimum.map { $0.json } ?? NSNull(), field.maximum.map { $0.json } ?? NSNull()]
            },
            "equipmentSlots": DeadCellsLiveFields.equipmentSlots,
            "permanentRunes": DeadCellsLiveFields.permanentRunes,
            "runeStatusKeys": DeadCellsLiveFields.runeStatusKeys,
            "preferenceFlags": DeadCellsLiveFields.preferenceFlags,
            "preferenceMultipliers": DeadCellsLiveFields.preferenceMultipliers,
            "lootChances": DeadCellsLiveFields.lootChances,
            "dropChances": DeadCellsLiveFields.dropChances,
            "discoverableGearBlueprints": DeadCellsLiveFields.discoverableGearBlueprints,
            "discoverableOutfitBlueprints": DeadCellsLiveFields.discoverableOutfitBlueprints,
        ] as [String: Any])
    case "write":
        if let write = makeWrite(words[1], words[2]) {
            emit(["field": write.field, "operation": Int(write.operation), "argument": Int(write.argument)])
        } else {
            emit(["field": NSNull()])
        }
    case "confirms":
        let parts = words[3].split(separator: " ", maxSplits: 1).map(String.init)
        guard let write = makeWrite(words[1], words[2]),
              let receipt = DeadCellsLiveReceipt(parts[1], sequence: UInt64(parts[0])!) else {
            emit(["confirmed": NSNull()])
            continue
        }
        emit(["confirmed": write.confirmed(by: receipt)])
    case "encode":
        let numbers = words[1...].joined(separator: " ").split(separator: " ").map { Int64($0)! }
        let packet = DeadCellsLivePacket.encode(sequence: UInt64(numbers[0]), operation: Int32(numbers[1]),
                                                value: Int32(numbers[2]), run: Int32(numbers[3]))
        if let packet { emit(["packet": hex(packet)]) } else { emit(["packet": NSNull()]) }
    case "decode":
        let receipt = DeadCellsLiveReceipt(words[3], sequence: UInt64(words[1])!)
        if let receipt {
            emit([
                "live": receipt.live(pid: Int32(words[2])!),
                "outcome": receipt.outcome,
                "tokenCount": receipt.rawTokens.count,
                "invincible": receipt.fieldToken("invincible") ?? NSNull(),
                "infiniteGold": receipt.fieldToken("infiniteGold") ?? NSNull(),
            ] as [String: Any])
        } else {
            emit(["live": NSNull()])
        }
    case "refusal":
        if let refusal = DeadCellsLiveRefusal(rawValue: Int32(words[1])!) {
            emit(["code": refusal.failure.code, "presentation": refusal.failure.presentation])
        } else {
            emit(["code": NSNull()])
        }
    default:
        fatalError("unknown probe command \(words[0])")
    }
}
"""


class DeadCellsDirectReceiptTests(unittest.TestCase):
    processes = itertools.count()

    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-dc-receipt-")
        cls.addClassCleanup(scratch.cleanup)
        root = Path(scratch.name)
        compiler, swiftc = shutil.which("cc"), shutil.which("swiftc")
        assert compiler, "A C compiler is required to build the Dead Cells consumer fixture"
        assert swiftc, "swiftc is required to build the worker's Dead Cells receipt probe"
        cls.library = root / "consumer.so"
        subprocess.run([
            compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC",
            "-dynamiclib" if sys.platform == "darwin" else "-shared",
            "-I", str(ROOT / "Modules/deadcells/native"), "-I", str(ROOT / "Native/CommandMailbox"),
            str(Path(__file__).parent / "fixtures/direct_consumer.c"), "-o", str(cls.library),
        ], check=True)
        main = root / "main.swift"
        main.write_text(PROBE)
        binary = root / "probe"
        subprocess.run([
            swiftc, "-package-name", "DeadCellsDirectReceipt", ROOT / "Sources/Core/Runtime/BackendWire.swift",
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift", ROOT / "Sources/Backend/WorkerAdapter.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Modules/deadcells/worker/DeadCellsLiveReceipt.swift",
            ROOT / "Modules/deadcells/worker/DeadCellsLiveFields.swift", main, "-o", binary,
        ], check=True, timeout=180)
        cls.probe = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        cls.addClassCleanup(cls.probe.wait, timeout=10)
        cls.addClassCleanup(cls.probe.stdin.close)

    @classmethod
    def ask(cls, *words):
        line = " ".join(str(word) for word in words)
        assert "\n" not in line
        cls.probe.stdin.write(line + "\n")
        cls.probe.stdin.flush()
        reply = cls.probe.stdout.readline()
        assert reply, "the receipt probe exited"
        return json.loads(reply)

    def setUp(self):
        image = self.library.with_name(f"{self._testMethodName}-{next(self.processes)}.so")
        shutil.copyfile(self.library, image)
        api = self.api = bind_library(image, "Dead Cells fixture")
        api.fixtureBootstrap.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        api.fixtureReconnect.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_char_p,
                                         ctypes.c_size_t]
        for name in ("fixtureSetup", "fixtureInRun", "fixtureSetRun", "fixtureNewProfile", "fixtureFrame",
                     "fixtureSetGameTime", "fixtureSetStopGameTime", "fixtureSetMapRevealed", "fixtureAbortNext",
                     "fixtureSetLevelId", "fixtureSkipConsumeNext"):
            getattr(api, name).restype = None
        api.fixtureSetLevelId.argtypes = [ctypes.c_char_p]
        api.fixtureSetGameTime.argtypes = [ctypes.c_double]
        api.fixtureGameTime.restype = ctypes.c_double
        api.fixtureSetup()
        diagnostic = ctypes.create_string_buffer(256)
        self.assertEqual(api.fixtureBootstrap(diagnostic, len(diagnostic)), INSTALL_SUCCESS, diagnostic.value)
        slot = ctypes.create_string_buffer(api.MGTMailboxSize())
        self.assertEqual(api.MGTMailboxInit(slot, len(slot), 7, 1, os.getpid(), os.getpid()), OK)
        self.lease = (slot, 7, 1)
        self.assertEqual(api.fixtureReconnect(*self.lease, diagnostic, len(diagnostic)), INSTALL_SUCCESS)
        self.sequence = 0

    def tearDown(self):
        self.assertEqual(self.api.fixtureHashLinkErrors(), 0)

    # -- helpers --

    def packet(self, sequence, operation=0, value=0, run=0):
        packet = self.ask("encode", sequence, operation, value, run)["packet"]
        return None if packet is None else bytes.fromhex(packet)

    def exchange(self, operation=0, value=0, run=0):
        self.sequence += 1
        packet = self.packet(self.sequence, operation, value, run)
        self.assertEqual(packet, REQUEST_HEADER.pack(self.sequence, operation, value, run, 0))
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, self.sequence, packet, len(packet)), OK)
        self.api.fixtureFrame(1, 0)
        output = ctypes.create_string_buffer(8192)
        receipt = Receipt()
        self.assertEqual(
            self.api.MGTMailboxRead(*self.lease, self.sequence, ctypes.byref(receipt), output, len(output)), OK)
        self.assertEqual(self.api.MGTMailboxAck(*self.lease, self.sequence), OK)
        return receipt.outcome, receipt.status, output.raw[:receipt.length].decode("utf-8")

    def write(self, field, value):
        token = str(value).lower() if type(value) is bool else str(value)
        reply = self.ask("write", field, token)
        return None if reply["field"] is None else (reply["operation"], reply["argument"])

    def confirms(self, field, value, text, sequence=None):
        token = str(value).lower() if type(value) is bool else str(value)
        return self.ask("confirms", field, token, f"{self.sequence if sequence is None else sequence} {text}")[
            "confirmed"]

    def decoded(self, text, sequence=None, pid=4242):
        return self.ask("decode", self.sequence if sequence is None else sequence, pid, text)

    def live(self, text, sequence=None, pid=4242):
        return self.decoded(text, sequence=sequence, pid=pid)["live"]

    def read(self, operation=0, value=0, run=0):
        outcome, status, text = self.exchange(operation, value, run)
        self.assertEqual((outcome, status), (SUCCESS, 0), text)
        live = self.live(text)
        self.assertIsNotNone(live, text)
        return live, text

    @staticmethod
    def values(live):
        return {row["id"]: row["value"] for row in live["rows"]}

    # -- tests --

    def test_constants_match_the_overlay_layout(self):
        constants = self.ask("constants")
        self.assertEqual(constants["fieldCount"], len(FIELDS))
        self.assertEqual(constants["trailingCount"], 14 + len(EQUIPMENT_SLOTS))
        self.assertEqual(constants["tokenCount"], 2 + len(FIELDS) + 14 + len(EQUIPMENT_SLOTS))
        self.assertEqual(constants["observed"], [[name, INDEX[name], KINDS[name]] for name in READ])
        self.assertEqual(constants["toggleIndices"],
                         {"invincible": INDEX["invincible"], "infiniteGold": INDEX["infiniteGold"]})
        self.assertEqual(constants["profileGeneration"], INDEX["runeProfileGeneration"])
        self.assertEqual([constants[name] for name in ("outcome", "level", "scene", "revealed")],
                         [TRAIL["outcome"], TRAIL["biome"], TRAIL["scene"], TRAIL["revealed"]])
        self.assertEqual(constants["status"], 0)
        self.assertEqual(constants["operations"], {name: EDITABLE[name][0] for name in WRITTEN})
        money, game_time = FIELDS[INDEX["money"]], FIELDS[INDEX["gameTimeS"]]
        self.assertEqual(constants["moneyRange"], [money.minimum, money.maximum])
        self.assertEqual(constants["gameTimeRange"], [game_time.minimum, game_time.maximum])
        self.assertEqual(constants["decimalScale"], DECIMAL_SCALE)
        self.assertEqual(len(self.packet(1)), REQUEST_HEADER.size)
        for name, which in (("notInRun", NOT_IN_RUN), ("malformed", MALFORMED), ("layoutMismatch", LAYOUT_MISMATCH),
                            ("notStarted", NOT_STARTED)):
            with self.subTest(refusal=name):
                self.assertIsNotNone(self.ask("refusal", self.api.fixtureRefusal(which))["code"])
        # Execution abort after startedSequence commit is UNKNOWN, never a refusal.
        self.assertIsNone(self.ask("refusal", self.api.fixtureRefusal(EXECUTION_ABORTED))["code"])

    def test_worker_field_tables_match_the_overlay_generator(self):
        # The generator (tools/overlay_fields.py) and the worker read one wire contract.
        tables = self.ask("fields")
        self.assertEqual(tables.pop("fields"), [
            [field.name, field.category, field.kind, field.minimum, field.maximum] for field in FIELDS
        ])
        self.assertEqual(tables, {
            "equipmentSlots": list(EQUIPMENT_SLOTS), "permanentRunes": list(PERMANENT_RUNES),
            "runeStatusKeys": list(RUNE_STATUS_KEYS), "preferenceFlags": list(PREFERENCE_FLAGS),
            "preferenceMultipliers": list(PREFERENCE_MULTIPLIERS), "lootChances": list(LOOT_CHANCES),
            "dropChances": list(DROP_CHANCES), "discoverableGearBlueprints": list(DISCOVERABLE_GEAR_BLUEPRINTS),
            "discoverableOutfitBlueprints": list(DISCOVERABLE_OUTFIT_BLUEPRINTS),
        })

    def test_packets_refuse_sequences_the_consumer_cannot_carry(self):
        self.assertIsNone(self.packet(0))
        self.assertIsNone(self.packet(2**31))
        self.assertIsNotNone(self.packet(2**31 - 1))

    def test_full_82_token_status_and_actions_decode_cleanly(self):
        live, text = self.read()
        self.assertEqual(live, {
            "phase": "ready", "pid": 4242, "runId": 12,
            "rows": [
                {"id": "money", "value": 606, "editable": True}, {"id": "cells", "value": 1, "editable": False},
                {"id": "debt", "value": 40, "editable": False}, {"id": "life", "value": 90, "editable": False},
                {"id": "maxLife", "value": 100, "editable": False},
                {"id": "curseCounter", "value": 3, "editable": False},
                {"id": "gameTimeS", "value": 321.25, "editable": True},
                {"id": "stopGameTime", "value": False, "editable": True},
            ],
            "encounter": {"sceneId": 35, "levelId": "PrisonStart", "mapRevealed": False},
        })
        info = self.decoded(text)
        self.assertEqual((info["tokenCount"], info["invincible"], info["infiniteGold"]), (82, "false", "false"))

        # Non-"blocked" action outcomes (e.g. REVEAL_MAP -> "ok") decode cleanly.
        live, text = self.read(REVEAL_MAP, 0, run=12)
        self.assertIs(live["encounter"]["mapRevealed"], True)
        self.assertEqual(self.decoded(text)["outcome"], "ok")

        # Non-finite game time is omitted cleanly without failing the receipt.
        self.api.fixtureSetGameTime(float("inf"))
        live, _ = self.read()
        self.assertNotIn("gameTimeS", self.values(live))
        self.assertEqual(len(live["rows"]), len(READ) - 1)

        # Tokens may contain spaces and non-ASCII UTF-8 without ambiguity.
        self.api.fixtureSetGameTime(321.25)
        self.api.fixtureSetLevelId("Prison Start Caf\u00e9".encode("utf-8"))
        live, text = self.read()
        self.assertEqual(live["encounter"]["levelId"], "Prison Start Caf\u00e9")
        self.assertEqual(self.decoded(text)["tokenCount"], 82)
        self.api.fixtureSetLevelId(b"PrisonStart")

    def test_worker_builds_value_and_toggle_writes_in_range(self):
        self.assertEqual(self.write("money", 173), (MONEY, 173))
        self.assertEqual(self.write("gameTimeS", 123.45), (GAME_TIME, 12345))
        self.assertEqual(self.write("gameTimeS", 0.125), (GAME_TIME, round(0.125 * DECIMAL_SCALE)))
        self.assertEqual(self.write("stopGameTime", True), (STOP_GAME_TIME, 1))
        self.assertEqual(self.write("invincible", True), (INVINCIBLE, 1))
        self.assertEqual(self.write("infiniteGold", False), (INFINITE_GOLD, 0))
        for field, value in (("money", -1), ("money", 100_000_000), ("gameTimeS", -0.01), ("gameTimeS", 604800.01),
                             ("gameTimeS", "nan"), ("gameTimeS", "inf"), ("stopGameTime", 1),
                             ("invincible", 1), ("cells", 5)):
            with self.subTest(field=field, value=value):
                self.assertIsNone(self.write(field, value))

    def test_value_and_toggle_writes_read_back_in_the_same_receipt(self):
        live, text = self.read(MONEY, 173, run=12)
        self.assertEqual(self.values(live)["money"], 173)
        self.assertTrue(self.confirms("money", 173, text))
        self.assertFalse(self.confirms("money", 606, text))

        live, text = self.read(GAME_TIME, 12345, run=12)
        self.assertEqual(self.values(live)["gameTimeS"], 123.45)
        self.assertTrue(self.confirms("gameTimeS", 123.45, text))

        live, text = self.read(STOP_GAME_TIME, 1, run=12)
        self.assertIs(self.values(live)["stopGameTime"], True)
        self.assertTrue(self.confirms("stopGameTime", True, text))

        _, text = self.read(INVINCIBLE, 1, run=12)
        self.assertTrue(self.confirms("invincible", True, text))
        self.assertFalse(self.confirms("invincible", False, text))

        _, text = self.read(INFINITE_GOLD, 1, run=12)
        self.assertTrue(self.confirms("infiniteGold", True, text))
        self.assertFalse(self.confirms("infiniteGold", False, text))

    def test_write_for_an_ended_run_reads_the_new_run_and_changes_nothing(self):
        self.api.fixtureSetRun(13)
        live, _ = self.read(MONEY, 99, run=12)
        self.assertEqual((live["runId"], self.values(live)["money"]), (13, 606))
        self.assertEqual(self.api.fixtureMoney(), 606)

    def test_refusals_and_hard_rule_2_abort_classification(self):
        self.api.fixtureInRun(0)
        outcome, status, _ = self.exchange()
        self.assertEqual(outcome, ERROR)
        self.assertEqual(self.ask("refusal", status),
                         {"code": "runtime_not_ready", "presentation": "deadcells.live.waitingForRun"})

        self.api.fixtureInRun(1)
        self.api.fixtureSkipConsumeNext(1)
        outcome, status, _ = self.exchange()
        self.assertEqual(outcome, ERROR)
        self.assertEqual(self.ask("refusal", status),
                         {"code": "runtime_not_ready", "presentation": "deadcells.live.waitingForRun"})

        self.api.fixtureAbortNext(1)
        outcome, status, _ = self.exchange(MONEY, 173, run=12)
        self.assertEqual(outcome, UNKNOWN)
        self.assertIsNone(self.ask("refusal", status)["code"])
        self.assertTrue(self.api.fixtureTainted())

    def test_decoder_rejects_malformed_82_token_receipts(self):
        _, text = self.read()
        tokens = text.split("\x1f")
        self.assertIsNone(self.live(text, sequence=self.sequence + 1))
        trailing = 2 + len(FIELDS)

        def changed(index, token):
            altered = list(tokens)
            altered[index] = token
            return "\x1f".join(altered)

        cases = {
            "short": "\x1f".join(tokens[:-1]),
            "long": text + "\x1f-",
            "double separator": text.replace("\x1f", "\x1f\x1f", 1),
            "run": changed(1, "x"),
            "money": changed(2 + INDEX["money"], "-"),
            "cells": changed(2 + INDEX["cells"], "1.5"),
            "generation": changed(2 + INDEX["runeProfileGeneration"], "-"),
            "debt": changed(2 + INDEX["debt"], "-"),
            "curse": changed(2 + INDEX["curseCounter"], "true"),
            "game time": changed(2 + INDEX["gameTimeS"], "nan"),
            "game time hex": changed(2 + INDEX["gameTimeS"], "0x1p3"),
            "game time comma": changed(2 + INDEX["gameTimeS"], "321,25"),
            "freeze": changed(2 + INDEX["stopGameTime"], "1"),
            "freeze missing": changed(2 + INDEX["stopGameTime"], "-"),
            "revealed": changed(trailing + 8, "-"),
            "revealed case": changed(trailing + 8, "True"),
            "scene": changed(trailing + 5, "-"),
            "empty level": changed(trailing + 4, ""),
            "level byte": changed(trailing + 4, "Pris\x7fon"),
            "empty outcome": changed(trailing + 2, ""),
        }
        for name, altered in cases.items():
            with self.subTest(case=name):
                self.assertIsNone(self.live(altered), altered)
        unobserved = self.live(changed(trailing + 4, "-"))
        self.assertEqual(unobserved["encounter"], {"sceneId": 35, "mapRevealed": False})
        spaced = self.live(changed(trailing + 4, "Prison Start"))
        self.assertEqual(spaced["encounter"]["levelId"], "Prison Start")


if __name__ == "__main__":
    unittest.main()
