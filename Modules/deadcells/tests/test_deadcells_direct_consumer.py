"""Dead Cells native consumer on stand-in images and a model HashLink runtime.

The production CommandMailbox.c runs on Core's real pump. Only the platform
shims (dyld image lookup, dlsym, the Mach VM slot write) and libhl are
replaced. No game, debugger, Rosetta or listener."""

import ctypes
import itertools
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.command_mailbox import (  # noqa: E402
    ERROR, INSTALL_FAILURE, INSTALL_RESTART_REQUIRED, INSTALL_SUCCESS, OK, POISONED, SUCCESS, UNKNOWN, _Receipt,
    _bind_library,
)
from games.deadcells.runtime import fields  # noqa: E402
from games.deadcells.runtime.fields import EDITABLE, EQUIPMENT_SLOTS, FIELDS, REQUEST_HEADER  # noqa: E402

MONEY = EDITABLE["money"][0]
TOKENS = 2 + len(FIELDS) + 14 + len(EQUIPMENT_SLOTS)
INDEX = {field.name: index for index, field in enumerate(FIELDS)}
NOT_IN_RUN, UNSUPPORTED, MALFORMED, INVALID_VALUE, LAYOUT_MISMATCH, WRITE_UNCONFIRMED = range(6)
# Every other operation the overlay understands; none may run natively yet.
OTHER_OPERATIONS = sorted(
    {operation for operation, _ in EDITABLE.values() if operation != MONEY}
    | {getattr(fields, name) for name in (
        "SPAWN_EQUIPMENT", "DISABLE_EFFECTS", "ADD_MUTATION", "REMOVE_MUTATION", "ADD_AFFIX", "REMOVE_AFFIX",
        "REVEAL_MAP", "ACTIVATE_TELEPORTERS", "SPAWN_ENEMY", "TAKE_EXIT", "CLEAR_ROOM", "ADD_SCROLL",
        "REFILL_FLASKS", "REFRESH_SHOP", "RESTOCK_SHOP", "IMMUNE_MALAISE", "SET_GEAR_LEVEL", "REFORGE_AFFIXES",
        "SET_GEAR_QUALITY", "RESET_MUTATIONS", "GRANT_RUNE", "OUTFIT", "HEAD", "MAKE_LEGENDARY",
        "APPLY_PREFERENCES", "COLLECTOR_COMPLETE", "DISCOVER_BLUEPRINT",
    )}
    | set(fields.SET_AMMO.values())
)


class DeadCellsDirectConsumerTests(unittest.TestCase):
    processes = itertools.count()

    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-dc-direct-")
        cls.addClassCleanup(scratch.cleanup)
        compiler = shutil.which("cc")
        assert compiler, "A C compiler is required to build the Dead Cells consumer fixture"
        cls.library = Path(scratch.name) / "consumer.so"
        # The shipped header's identities for the SDL images, which are not recorded yet.
        cls.shipped_library = Path(scratch.name) / "consumer-shipped.so"
        for library, defines in ((cls.library, []), (cls.shipped_library, ["-DDC_FIXTURE_SHIPPED_IMAGES"])):
            subprocess.run([
                compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC", *defines,
                "-dynamiclib" if sys.platform == "darwin" else "-shared",
                "-I", str(ROOT / "Modules/deadcells/native"), "-I", str(ROOT / "Native/CommandMailbox"),
                str(Path(__file__).parent / "fixtures/direct_consumer.c"), "-o", str(library),
            ], check=True)

    def setUp(self, library=None):
        # Each call starts a fresh process: consumer statics, images and runtime.
        image = self.library.with_name(f"{self._testMethodName}-{next(self.processes)}.so")
        shutil.copyfile(library or self.library, image)
        self.api = _bind_library(image, "Dead Cells fixture")
        api = self.api
        api.fixtureBootstrap.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        api.fixtureReconnect.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_char_p,
                                         ctypes.c_size_t]
        api.fixtureLayout.argtypes = [ctypes.POINTER(ctypes.c_int)]
        api.fixtureLayout.restype = None
        for name in ("fixtureSetup", "fixtureBreak", "fixtureForeignSlot", "fixtureSlotWriteFault",
                     "fixtureIgnoreWrites", "fixtureChangeLayout", "fixtureInRun", "fixtureSetMoney", "fixtureSetRun",
                     "fixtureNewProfile", "fixtureFrame"):
            getattr(api, name).restype = None
        api.fixtureSetup()
        self.diagnostic = ctypes.create_string_buffer(256)
        self.sequence = 0
        self.lease = None

    def tearDown(self):
        self.assertEqual(self.api.fixtureHashLinkErrors(), 0, "the consumer reached a HashLink exception path")

    # -- helpers --

    def bootstrap(self):
        return self.api.fixtureBootstrap(self.diagnostic, len(self.diagnostic))

    def new_slot(self, generation):
        slot = ctypes.create_string_buffer(self.api.MGTMailboxSize())
        self.assertEqual(self.api.MGTMailboxInit(slot, len(slot), 7, generation, os.getpid(), os.getpid()), OK)
        return (slot, 7, generation)

    def connect(self, generation=1):
        lease = self.new_slot(generation)
        status = self.api.fixtureReconnect(*lease, self.diagnostic, len(self.diagnostic))
        if status == INSTALL_SUCCESS:
            self.lease, self.sequence = lease, 0
        return status

    def ready(self):
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertEqual(self.connect(), INSTALL_SUCCESS, self.diagnostic.value)

    def submit(self, operation=0, value=0, run=12, *, payload=b"", sequence=None, header=None):
        self.sequence += 1
        number = self.sequence if sequence is None else sequence
        packet = header if header is not None else REQUEST_HEADER.pack(number, operation, value, run, 0) + payload
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, self.sequence, packet, len(packet)), OK)
        self.api.fixtureFrame(1, 0)
        return self.sequence

    def read(self, sequence, *, acknowledge=True):
        output = ctypes.create_string_buffer(8192)
        receipt = _Receipt()
        self.assertEqual(self.api.MGTMailboxRead(*self.lease, sequence, ctypes.byref(receipt), output, len(output)), OK)
        if acknowledge:
            self.assertEqual(self.api.MGTMailboxAck(*self.lease, sequence), OK)
        return receipt.outcome, receipt.status, output.raw[:receipt.length].decode("ascii")

    def observe(self, operation=0, value=0, run=12):
        sequence = self.submit(operation, value, run)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (SUCCESS, 0), text)
        tokens = text.split(" ")
        self.assertEqual(len(tokens), TOKENS)
        self.assertEqual(int(tokens[0]), sequence)
        return tokens

    def refused(self, refusal, operation=0, value=0, run=12, **packet):
        sequence = self.submit(operation, value, run, **packet)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(refusal)), text)
        self.assertFalse(self.api.fixtureTainted())
        return text

    @staticmethod
    def field(tokens, name):
        return tokens[2 + INDEX[name]]

    # -- tests --

    def test_layout_copies_match_fields_py(self):
        values = (ctypes.c_int * 12)()
        self.api.fixtureLayout(values)
        money = FIELDS[INDEX["money"]]
        self.assertEqual(list(values), [
            REQUEST_HEADER.size, len(FIELDS), INDEX["money"], INDEX["cells"], INDEX["life"], INDEX["maxLife"],
            INDEX["runeProfileGeneration"], 14 + len(EQUIPMENT_SLOTS), 0, MONEY, money.minimum, money.maximum,
        ])

    def test_identity_and_runtime_refusals_change_nothing(self):
        cases = {
            1: "deadcells", 2: "libhl.dylib", 3: "sdl.hdll", 4: "libSDL2-2.0.0.dylib", 5: "hlboot.dat",
            6: "module list", 7: "exactly one loaded libhl.dylib", 8: "exactly one loaded sdl.hdll",
            9: "hl_dyn_seti", 10: "SDL_GL_SwapWindow import", 11: "deadcells", 12: "exactly one HashLink module",
        }
        for what, expected in cases.items():
            with self.subTest(what=what):
                self.setUp()
                self.api.fixtureBreak(what)
                self.assertEqual(self.bootstrap(), INSTALL_FAILURE)
                self.assertIn(expected, self.diagnostic.value.decode())
                self.assertEqual(self.api.fixtureSlotState(), 0)
                self.assertFalse(self.api.fixtureHookInstalled())
                self.assertEqual(self.api.fixtureRoots(), 0)
                self.assertEqual(self.connect(), INSTALL_FAILURE)
                self.api.fixtureFrame(1, 0)
                self.assertEqual(self.api.fixtureSwaps(), 1)

    def test_unrecorded_sdl_identities_refuse_before_any_change(self):
        self.setUp(self.shipped_library)
        self.assertEqual(self.bootstrap(), INSTALL_FAILURE)
        self.assertIn("not recorded yet", self.diagnostic.value.decode())
        self.assertEqual(self.api.fixtureSlotState(), 0)
        self.assertFalse(self.api.fixtureHookInstalled())
        self.assertEqual(self.api.fixtureRoots(), 0)
        self.assertEqual(self.connect(), INSTALL_FAILURE)
        self.api.fixtureFrame(1, 0)
        self.assertEqual(self.api.fixtureSwaps(), 1)

    def test_frame_hook_rebinds_only_the_swap_import_and_calls_libsdl(self):
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertEqual(self.api.fixtureSlotState(), 1)
        self.assertEqual(self.api.fixtureRoots(), 1)
        self.assertTrue(self.api.fixtureRootIsProfileHolder())
        for through_got in (0, 1):
            self.api.fixtureFrame(1, through_got)
        self.api.fixtureFrame(0, 0)  # another thread keeps the original call and never pumps
        self.assertEqual(self.api.fixtureSwaps(), 3)
        self.assertTrue(self.api.fixtureWindowPassed())
        self.assertEqual(self.api.fixtureDelays(), 0)
        # A second bootstrap of the same process finds its own hook.
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertEqual(self.api.fixtureRoots(), 1)

    def test_foreign_or_uncertain_import_pointer_is_not_overwritten(self):
        self.api.fixtureForeignSlot()
        self.assertEqual(self.bootstrap(), INSTALL_RESTART_REQUIRED)
        self.assertIn("already modified", self.diagnostic.value.decode())
        self.assertFalse(self.api.fixtureHookInstalled())
        self.setUp()
        self.api.fixtureSlotWriteFault(1)
        self.assertEqual(self.bootstrap(), INSTALL_FAILURE)
        self.assertEqual(self.api.fixtureSlotState(), 0)
        self.assertFalse(self.api.fixtureTainted())
        self.setUp()
        self.api.fixtureSlotWriteFault(2)
        self.assertEqual(self.bootstrap(), INSTALL_RESTART_REQUIRED)
        self.assertTrue(self.api.fixtureTainted())
        self.assertEqual(self.connect(), INSTALL_RESTART_REQUIRED)

    def test_status_read_reports_run_profile_scene_and_values(self):
        self.ready()
        tokens = self.observe()
        self.assertEqual(int(tokens[1]), 12)
        self.assertEqual([self.field(tokens, name) for name in ("money", "cells", "life", "maxLife")],
                         ["606", "1", "90", "100"])
        self.assertEqual(self.field(tokens, "runeProfileGeneration"), tokens[0])
        trailing = tokens[2 + len(FIELDS):]
        self.assertEqual(trailing[2:6], ["blocked", "-", "PrisonStart", "35"])
        observed = {INDEX[name] for name in ("money", "cells", "life", "maxLife", "runeProfileGeneration")}
        unobserved = [token for index, token in enumerate(tokens[2:2 + len(FIELDS)]) if index not in observed]
        self.assertEqual(set(unobserved) | set(trailing[:2]) | set(trailing[6:]), {"-"})
        # The generation is the sequence that first saw this profile.
        first = tokens[0]
        self.assertEqual(self.field(self.observe(), "runeProfileGeneration"), first)
        self.api.fixtureNewProfile()
        tokens = self.observe()
        self.assertEqual(self.field(tokens, "runeProfileGeneration"), tokens[0])
        self.assertEqual(self.api.fixtureRoots(), 1)

    def test_menu_and_layout_drift_are_definite_refusals(self):
        self.ready()
        self.api.fixtureInRun(0)
        self.assertIn("not in a run", self.refused(NOT_IN_RUN))
        self.refused(NOT_IN_RUN, MONEY, 5)
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.api.fixtureInRun(1)
        self.observe()
        self.api.fixtureChangeLayout(1)
        self.refused(LAYOUT_MISMATCH, MONEY, 5)
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.setUp()
        self.ready()
        self.api.fixtureChangeLayout(2)
        self.refused(LAYOUT_MISMATCH)

    def test_gold_set_reads_back_and_restores(self):
        self.ready()
        before = int(self.field(self.observe(), "money"))
        tokens = self.observe(MONEY, 173)
        self.assertEqual(self.field(tokens, "money"), "173")
        self.assertEqual(tokens[2 + len(FIELDS) + 2:2 + len(FIELDS) + 4], ["blocked", "-"])
        self.assertEqual(self.api.fixtureMoney(), 173)
        self.assertEqual(self.field(self.observe(MONEY, 173), "money"), "173")
        self.assertEqual(self.field(self.observe(MONEY, before), "money"), str(before))
        self.assertEqual(self.api.fixtureMoney(), before)
        for value in (-1, 100_000_000):
            self.refused(INVALID_VALUE, MONEY, value)
        self.assertEqual(self.api.fixtureMoney(), before)
        self.assertFalse(self.api.fixtureTainted())

    def test_action_for_another_run_is_lowered_to_status(self):
        self.ready()
        self.api.fixtureSetRun(13)
        tokens = self.observe(MONEY, 99, run=12)
        self.assertEqual(int(tokens[1]), 13)
        self.assertEqual(self.field(tokens, "money"), "606")
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.assertEqual(self.field(self.observe(MONEY, 99, run=13), "money"), "99")

    def test_every_other_operation_is_refused_as_unsupported(self):
        self.ready()
        for operation in OTHER_OPERATIONS:
            with self.subTest(operation=operation):
                text = self.refused(UNSUPPORTED, operation, 1, payload=b"QuickSword")
                self.assertIn(f"operation {operation} ", text)
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.refused(MALFORMED, header=b"\x01\x00\x00\x00")
        self.refused(MALFORMED, sequence=99)
        self.refused(MALFORMED, payload=b"x")
        self.observe()

    def test_unconfirmed_write_is_unknown_taints_and_is_never_replayed(self):
        self.ready()
        self.api.fixtureIgnoreWrites(1)
        sequence = self.submit(MONEY, 173)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (UNKNOWN, self.api.fixtureRefusal(WRITE_UNCONFIRMED)), text)
        self.assertTrue(self.api.fixtureTainted())
        self.api.fixtureIgnoreWrites(0)
        # The mailbox is poisoned: nothing further is accepted, let alone run.
        packet = REQUEST_HEADER.pack(self.sequence + 1, 0, 0, 12, 0)
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, self.sequence + 1, packet, len(packet)), POISONED)
        self.api.fixtureFrame(1, 0)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(2), INSTALL_RESTART_REQUIRED)
        self.api.fixtureFrame(1, 0)
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.assertEqual(self.api.fixtureSwaps(), 3)

    def test_warm_reconnect_reuses_the_hook_without_a_second_bootstrap(self):
        self.assertEqual(self.connect(), INSTALL_FAILURE)  # no hook yet
        self.ready()
        self.observe(MONEY, 250)
        first = self.lease
        # A live, open producer keeps its lease.
        self.assertEqual(self.connect(2), INSTALL_FAILURE)
        self.lease = first
        self.assertEqual(self.api.MGTMailboxClose(*first), OK)
        self.assertEqual(self.connect(3), INSTALL_SUCCESS, self.diagnostic.value)
        tokens = self.observe()
        self.assertEqual((int(tokens[0]), self.field(tokens, "money")), (1, "250"))
        self.assertEqual(self.api.fixtureSlotState(), 1)
        # An unacknowledged success cannot be retired by a new connection.
        sequence = self.submit(MONEY, 251)
        self.read(sequence, acknowledge=False)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(4), INSTALL_RESTART_REQUIRED)
        self.assertTrue(self.api.fixtureTainted())

    def test_reconnect_refuses_a_changed_hook(self):
        self.ready()
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.api.fixtureForeignSlot()
        self.assertEqual(self.connect(2), INSTALL_RESTART_REQUIRED)
        self.assertIn("hook has changed", self.diagnostic.value.decode())


if __name__ == "__main__":
    unittest.main()
