"""Dead Cells packets on Core's real in-process pump. No game, debugger or launch transport."""

import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from test_deadcells_live import EDITABLE, GameFixture, REQUEST_HEADER, ROOT, live
from core.command_mailbox import (
    CLOSED, DUPLICATE, INSTALL_FAILURE, INSTALL_RESTART_REQUIRED, INSTALL_SUCCESS,
    OK, POISONED, STALE, SUCCESS, UNKNOWN, _Receipt, _bind_library,
)


Exchange = ctypes.CFUNCTYPE(ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t)
MONEY = EDITABLE["money"][0]


class DeadCellsMailboxTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-dc-consumer-")
        cls.addClassCleanup(scratch.cleanup)
        cls.library = Path(scratch.name) / "consumer.so"
        subprocess.run([
            "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC",
            "-dynamiclib" if sys.platform == "darwin" else "-shared",
            "-I", str(ROOT / "Native/CommandMailbox"),
            str(Path(__file__).parent / "fixtures/mailbox_consumer.c"), "-o", str(cls.library),
        ], check=True)

    def setUp(self):
        # Each test owns a fresh consumer lifetime; never clear a poisoned lease.
        image = self.library.with_name(self._testMethodName + ".so")
        shutil.copyfile(self.library, image)
        self.api = _bind_library(image, "Dead Cells fixture")
        self.api.fixtureInstall.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64]
        self.api.fixtureInstall.restype = ctypes.c_int
        self.api.fixtureFrame.argtypes = [Exchange]
        self.api.fixtureFrame.restype = None
        self.game = GameFixture(None)
        self.game.apply_money = True
        self.lose_reply = False
        self.session = live.DeadCellsLiveSession(None, None)
        self.lease = self.new_slot(1)
        self.assertEqual(self.api.fixtureInstall(*self.lease), INSTALL_SUCCESS)

    def new_slot(self, generation):
        slot = ctypes.create_string_buffer(self.api.MGTMailboxSize())
        lease = (slot, 1, generation)
        self.assertEqual(self.api.MGTMailboxInit(slot, len(slot), 1, generation, os.getpid(), os.getpid()), OK)
        return lease

    def frame(self):
        # An exception may not escape a ctypes callback. Fail the frame rather
        # than completing the slot with an undefined result length.
        errors = []

        @Exchange
        def exchange(source, length, output, capacity):
            try:
                result = self.game.exchange(ctypes.string_at(source, length)).encode("ascii")
                self.assertLessEqual(len(result), capacity)
                if self.lose_reply:
                    return 0
                ctypes.memmove(output, result, len(result))
                return len(result)
            except Exception as error:
                errors.append(error)
                return 0

        self.api.fixtureFrame(exchange)
        if errors:
            raise errors[0]

    def publish(self, sequence, operation=0, value=0, *, expected=OK):
        packet = REQUEST_HEADER.pack(sequence, operation, value, self.session.run_id or 0, 0)
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, sequence, packet, len(packet)), expected)
        self.frame()

    def read(self, sequence):
        output = ctypes.create_string_buffer(8192)
        receipt = _Receipt()
        self.assertEqual(self.api.MGTMailboxRead(*self.lease, sequence, ctypes.byref(receipt), output, len(output)), OK)
        self.assertEqual((receipt.generation_hi, receipt.generation_lo, receipt.sequence), (*self.lease[1:], sequence))
        return receipt.outcome, output.raw[:receipt.length]

    def accept(self, sequence, operation=0):
        outcome, raw = self.read(sequence)
        self.assertEqual(outcome, SUCCESS)
        numbers = raw.decode("ascii").split()
        self.assertEqual(int(numbers[0]), sequence)
        try:
            reply = self.session._accept_receipt(numbers, pid=os.getpid(), operation=operation,
                                                 issued_run=self.session.run_id, include_result=False)
        except live.LiveTargetChanged:
            self.assertEqual(self.api.MGTMailboxAck(*self.lease, sequence), OK)
            raise
        self.assertEqual(self.api.MGTMailboxAck(*self.lease, sequence), OK)
        return next(row["value"] for row in reply["rows"] if row["id"] == "money")

    def test_owned_readback_and_stale_run(self):
        self.publish(1)
        before = self.accept(1)
        self.assertEqual(before, 7)
        replacement = self.new_slot(2)
        self.assertEqual(self.api.fixtureInstall(*replacement), INSTALL_FAILURE)
        self.publish(2, MONEY, 173)
        self.publish(2, MONEY, 173, expected=DUPLICATE)
        self.assertEqual(self.accept(2, MONEY), 173)
        self.publish(3)
        self.assertEqual(self.accept(3), 173)
        self.publish(4, MONEY, before)
        self.assertEqual(self.accept(4, MONEY), before)
        self.game.run_id += 1
        self.publish(5, MONEY, 99)
        with self.assertRaises(live.LiveTargetChanged) as stale:
            self.accept(5, MONEY)
        self.assertEqual(stale.exception.code, "stale_run")
        self.assertEqual(self.session.run_id, self.game.run_id)
        self.assertEqual(self.game.money, before)
        self.assertEqual(self.game.operations, [(0, 0), (MONEY, 173), (0, 0), (MONEY, before)])
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.api.fixtureInstall(*replacement), INSTALL_SUCCESS)
        self.publish(6, MONEY, 88, expected=CLOSED)
        stale_packet = REQUEST_HEADER.pack(1, MONEY, 88, self.game.run_id, 0)
        self.assertEqual(self.api.MGTMailboxSubmit(replacement[0], *self.lease[1:], 1,
                                                  stale_packet, len(stale_packet)), STALE)
        self.frame()
        self.assertEqual(self.game.money, before)
        # A clean new lease can use sequence 1 again without resetting game state.
        self.lease = replacement
        self.game.sequence = 0
        self.publish(1)
        self.assertEqual(self.accept(1), before)

    def test_unknown_payload_is_not_acknowledged_or_replayed_via_files(self):
        self.publish(1)
        self.accept(1)
        self.game.receipt_overrides[MONEY] = ("outcome_unknown", "-")
        self.publish(2, MONEY, 173)
        with self.assertRaises(live.AdapterError) as failure:
            self.accept(2, MONEY)
        self.assertEqual(failure.exception.code, "outcome_unknown")
        with patch.object(self.session, "_request", side_effect=AssertionError("fell back to files")):
            with self.assertRaises(live.AdapterError) as retry:
                self.session.change("money", 173)
        self.assertEqual(retry.exception.code, "outcome_unknown")
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.api.fixtureInstall(*self.new_slot(2)), INSTALL_RESTART_REQUIRED)
        self.assertEqual(self.game.operations, [(0, 0), (MONEY, 173)])

    def check_unresolved(self, lost):
        self.publish(1)
        self.accept(1)
        self.lose_reply = lost
        self.publish(2, MONEY, 173)
        # The target acted. Either its receipt was lost or the old producer
        # disappeared before reading it. Neither permits a new lease.
        self.assertEqual(self.game.money, 173)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        replacement = self.new_slot(2)
        self.assertEqual(self.api.fixtureInstall(*replacement), INSTALL_RESTART_REQUIRED)
        self.assertEqual(self.read(2)[0], UNKNOWN if lost else SUCCESS)
        self.assertEqual(self.api.MGTMailboxAck(*self.lease, 2), OK)
        self.assertEqual(self.api.fixtureInstall(*replacement), INSTALL_RESTART_REQUIRED)
        self.publish(3, MONEY, 99, expected=POISONED)
        self.assertEqual(self.game.operations, [(0, 0), (MONEY, 173)])

    def test_unacknowledged_success_cannot_be_retired(self):
        self.check_unresolved(False)

    def test_unknown_completion_cannot_be_retired(self):
        self.check_unresolved(True)


if __name__ == "__main__":
    unittest.main()
