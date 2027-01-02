# mgt-test: macos
"""Actual Swift pack channel + a disposable AF_UNIX mailbox peer; no game code."""
from __future__ import annotations

import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import contextmanager

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from build_support_fixture import compile_build_tool  # noqa: E402


def build(base: Path) -> tuple[Path, Path, Path]:
    fixture = MODULE / "tests/fixtures"
    lib, host = base / "peer.dylib", base / "peer"
    clang = subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    minimum = json.loads((ROOT / "app.json").read_text())["minimumMacOS"]
    flags = [clang, "-isysroot", sdk, "-arch", "arm64", f"-mmacosx-version-min={minimum}",
             "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2"]
    subprocess.run([*flags, "-dynamiclib", f"-I{ROOT / 'Native/CommandMailbox'}",
                    fixture / "ReceiptPeer.c", "-o", lib], check=True, timeout=60)
    subprocess.run([*flags, fixture / "ReceiptPeerHost.c", "-o", host], check=True, timeout=60)

    # The Worker uses the actual pack's session/value types, actual
    # CommandMailbox and RuntimeRecoveryJournal, and actual receipt channel.
    # Its other module paths are deliberately absent.
    source = base / "module"
    source.mkdir()
    spec = json.loads((MODULE / "module.json").read_text())
    spec.pop("nativeLibraries")
    for key in ("sidebarIconResource", "workbench"):
        spec["hostCapabilities"].pop(key)
    # Not a UI-declaration test: omit the workbench and icon from this owned peer.
    spec["appResources"] = [f for f in spec["appResources"]
                            if f["destination"] not in {"SidebarIcon.icns", "workbench.json"}]
    (source / "module.json").write_text(json.dumps(spec))
    (source / spec["supportedBuild"]["referenceDirectory"]).mkdir(parents=True)
    for relative in ["commands.json", spec["buildRequirements"]["entitlements"], spec["supportedBuild"]["nativeUUIDHeader"],
                     *(item["source"] for item in spec["appResources"])]:
        dest = source / relative
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(MODULE / relative, dest)
    worker = source / "worker"
    worker.mkdir()
    shutil.copyfile(MODULE / "worker/LiesOfPSession.swift", worker / "LiesOfPSession.swift")
    # Compile the entire production transport too, so its wiring cannot drift
    # from the channel exercised below. ReceiptFixture never instantiates the
    # game's installation and cannot launch or discover the game.
    shutil.copytree(MODULE / "worker/Transport", worker / "Transport")
    shutil.copyfile(fixture / "ReceiptFixture.swift", worker / "ReceiptFixture.swift")
    tool = compile_build_tool(base / "mgt-build-tool")
    pack = base / "pack"
    subprocess.run([tool, "build-pack", "--module-dir", source, "--output", pack,
                    "--compiler", ROOT / "tests/fixtures/fixture-swiftc"], cwd=ROOT, check=True, timeout=240)
    subprocess.run([tool, "verify-pack", pack], cwd=ROOT, check=True, timeout=60)
    return pack, lib, host


@contextmanager
def owned_peer(host: Path, lib: Path, home: Path, journal: Path, trace: Path, mode: str):
    # The child binds its final PID-scoped name and acknowledges readiness
    # after listen succeeds. Observing the path alone races socket creation.
    env = dict(os.environ, MGT_LOP_QA_TRACE=str(trace), MGT_LOP_QA_JOURNAL=str(journal),
               MGT_LOP_QA_MODE=mode)
    peer = subprocess.Popen([host, lib, home], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    path = home / f"mgt-r-lopqa-{peer.pid}.sock"
    try:
        assert peer.stdout is not None
        ready, _, _ = select.select([peer.stdout], [], [], 5)
        assert ready and peer.stdout.readline() == b"READY\n" and path.is_socket(), (mode, peer.poll())
        yield peer.pid
        assert peer.poll() is None, (mode, peer.returncode)
    finally:
        if peer.poll() is None:
            peer.terminate()
        try:
            _, err = peer.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            peer.kill()
            _, err = peer.communicate(timeout=3)
        if err:
            print(err.decode(errors="replace"), file=sys.stderr)
        path.unlink(missing_ok=True)


class ReceiptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(dir="/tmp", prefix="lopqa-")
        cls.addClassCleanup(tmp.cleanup)
        cls.base = Path(tmp.name).resolve()
        cls.pack, cls.lib, cls.host = build(cls.base)

    def invoke(self, work: Path, journal: Path, pid: int, birth: str | None, mode: str, **extra):
        home = work / "home"
        home.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="ipc-", dir=work) as temp:
            session = Path(temp)
            (session / "session.json").write_text(json.dumps(
                {"version": 1, "inlineBytes": 4096, "hostPID": os.getpid()}))
            env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                       MGT_JSONL_SESSION_V1=str(session), MGT_MAILBOX_RENDEZVOUS_DIR=str(work))
            request = dict(id=mode, command="diagnostics",
                           params=dict(pid=pid, birth=birth, mode=mode, journal=str(journal), helper=str(self.lib), **extra))
            result = subprocess.run([self.pack / "worker/lies_of_p-worker", self.pack / "pack.json",
                                     "--game", "lies_of_p"],
                                    input=json.dumps(request) + "\n", env=env, capture_output=True,
                                    text=True, check=True, timeout=8)
            response, = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertTrue(response["ok"], (mode, response, result.stderr))
            return response["result"]

    def test_descriptor_cache_and_exact_wire_bounds(self):
        work = self.base / "cache"
        work.mkdir(mode=0o700)
        # Apple Silicon's linked fixture executable has an ad-hoc code
        # signature; never read or modify the user's installed game binary.
        subprocess.run(["codesign", "--verify", "--strict", self.host], check=True,
                       capture_output=True, timeout=10)
        result = self.invoke(work, work / "unused-journal.json", os.getpid(), None,
                             "verify-cache-and-wire", image=str(self.host))
        self.assertEqual(result, {"cache": True, "wire": True})
        self.assertFalse((work / "unused-journal.json").exists())

    def test_bootstrap_admission_and_one_shot_reservation(self):
        work = self.base / "bootstrap"
        work.mkdir(mode=0o700)
        journal = work / "journal.json"
        result = self.invoke(work, journal, os.getpid(), "birth-fixture", "bootstrap-admission")
        self.assertEqual(result, {"admission": True, "reservation": True})
        self.assertTrue(journal.exists())  # only malformed release remains unknown

    def test_drop_flight_critical_rate_receipts_and_lifetime(self):
        applied = ["read", "reserved", "options-both"]
        cases = [
            ("options-confirmed", {"confirmed": True},
             applied + ["read", "reserved", "options-zero", "reserved", "options-native",
                        "reserved", "options-drop", "reserved", "options-off", "read"], False),
            ("options-menu", {"confirmed": True}, ["read", "reserved", "dormant", "read"], False),
            ("options-not-ready", {"notReady": True}, ["read", "reserved", "not-ready", "read"], False),
            ("options-retired", {"confirmed": True}, applied + ["read"], False),
            ("options-close", {"confirmed": True}, applied, False),
        ]
        for fault in ("lost", "missing", "wrong-rate", "wrong-flight", "wrong-drop", "out-of-range", "no-capability"):
            result = {"unknown": True} if fault == "lost" else {"unconfirmed": True}
            cases.append(("options-" + fault, result, applied + (["read"] if fault == "wrong-rate" else []), True))
        for mode, result, trace_rows, pending in cases:
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), trace_rows)
                    self.assertEqual(journal.exists(), pending)
                    if pending:
                        saved = journal.read_bytes()
                        # Only a physically unknown route is fenced. An
                        # authenticated terminal row persists without blocking
                        # a fresh observation in the same process.
                        physical = mode == "options-lost"
                        retry = "options-same-lifetime" if physical else "completed-same-lifetime"
                        self.assertEqual(self.invoke(work, journal, pid, "birth-A", retry),
                                         {"denied": True} if physical else {"allowed": True})
                        self.assertEqual(journal.read_bytes(), saved)
                        self.assertEqual(trace.read_text().splitlines(), trace_rows)

    def test_authenticated_menu_intent_receipt_and_ready(self):
        work = self.base / "event-menu"
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, "event-menu") as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", "event-menu"), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "dormant", "read"])
            self.assertFalse(journal.exists())

    def test_event_policy_capabilities_and_exact_active_receipt(self):
        for mode, result, rows, pending in (
            ("event-policy", {"confirmed": True}, ["read", "reserved", "policy", "read", "reserved", "policy"], False),
            ("event-policy-malformed", {"unconfirmed": True}, ["read", "reserved", "policy"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_acquisition_confirmed_native_receipt_and_no_query_reservation(self):
        cases = [
            ("event-acq-humanity", {"confirmed": True}, ["read","humanity-query","reserved","humanity-increase","read","humanity-query"], False),
            ("event-acq-wheel", {"confirmed": True}, ["read","wheel-query","reserved","wheel-grant","read","wheel-query"], False),
            ("event-acq-wheel-stale", {"stale": True}, ["read","wheel-query","reserved","stale","read"], False),
            ("event-acq-humanity-conflict", {"observationUnavailable": True}, ["read","humanity-query","read"], False),
        ]
        for suffix in ("unknown","wrong-points","wrong-band"):
            cases.append(("event-acq-humanity-"+suffix,{"unconfirmed":True},["read","humanity-query","reserved","humanity-increase"],True))
        for suffix in ("wrong-count","wrong-storage"):
            cases.append(("event-acq-wheel-"+suffix,{"unconfirmed":True},["read","wheel-query","reserved","wheel-grant"],True))
        for mode,result,rows,pending in cases:
            with self.subTest(mode=mode):
                work=self.base / mode
                work.mkdir(mode=0o700)
                journal,trace=work / "journal.json",work / "trace"
                with owned_peer(self.host,self.lib,work,journal,trace,mode) as pid:
                    self.assertEqual(self.invoke(work,journal,pid,"birth-A",mode),result)
                    self.assertEqual(trace.read_text().splitlines(),rows)
                    self.assertEqual(journal.exists(),pending)

    def test_selected_item_query_and_one_shot_receipt_ownership(self):
        cases = [
            ("event-selected", {"confirmed": True}, ["read", "query", "reserved", "set", "read", "query"], False),
            ("event-selected-stale", {"stale": True}, ["read", "query", "reserved", "stale", "read"], False),
            ("event-selected-query-malformed", {"observationUnavailable": True}, ["read", "query", "read"], False),
        ]
        for suffix in ("unknown", "wrong-count", "wrong-storage", "wrong-rule", "wrong-cap", "bad-nonce"):
            cases.append(("event-selected-" + suffix, {"unconfirmed": True}, ["read", "query", "reserved", "set"], True))
        for mode, result, rows, pending in cases:
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_reinforcement_and_special_grindstone_policy_receipts_are_exact_and_neutral(self):
        for mode,result,rows,pending in (
            ("event-reinforcement",{"confirmed":True},["read","reserved","reinforcement","read","reserved","reinforcement"],False),
            ("event-reinforcement-malformed",{"unconfirmed":True},["read","reserved","reinforcement"],True),
            ("event-grindstone",{"confirmed":True},["read"]+["reserved","grindstone"]*3+["read","reserved","grindstone"],False),
            ("event-grindstone-malformed",{"unconfirmed":True},["read","reserved","grindstone"],True),
        ):
            with self.subTest(mode=mode):
                work=self.base / mode
                work.mkdir(mode=0o700)
                journal,trace=work / "journal.json",work / "trace"
                with owned_peer(self.host,self.lib,work,journal,trace,mode) as pid:
                    self.assertEqual(self.invoke(work,journal,pid,"birth-A",mode),result)
                    self.assertEqual(trace.read_text().splitlines(),rows)
                    self.assertEqual(journal.exists(),pending)

    def test_distinct_pre_reaction_and_hp_debit_receipts(self):
        mode = "event-invul"
        work = self.base / mode
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read"] + ["reserved", "invul"]*4)
            self.assertFalse(journal.exists())

    def test_scoped_p2_armed_and_enemy_factor_receipts(self):
        for mode, result, rows, pending in (
            ("event-p2", {"confirmed": True}, ["read", "reserved", "p2", "read", "reserved", "p2"], False),
            ("event-p2-malformed", {"unconfirmed": True}, ["read", "reserved", "p2"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_ordinary_effects_armed_vs_observed_receipts(self):
        for mode, result, rows, pending in (
            ("event-ordinary", {"confirmed": True}, ["read", "reserved", "ordinary", "read", "reserved", "ordinary"], False),
            ("event-ordinary-malformed", {"unconfirmed": True}, ["read", "reserved", "ordinary"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_scoped_sight_death_pure_policy_receipts(self):
        for mode, result, rows, pending in (
            ("event-sight-death", {"confirmed": True}, ["read", "reserved", "sight-death", "read", "reserved", "sight-death"], False),
            ("event-sight-death-malformed", {"unconfirmed": True}, ["read", "reserved", "sight-death"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_weight_dedicated_pending_and_unknown_receipts(self):
        for mode, result, rows, pending in (
            ("event-weight", {"confirmed": True}, ["read", "reserved", "weight-on", "reserved", "weight-off", "reserved", "weight-release", "read"], False),
            ("event-weight-malformed", {"unconfirmed": True}, ["read", "reserved", "weight-on"], True),
            ("event-weight-malformed-off", {"unconfirmed": True}, ["read", "reserved", "weight-on", "reserved", "weight-off"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_independent_movement_guard_attack_exact_receipt(self):
        for mode, result, rows, pending in (
            ("event-p1", {"confirmed": True}, ["read", "reserved", "p1", "read", "reserved", "p1"], False),
            ("event-p1-malformed", {"unconfirmed": True}, ["read", "reserved", "p1"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_ordinary_damage_defense_exact_receipt(self):
        for mode, result, rows, pending in (
            ("event-damage", {"confirmed": True}, ["read", "reserved", "damage", "read", "reserved", "damage"], False),
            ("event-damage-malformed", {"unconfirmed": True}, ["read", "reserved", "damage"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_qualified_p0_item_ergo_durability_receipts(self):
        for mode, result, rows, pending in (
            ("event-p0", {"confirmed": True}, ["read", "reserved", "p0", "read", "reserved", "p0"], False),
            ("event-p0-malformed", {"unconfirmed": True}, ["read", "reserved", "p0"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_durability_requires_its_observed_weapon_on_both_sides(self):
        for name in ("event-durability-owner", "event-durability-owner-maximum"):
            for wrong in (False, True):
                mode = name + ("-wrong" if wrong else "")
                with self.subTest(mode=mode):
                    work = self.base / mode
                    work.mkdir(mode=0o700)
                    journal, trace = work / "journal.json", work / "trace"
                    with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                        self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode),
                                         {"unconfirmed" if wrong else "confirmed": True})
                        self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "weapon"])
                        self.assertEqual(journal.exists(), wrong)

    def test_absolute_metric_needs_its_exact_readback(self):
        for mode, result, pending in (
            ("event-metric", {"confirmed": True}, False),
            ("event-metric-wrong", {"unconfirmed": True}, True),
            ("event-metric-maximum", {"confirmed": True}, False),
            ("event-metric-maximum-above", {"unconfirmed": True}, True),
            ("event-metric-maximum-below", {"unconfirmed": True}, True),
            ("event-metric-maximum-skipped", {"refused": True}, False),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "metric"] +
                                     (["read"] if mode == "event-metric-maximum-skipped" else []))
                    self.assertEqual(journal.exists(), pending)

    def test_exact_speed_ownership_and_restore(self):
        for mode, result, rows, pending in (
            ("event-speed", {"confirmed": True}, ["read", "reserved", "speed", "read", "reserved", "speed-preserved", "reserved", "speed"], False),
            ("event-speed-malformed", {"unconfirmed": True}, ["read", "reserved", "speed"], True),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), rows)
                    self.assertEqual(journal.exists(), pending)

    def test_confirmed_refusal_and_passive_owner(self):
        work = self.base / "normal"
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, "normal") as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", "normal"), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), [
                "read", "read", "reserved", "write", "read", "read", "read",
                "reserved", "refused", "read",
            ])
            self.assertFalse(journal.exists())

    def test_inflight_success_receipt_does_not_republish_retired_owner(self):
        mode = "lifecycle-inflight"
        work = self.base / mode
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write", "read"])
            self.assertFalse(journal.exists())

    def test_passive_cache_retires_on_current_lease_event_not_old_socket(self):
        mode = "lifecycle-cache"
        work = self.base / mode
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read", "read", "read"])
            self.assertFalse(journal.exists())

    def test_unstarted_and_failed_reads_do_not_create_unknown_writes(self):
        for mode, result, expected in (
            ("loading-write", {"confirmed": True}, ["read", "loading-unclaimed", "read", "reserved", "write"]),
            ("loading-read", {"confirmed": True}, ["read", "loading-unclaimed", "read", "reserved", "write"]),
            ("read-malformed", {"confirmed": True}, ["read", "read-malformed", "read", "reserved", "write"]),
            ("read-lost", {"observationUnavailable": True, "routeUsable": False}, ["read", "read-claimed"]),
        ):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), result)
                    self.assertEqual(trace.read_text().splitlines(), expected)
                    self.assertFalse(journal.exists())

    def test_terminal_edit_mismatch_preserves_evidence_and_allows_read(self):
        for mode in ("binding", "value", "badjson"):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode, image=str(self.host)), {"unconfirmed": True})
                    self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write", "read"])
                    before = journal.read_bytes()
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", "completed-same-lifetime"), {"allowed": True})
                    self.assertEqual(journal.read_bytes(), before)
                    self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write", "read"])

    def test_authenticated_terminal_error_preserves_original_and_allows_new_action(self):
        mode = "terminal-error"
        work = self.base / mode
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode, image=str(self.host)), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write", "read", "read", "reserved", "write"])
            self.assertEqual(json.loads(journal.read_text())["requests"][0]["requestId"], "write-1")

    def test_confirmed_write_lost_ack_blocks_route_without_unknown_or_replay(self):
        mode = "confirmed-ack-failure"
        work = self.base / mode
        work.mkdir(mode=0o700)
        journal, trace = work / "journal.json", work / "trace"
        with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode), {"confirmed": True})
            before = journal.read_bytes()
            row, = json.loads(before)["requests"]
            self.assertEqual((row["requestId"], row["outcome"]), ("write-1", "confirmed"))
            self.assertEqual(self.invoke(work, journal, pid, "birth-A", "confirmed-same-lifetime"), {"denied": True})
            self.assertEqual(journal.read_bytes(), before)
            self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write"])
        with owned_peer(self.host, self.lib, work, journal, trace, "fresh") as replacement:
            self.assertNotEqual(replacement, pid)
            self.assertEqual(self.invoke(work, journal, replacement, "birth-B", "fresh"), {"confirmed": True})
            self.assertEqual(trace.read_text().splitlines(), ["read", "reserved", "write", "read", "read", "reserved", "write"])
            self.assertFalse(journal.exists())

    def test_unknown_never_replayed_after_worker_restart(self):
        for mode in ("lost", "retired", "disk-replaced"):
            with self.subTest(mode=mode):
                work = self.base / mode
                work.mkdir(mode=0o700)
                journal, trace = work / "journal.json", work / "trace"
                with owned_peer(self.host, self.lib, work, journal, trace, mode) as pid:
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", mode, image=str(self.host)), {"unknown": True})
                    before = trace.read_text()
                    self.assertEqual(before.splitlines(), ["read", "reserved", "write"])
                    saved = journal.read_bytes()
                    self.assertEqual(self.invoke(work, journal, pid, "birth-A", "same-lifetime"), {"denied": True})
                    self.assertEqual(self.invoke(work, journal, pid, None, "unverified"), {"denied": True})
                    self.assertEqual(trace.read_text(), before)
                    self.assertEqual(journal.read_bytes(), saved)
                if mode == "retired":
                    # A known changed start token at the same PID retires the
                    # old record; it must not contact the former peer.
                    self.assertEqual(self.invoke(work, journal, pid, "birth-B", "pid-reuse"), {"retired": True})
                    self.assertEqual(trace.read_text(), before)
                    self.assertFalse(journal.exists())
                    continue
                with owned_peer(self.host, self.lib, work, journal, trace, "fresh") as replacement:
                    self.assertNotEqual(replacement, pid)
                    self.assertEqual(self.invoke(work, journal, replacement, "birth-B", "fresh"), {"confirmed": True})
                    self.assertEqual(trace.read_text().splitlines(), before.splitlines() + [
                        "read", "read", "reserved", "write"])
                    self.assertFalse(journal.exists())


if __name__ == "__main__":
    unittest.main()
