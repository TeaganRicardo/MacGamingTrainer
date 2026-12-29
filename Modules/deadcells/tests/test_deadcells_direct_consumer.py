"""Dead Cells Route C native consumer on stand-in images and a model HL 1.10 JIT runtime.

The production CommandMailbox.c runs on Core's real pump. Only the platform
shims (dyld image lookup, dlsym, Mach VM slot write, icache observer) and HL
1.10 JIT entry points are modeled. Proves image/symbol fail-closed checks,
+/-2 GiB near-address mmap globals allocation, 33 GC root registrations,
atomic compile + _call_jit_c2hl/_call_jit_hl2c reset/restore, Variant B
12-byte entry patching + icache flush + clean revert/reapply, SwapWindow <->
DirectOverlayABI 8-global bridge <-> Boot.update round-trip, and Hard Rule 2
MGT_MAILBOX_UNKNOWN fencing."""

import ctypes
import errno
import itertools
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Modules/deadcells/tools"), str(Path(__file__).with_name("fixtures"))]

from mailbox_abi import (  # noqa: E402
    ERROR, INSTALL_FAILURE, INSTALL_RESTART_REQUIRED, INSTALL_SUCCESS, OK, POISONED, SUCCESS, UNKNOWN, Receipt,
    bind_library,
)
from overlay_fields import (  # noqa: E402
    DECIMAL_SCALE, EDITABLE, EQUIPMENT_SLOTS, FIELDS, REQUEST_HEADER, REVEAL_MAP,
)

MONEY = EDITABLE["money"][0]
GAME_TIME = EDITABLE["gameTimeS"][0]
STOP_GAME_TIME = EDITABLE["stopGameTime"][0]
INVINCIBLE = EDITABLE["invincible"][0]
INFINITE_GOLD = EDITABLE["infiniteGold"][0]
TOKENS = 2 + len(FIELDS) + 14 + len(EQUIPMENT_SLOTS)
INDEX = {field.name: index for index, field in enumerate(FIELDS)}
TRAILING = ("item", "level", "outcome", "detail", "biome", "scene", "remaining", "total", "revealed", "dlc",
            "mutations", *EQUIPMENT_SLOTS, "shop", "collector", "wardrobe")
TRAIL = {name: index for index, name in enumerate(TRAILING)}
NOT_IN_RUN, MALFORMED, LAYOUT_MISMATCH, EXECUTION_ABORTED, NOT_STARTED, COMPLETED_UNREADABLE = range(6)


class DeadCellsDirectConsumerTests(unittest.TestCase):
    processes = itertools.count()

    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-dc-direct-")
        cls.addClassCleanup(scratch.cleanup)
        compiler = shutil.which("cc")
        assert compiler, "A C compiler is required to build the Dead Cells consumer fixture"
        cls.library = Path(scratch.name) / "consumer.so"
        subprocess.run([
            compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fPIC",
            "-dynamiclib" if sys.platform == "darwin" else "-shared",
            "-I", str(ROOT / "Modules/deadcells/native"), "-I", str(ROOT / "Native/CommandMailbox"),
            str(Path(__file__).parent / "fixtures/direct_consumer.c"), "-o", str(cls.library),
        ], check=True)

    def setUp(self, library=None):
        image = self.library.with_name(f"{self._testMethodName}-{next(self.processes)}.so")
        shutil.copyfile(library or self.library, image)
        self.api = bind_library(image, "Dead Cells fixture")
        api = self.api
        api.fixtureBootstrap.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        api.fixtureReapply.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        api.fixtureReconnect.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_char_p,
                                         ctypes.c_size_t]
        api.fixtureSetLevelId.argtypes = [ctypes.c_char_p]
        for name in ("fixtureSetup", "fixtureBreak", "fixtureForeignSlot", "fixtureSlotWriteFault",
                     "fixtureInRun", "fixtureSetMoney", "fixtureSetRun", "fixtureNewProfile", "fixtureSetLevelId",
                     "fixtureFrame", "fixtureSwapOnly", "fixtureTickBootUpdate", "fixtureSetGameTime",
                     "fixtureSetStopGameTime", "fixtureSetMapRevealed", "fixtureAbortNext", "fixtureBadReceiptNext",
                     "fixtureSkipConsumeNext", "fixtureAgeRequest"):
            getattr(api, name).restype = None
        api.fixtureSetGameTime.argtypes = [ctypes.c_double]
        api.fixtureGameTime.restype = ctypes.c_double
        api.fixtureRunReadyPoll.argtypes = [ctypes.c_uint64]
        api.fixtureReceiptPending.restype = ctypes.c_int
        api.fixtureReceiptIsTerminal.argtypes = [ctypes.c_uint32, ctypes.c_int32, ctypes.c_char_p, ctypes.c_size_t]
        api.fixtureReceiptIsTerminal.restype = ctypes.c_int
        api.fixtureSetup()
        self.diagnostic = ctypes.create_string_buffer(256)
        self.sequence = 0
        self.lease = None

    def tearDown(self):
        self.assertEqual(self.api.fixtureHashLinkErrors(), 0, "the consumer hit a HashLink/ABI error")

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

    def wake_socket(self):
        tx, rx = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        tx.setblocking(False)
        rx.setblocking(False)
        self.addCleanup(tx.close)
        self.addCleanup(rx.close)
        self.api.fixtureSetWakeSocket(tx.fileno())
        self.addCleanup(self.api.fixtureSetWakeSocket, -1)
        return tx, rx

    def ready(self):
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertEqual(self.connect(), INSTALL_SUCCESS, self.diagnostic.value)

    def submit(self, operation=0, value=0, run=12, *, payload=b"", sequence=None, header=None, frame=True):
        self.sequence += 1
        number = self.sequence if sequence is None else sequence
        packet = header if header is not None else REQUEST_HEADER.pack(number, operation, value, run, 0) + payload
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, self.sequence, packet, len(packet)), OK)
        if frame:
            self.api.fixtureFrame(1, 0)
        return self.sequence

    def read(self, sequence, *, acknowledge=True):
        output = ctypes.create_string_buffer(8192)
        receipt = Receipt()
        self.assertEqual(self.api.MGTMailboxRead(*self.lease, sequence, ctypes.byref(receipt), output, len(output)), OK)
        if acknowledge:
            self.assertEqual(self.api.MGTMailboxAck(*self.lease, sequence), OK)
        return receipt.outcome, receipt.status, output.raw[:receipt.length].decode("ascii")

    def observe(self, operation=0, value=0, run=12, *, payload=b""):
        sequence = self.submit(operation, value, run, payload=payload)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (SUCCESS, 0), text)
        tokens = text.split("\x1f")
        self.assertEqual(len(tokens), TOKENS)
        self.assertEqual(int(tokens[0]), sequence)
        return tokens

    def refused(self, refusal, operation=0, value=0, run=12, **packet):
        sequence = self.submit(operation, value, run, **packet)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(refusal)), text)
        self.assertFalse(self.api.fixtureTainted())
        return text

    def refused_while_loading(self):
        """A status read on a loading screen, which presents frames without running Boot.update."""
        sequence = self.submit(frame=False)
        self.api.fixtureSwapOnly(1, 0)
        self.api.fixtureAgeRequest(2000)
        self.api.fixtureSwapOnly(1, 0)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(NOT_STARTED)), text)

    def ticked_frame(self, now):
        """Boot.update ticks once, then the readiness probe sees the frame presented at `now`."""
        self.api.fixtureTickBootUpdate()
        self.api.fixtureRunReadyPoll(now)

    @staticmethod
    def wakes(rx):
        received = []
        while True:
            try:
                received += rx.recv(1)
            except BlockingIOError:
                return received

    @staticmethod
    def field(tokens, name):
        return tokens[2 + INDEX[name]]

    @staticmethod
    def trailing(tokens, name):
        return tokens[2 + len(FIELDS) + TRAIL[name]]

    # -- tests --

    def test_identity_layout_parity_and_jit_failures_mutate_nothing(self):
        cases = {
            1: "deadcells",
            2: "libhl.dylib",
            3: "sdl.hdll",
            4: "libSDL2-2.0.0.dylib",
            5: "hlboot.dat",
            6: "_cur_modules",
            7: "exactly one loaded libhl.dylib",
            8: "exactly one loaded sdl.hdll",
            9: "hl_jit_code",
            10: "SDL_GL_SwapWindow import",
            11: "deadcells",
            12: "exactly one HashLink module",
            13: "hl_flush_proto",
            14: "_call_jit_c2hl",
            15: "_call_jit_hl2c",
            16: "_modules_count",
            17: "hl_code_read",
            18: "hl_jit_patch_method",
            19: "hl_type_size",
            20: "+/-2 GiB",
            21: "parse failure",
            22: "header counts",
            23: "enum construct arity",
            24: "stock global type",
            25: "bridge global ABI",
            26: "signature",
            27: "Boot.update",
            28: "hl_jit_function",
            29: "hl_jit_code",
            30: "hl_code_free",
            31: "hl_free",
            32: "hl_get_thread",
            33: "hl_throw",
            34: "HashLink exception",
        }
        for what, expected in cases.items():
            with self.subTest(what=what):
                self.setUp()
                self.api.fixtureBreak(what)
                self.assertEqual(self.bootstrap(), INSTALL_FAILURE)
                self.assertIn(expected, self.diagnostic.value.decode())
                self.assertEqual(self.api.fixtureSlotState(), 0)
                self.assertFalse(self.api.fixtureHookInstalled())
                self.assertFalse(self.api.fixtureOverlayPatched())
                self.assertEqual(self.api.fixtureRoots(), 0)
                self.assertEqual(self.api.fixtureIcacheFlushes(), 0)
                self.assertTrue(self.api.fixtureAllProloguesStock())
                self.assertTrue(self.api.fixtureTrampolinesRestored())
                self.assertTrue(self.api.fixtureCompareFunRestored())
                self.assertEqual(self.connect(), INSTALL_FAILURE)
                self.api.fixtureSwapOnly(1, 0)
                self.assertEqual(self.api.fixtureSwaps(), 1)

    def test_atomic_compile_near_globals_roots_variant_b_patch_and_clean_revert(self):
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertEqual(self.api.fixtureSlotState(), 1)
        self.assertTrue(self.api.fixtureOverlayPatched())
        self.assertEqual(self.api.fixturePatchedCount(), 60)
        self.assertEqual(self.api.fixtureJitCompiled(), 60)
        self.assertTrue(self.api.fixtureJitSawNullC2hl())
        self.assertTrue(self.api.fixtureTrampolinesRestored())
        self.assertTrue(self.api.fixtureCompareFunRestored())
        self.assertEqual(self.api.fixtureCompareFunSubstituted(), 60)
        self.assertEqual(self.api.fixtureJitFreeCalls(), 1)
        self.assertTrue(self.api.fixtureGlobalsWithin2GiB())
        self.assertEqual(self.api.fixtureRoots(), 33)
        self.assertEqual(self.api.fixtureIcacheFlushes(), 60)
        self.assertGreater(self.api.fixtureProtoFlushes(), 0)
        self.assertTrue(self.api.fixtureAllProloguesPatched())

        # SwapWindow hook runs on main thread and forwards non-main threads safely.
        for through_got in (0, 1):
            self.api.fixtureSwapOnly(1, through_got)
        self.api.fixtureSwapOnly(0, 0)
        self.assertEqual(self.api.fixtureSwaps(), 3)
        self.assertTrue(self.api.fixtureWindowPassed())
        self.assertEqual(self.api.fixtureDelays(), 0)

        # Clean 12-byte revert restores exact stock prologues + icache flush + proto flush.
        flushes_before = self.api.fixtureIcacheFlushes()
        reverted = self.api.fixtureRevert()
        self.assertEqual(reverted, 60)
        self.assertFalse(self.api.fixtureOverlayPatched())
        self.assertTrue(self.api.fixtureAllProloguesStock())
        self.assertEqual(self.api.fixtureIcacheFlushes(), flushes_before + 60)

        # Second bootstrap or reapply cleanly re-commits the compiled overlay.
        self.assertEqual(self.bootstrap(), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertTrue(self.api.fixtureOverlayPatched())
        self.assertTrue(self.api.fixtureAllProloguesPatched())
        self.assertEqual(self.api.fixtureRoots(), 33)

    def test_slot_write_fault_reverts_overlay_cleanly(self):
        self.api.fixtureForeignSlot()
        self.assertEqual(self.bootstrap(), INSTALL_RESTART_REQUIRED)
        self.assertIn("already modified", self.diagnostic.value.decode())
        self.assertFalse(self.api.fixtureHookInstalled())
        self.assertTrue(self.api.fixtureAllProloguesStock())
        self.assertEqual(self.api.fixtureRoots(), 0)

        self.setUp()
        self.api.fixtureSlotWriteFault(1)
        self.assertEqual(self.bootstrap(), INSTALL_RESTART_REQUIRED)
        self.assertEqual(self.api.fixtureSlotState(), 0)
        self.assertFalse(self.api.fixtureOverlayPatched())
        self.assertTrue(self.api.fixtureAllProloguesStock())
        self.assertTrue(self.api.fixtureTainted())

        self.setUp()
        self.api.fixtureSlotWriteFault(2)
        self.assertEqual(self.bootstrap(), INSTALL_RESTART_REQUIRED)
        self.assertTrue(self.api.fixtureTainted())
        self.assertFalse(self.api.fixtureOverlayPatched())
        self.assertTrue(self.api.fixtureAllProloguesStock())
        self.assertEqual(self.connect(), INSTALL_RESTART_REQUIRED)

    def test_thin_bridge_dispatches_status_writes_toggles_and_actions_uniformly(self):
        self.ready()
        tokens = self.observe()
        self.assertEqual(int(tokens[1]), 12)
        self.assertEqual(self.field(tokens, "money"), "606")
        self.assertEqual(self.field(tokens, "invincible"), "false")
        self.assertEqual(self.field(tokens, "infiniteGold"), "false")
        self.assertEqual(self.trailing(tokens, "biome"), "PrisonStart")
        self.assertEqual(self.trailing(tokens, "scene"), "35")
        self.assertEqual(self.trailing(tokens, "revealed"), "false")
        self.assertEqual(self.api.fixtureFrameCount(), 1)

        # Gold write, gameTimeS, stopGameTime, R-toggles, and action with payload
        # all traverse the thin 8-global bridge without C-side field whitelisting.
        tokens = self.observe(MONEY, 54321)
        self.assertEqual(self.field(tokens, "money"), "54321")
        self.assertEqual(self.api.fixtureMoney(), 54321)

        tokens = self.observe(GAME_TIME, 12345)
        self.assertEqual(float(self.field(tokens, "gameTimeS")), 123.45)

        tokens = self.observe(STOP_GAME_TIME, 1)
        self.assertEqual(self.field(tokens, "stopGameTime"), "true")

        tokens = self.observe(INVINCIBLE, 1)
        self.assertEqual(self.field(tokens, "invincible"), "true")
        self.assertEqual(self.api.fixtureInvincible(), 1)

        tokens = self.observe(INFINITE_GOLD, 1)
        self.assertEqual(self.field(tokens, "infiniteGold"), "true")
        self.assertEqual(self.api.fixtureInfiniteGold(), 1)

        tokens = self.observe(REVEAL_MAP, 0, payload=b"extra-payload")
        self.assertEqual(self.trailing(tokens, "outcome"), "ok")
        self.assertEqual(self.trailing(tokens, "revealed"), "true")

    def test_waiting_and_malformed_requests_are_definite_refusals(self):
        self.ready()
        self.api.fixtureInRun(0)
        self.assertIn("not in a run", self.refused(NOT_IN_RUN))
        self.refused(NOT_IN_RUN, MONEY, 999)
        self.assertEqual(self.api.fixtureMoney(), 606)
        self.api.fixtureInRun(1)
        self.refused(MALFORMED, header=b"\x01\x00\x00\x00")
        self.refused(MALFORMED, sequence=99)
        self.assertEqual(self.field(self.observe(), "money"), "606")

        # Reverted overlay refuses cleanly with DC_LAYOUT_MISMATCH without tainting.
        self.assertEqual(self.api.fixtureRevert(), 60)
        self.refused(LAYOUT_MISMATCH)
        self.assertEqual(self.api.fixtureReapply(self.diagnostic, len(self.diagnostic)), INSTALL_SUCCESS)
        self.assertEqual(self.field(self.observe(), "money"), "606")

    def test_runtime_ready_probe_is_armed_by_waiting_and_checks_at_most_twice_per_second(self):
        self.ready()
        api = self.api
        _, rx = self.wake_socket()
        api.fixtureRunReadyState(3)
        api.fixtureRunReadyClockReset()
        self.ticked_frame(1_000_000_000)
        self.assertEqual(api.fixtureRunReadyArmed(), 0, "never arm before a waiting receipt")
        with self.assertRaises(BlockingIOError):
            rx.recv(1)

        api.fixtureInRun(0)
        api.fixtureRunReadyState(0)
        self.refused(NOT_IN_RUN)
        self.assertEqual(rx.recv(1), b"\x01", "receipt completion has its own wake byte")
        self.assertEqual(api.fixtureRunReadyArmed(), 1)
        api.fixtureRunReadyClockReset()
        self.ticked_frame(1_000_000_000)  # class global is still NULL
        api.fixtureRunReadyState(3)
        for now in (1_000_000_000, 900_000_000, 1_499_999_999):
            self.ticked_frame(now)
            self.assertEqual(api.fixtureRunReadyArmed(), 1, "unsuccessful probes must also consume cooldown")
        self.ticked_frame(1_500_000_000)
        self.assertEqual(api.fixtureRunReadyArmed(), 0, "ready after cooldown emits one hint and disarms")
        self.assertEqual(rx.recv(1), b"\x02", "ready hint is not a command receipt")
        self.ticked_frame(2_000_000_000)
        with self.assertRaises(BlockingIOError):
            rx.recv(1)
        self.assertEqual(api.fixtureInFlight(), 0, "readiness must not post a mailbox command")
        self.assertEqual(api.fixtureMoney(), 606)

    def test_runtime_ready_retries_full_wake_socket_without_posting_commands(self):
        self.ready()
        api = self.api
        tx, rx = self.wake_socket()
        api.fixtureInRun(0)
        api.fixtureRunReadyState(0)
        self.refused(NOT_IN_RUN)
        self.assertEqual(rx.recv(1), b"\x01")
        # Saturate the real datagram socket, not a stubbed signal function.
        for _ in range(100_000):
            try:
                tx.send(b"x")
            except OSError as failure:
                if failure.errno not in (errno.EAGAIN, errno.EWOULDBLOCK, errno.ENOBUFS):
                    raise
                break
        else:
            self.fail("fixture could not fill the wake socket")
        api.fixtureRunReadyState(3)
        api.fixtureRunReadyClockReset()
        self.ticked_frame(1_000_000_000)
        self.assertEqual(api.fixtureRunReadyArmed(), 1, "failed datagram must retain readiness hint")
        while True:
            try:
                self.assertEqual(rx.recv(1), b"x", "full queue must not silently enqueue ready")
            except BlockingIOError:
                break
        self.ticked_frame(1_499_999_999)
        self.assertEqual(api.fixtureRunReadyArmed(), 1)
        with self.assertRaises(BlockingIOError):
            rx.recv(1)
        self.ticked_frame(1_500_000_000)
        self.assertEqual(rx.recv(1), b"\x02")
        self.assertEqual(api.fixtureRunReadyArmed(), 0)
        self.assertEqual(api.fixtureInFlight(), 0)
        self.assertEqual(api.fixtureMoney(), 606)

    def test_runtime_ready_requires_both_game_and_hero_and_stops_after_revert(self):
        self.ready()
        api = self.api
        api.fixtureInRun(0)
        api.fixtureRunReadyState(0)
        self.refused(NOT_IN_RUN)
        api.fixtureRunReadyClockReset()
        for state in (0, 1, 2):
            api.fixtureRunReadyState(state)
            self.ticked_frame(1_000_000_000 + state * 500_000_000)
            self.assertEqual(api.fixtureRunReadyArmed(), 1, "partial runtime is not ready")
        self.assertEqual(api.fixtureRevert(), 60)
        api.fixtureRunReadyState(3)
        self.ticked_frame(2_500_000_000)
        self.assertEqual(api.fixtureRunReadyArmed(), 0, "revert retires the waiting hint")

    def test_runtime_ready_is_armed_by_a_read_refused_on_a_loading_screen(self):
        self.ready()
        _, rx = self.wake_socket()
        self.api.fixtureRunReadyState(0)
        self.refused_while_loading()
        self.assertEqual(self.wakes(rx), [1])
        self.assertEqual(self.api.fixtureRunReadyArmed(), 1)
        self.api.fixtureRunReadyState(3)
        for _ in range(5):  # the real SwapWindow hook, each present followed by a tick
            self.api.fixtureFrame(1, 0)
        self.assertEqual(self.wakes(rx), [2], "a ready run after loading sends exactly one hint")
        self.assertEqual(self.api.fixtureRunReadyArmed(), 0)

    def test_runtime_ready_waits_for_boot_update_to_tick_again_after_loading(self):
        self.ready()
        api = self.api
        _, rx = self.wake_socket()
        api.fixtureInRun(0)
        api.fixtureRunReadyState(0)
        self.refused(NOT_IN_RUN)
        self.assertEqual(self.wakes(rx), [1])
        api.fixtureRunReadyClockReset()
        # The title screen ticks. Loading then starts between two probes with
        # the hero already set, and presents frames without Boot.update.
        for now in range(1_000_000_000, 1_800_000_000, 100_000_000):
            self.ticked_frame(now)
        api.fixtureRunReadyState(3)
        for now in range(1_800_000_000, 60_000_000_000, 100_000_000):
            api.fixtureRunReadyPoll(now)
        self.assertEqual(self.wakes(rx), [], "a read during loading would only be refused again")
        self.assertEqual(api.fixtureRunReadyArmed(), 1)
        self.ticked_frame(60_000_000_000)
        self.assertEqual(self.wakes(rx), [2], "loading frames must not consume cooldown")

    def test_runtime_ready_rearms_when_the_hinted_read_is_refused_by_loading(self):
        self.ready()
        api = self.api
        _, rx = self.wake_socket()
        api.fixtureInRun(0)
        api.fixtureRunReadyState(3)
        self.refused(NOT_IN_RUN)
        self.ticked_frame(1_000_000_000)
        self.assertEqual(self.wakes(rx), [1, 2])
        self.assertEqual(api.fixtureRunReadyArmed(), 0)
        self.refused_while_loading()
        self.assertEqual(api.fixtureRunReadyArmed(), 1)
        api.fixtureRunReadyPoll(2_000_000_000)
        self.assertEqual(self.wakes(rx), [1])
        self.ticked_frame(3_000_000_000)
        self.assertEqual(self.wakes(rx), [2])
        self.assertEqual(api.fixtureRunReadyArmed(), 0)

    def test_runtime_ready_cooldown_bounds_hints_while_boot_update_keeps_waiting(self):
        self.ready()
        _, rx = self.wake_socket()
        # ME and hero are set, but _level, map or profile data are not yet.
        self.api.fixtureInRun(0)
        self.api.fixtureRunReadyState(3)
        self.refused(NOT_IN_RUN)
        hints = []
        for now in range(1_000_000_000, 3_000_000_000, 100_000_000):
            self.ticked_frame(now)
            received = self.wakes(rx).count(2)
            hints += [now] * received
            if received:
                self.refused(NOT_IN_RUN)  # the Host answers each hint with one read
        self.assertEqual(hints, [1_000_000_000, 1_500_000_000, 2_000_000_000, 2_500_000_000])

    def test_hard_rule_2_fences_unknown_when_started_advances_without_receipt(self):
        self.ready()
        self.api.fixtureAbortNext(1)
        sequence = self.submit(MONEY, 9999)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (UNKNOWN, self.api.fixtureRefusal(EXECUTION_ABORTED)), text)
        self.assertIn("aborted", text)
        self.assertTrue(self.api.fixtureTainted())
        executions = self.api.fixtureBootExecutions()

        # Subsequent Boot.update ticks MUST NOT replay the aborted command.
        self.api.fixtureTickBootUpdate()
        self.api.fixtureTickBootUpdate()
        self.assertEqual(self.api.fixtureBootExecutions(), executions)

        # Mailbox is poisoned and reconnect requires restart.
        packet = REQUEST_HEADER.pack(self.sequence + 1, 0, 0, 12, 0)
        self.assertEqual(self.api.MGTMailboxSubmit(*self.lease, self.sequence + 1, packet, len(packet)), POISONED)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(2), INSTALL_RESTART_REQUIRED)

    def test_completed_unreadable_mutation_preserves_transport_without_replay(self):
        self.ready()
        self.api.fixtureBadReceiptNext(1)
        sequence = self.submit(MONEY, 777)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(COMPLETED_UNREADABLE)), text)
        self.assertFalse(self.api.fixtureTainted())
        executions = self.api.fixtureBootExecutions()
        self.api.fixtureTickBootUpdate()
        self.assertEqual(self.api.fixtureBootExecutions(), executions)
        self.assertEqual(self.api.fixtureMoney(), 777)
        self.assertEqual(self.field(self.observe(), "money"), "777")

    def test_completion_without_matching_start_remains_poisoned(self):
        self.ready()
        self.api.fixtureBadReceiptNext(2)
        sequence = self.submit(MONEY, 777)
        self.assertEqual(self.read(sequence)[:2], (UNKNOWN, self.api.fixtureRefusal(EXECUTION_ABORTED)))
        self.assertTrue(self.api.fixtureTainted())

    def test_completed_unreadable_status_preserves_transport(self):
        self.ready()
        self.api.fixtureBadReceiptNext(1)
        sequence = self.submit()
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(COMPLETED_UNREADABLE)), text)
        self.assertFalse(self.api.fixtureTainted())
        self.assertEqual(self.field(self.observe(), "money"), "606")

    def test_request_that_boot_update_never_started_is_refused_and_never_runs_late(self):
        self.ready()
        # A loading screen presents frames without running Boot.update.
        sequence = self.submit(MONEY, 777, frame=False)
        self.api.fixtureSwapOnly(1, 0)
        self.api.fixtureAgeRequest(1500)
        self.api.fixtureSwapOnly(1, 0)
        self.assertTrue(self.api.fixtureInFlight(), "a short pause already refused the request")
        self.api.fixtureAgeRequest(500)
        self.api.fixtureSwapOnly(1, 0)
        outcome, status, text = self.read(sequence)
        self.assertEqual((outcome, status), (ERROR, self.api.fixtureRefusal(NOT_STARTED)), text)
        # Boot.update ticks but never reaches the request.
        self.api.fixtureSkipConsumeNext(1)
        self.refused(NOT_STARTED, MONEY, 778)
        # Neither request runs once Boot.update ticks again, and the lease stays usable.
        self.assertFalse(self.api.fixtureTainted())
        self.api.fixtureTickBootUpdate()
        self.assertEqual((self.api.fixtureMoney(), self.api.fixtureBootExecutions()), (606, 0))
        self.assertEqual(self.field(self.observe(), "money"), "606")

        # An unread refusal does not stop the next worker from connecting.
        self.api.fixtureSkipConsumeNext(1)
        self.submit()
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(2), INSTALL_SUCCESS, self.diagnostic.value)

    def test_warm_reconnect_reuses_hook_reapplies_after_revert_and_keeps_monotonic_bridge_seq(self):
        self.assertEqual(self.connect(), INSTALL_FAILURE)
        self.ready()
        first_tokens = self.observe(MONEY, 250)
        first_generation = int(self.field(first_tokens, "runeProfileGeneration"))
        first = self.lease
        self.assertEqual(self.connect(2), INSTALL_FAILURE)  # live lease still open
        self.lease = first
        self.assertEqual(self.api.fixtureRevert(), 60)
        self.assertEqual(self.api.MGTMailboxClose(*first), OK)

        # Warm reconnect automatically re-commits the already-compiled overlay.
        self.assertEqual(self.connect(3), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertTrue(self.api.fixtureOverlayPatched())
        self.assertTrue(self.api.fixtureAllProloguesPatched())
        self.api.fixtureNewProfile()
        tokens = self.observe()
        self.assertEqual((int(tokens[0]), self.field(tokens, "money")), (1, "250"))
        self.assertGreater(int(self.field(tokens, "runeProfileGeneration")), first_generation)

        # Unacknowledged definite success is retained on warm reconnect without
        # reapplying a reverted overlay while receipt_pending is set.
        sequence = self.submit(MONEY, 251)
        self.read(sequence, acknowledge=False)
        self.assertEqual(self.api.fixtureRevert(), 60)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(4), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertTrue(self.api.fixtureReceiptPending())
        self.assertFalse(self.api.fixtureTainted())
        self.assertFalse(self.api.fixtureOverlayPatched())

    def test_terminal_status_can_be_observed_again_after_lost_ack(self):
        self.ready()
        self.assertEqual(self.read(self.submit(run=0), acknowledge=False)[:2], (SUCCESS, 0))
        self.assertEqual(self.connect(2), INSTALL_FAILURE)  # live producer
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(3), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertFalse(self.api.fixtureReceiptPending())
        self.assertEqual(self.read(self.submit(run=0))[:2], (SUCCESS, 0))

        self.read(self.submit(MONEY, 317), acknowledge=False)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(4), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertTrue(self.api.fixtureReceiptPending())

    def test_dead_status_producer_between_terminal_tick_and_poll(self):
        self.ready()
        self.submit(run=0, frame=False)
        self.api.fixtureSwapOnly(1, 0)
        self.assertTrue(self.api.fixtureInFlight())
        self.api.fixtureTickBootUpdate()
        self.assertEqual(self.api.MGTMailboxPoison(*self.lease), OK)
        self.api.fixtureSwapOnly(1, 0)
        self.assertFalse(self.api.fixtureTainted())
        self.assertEqual(self.connect(2), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertFalse(self.api.fixtureReceiptPending())
        self.assertEqual(self.read(self.submit(run=0))[:2], (SUCCESS, 0))

    def test_poison_without_a_terminal_status_tick_stays_fenced(self):
        self.ready()
        self.submit(run=0, frame=False)
        self.api.fixtureSwapOnly(1, 0)
        self.assertEqual(self.api.MGTMailboxPoison(*self.lease), OK)
        self.api.fixtureSwapOnly(1, 0)
        self.assertTrue(self.api.fixtureTainted())
        self.assertEqual(self.connect(2), INSTALL_RESTART_REQUIRED)

    def test_noncanonical_status_is_not_discarded(self):
        self.ready()
        self.read(self.submit(run=12), acknowledge=False)
        self.assertEqual(self.api.MGTMailboxClose(*self.lease), OK)
        self.assertEqual(self.connect(2), INSTALL_SUCCESS, self.diagnostic.value)
        self.assertTrue(self.api.fixtureReceiptPending())

    def test_retained_receipt_structural_completion_is_not_business_proof(self):
        good = b"1 2 3 4"
        terminal = self.api.fixtureReceiptIsTerminal
        self.assertEqual(terminal(SUCCESS, 0, good, len(good)), 1)
        self.assertEqual(terminal(ERROR, -1107, good, len(good)), 1)
        self.assertEqual(terminal(ERROR, 0, good, len(good)), 0)
        self.assertEqual(terminal(SUCCESS, 1, good, len(good)), 0)
        self.assertEqual(terminal(UNKNOWN, -1105, good, len(good)), 0)
        self.assertEqual(terminal(SUCCESS, 0, b"", 0), 0)
        # Valid text is transport data, not successful mutation proof.
        uncertain = b"status outcome_unknown here"
        self.assertEqual(terminal(SUCCESS, 0, uncertain, len(uncertain)), 1)
        bad = b"\xff\xfe invalid utf8"
        self.assertEqual(terminal(SUCCESS, 0, bad, len(bad)), 0)


if __name__ == "__main__":
    unittest.main()
