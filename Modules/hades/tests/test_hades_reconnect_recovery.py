# mgt-test: macos
"""Hades reconnect recovery: single-request ownedMailbox journal, room/world scope, receipt validation, and native definite filter."""
from pathlib import Path
import ctypes
import os
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]


SWIFT_HARNESS = r"""
import Foundation

@main
struct HadesReconnectProbe {
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        if try !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let format = JournalFormat.singleRequest(version: 2, supportsOwnedMailbox: true)
        let owner = ProcessLifetime(pid: 4242, identity: "birth-hades")

        // 1. Single-request journal supports keyed ownedMailbox rows and fails closed on mismatch.
        let journalURL = dir.appendingPathComponent("hades-journal.json")
        let journal = RuntimeRecoveryJournal(path: journalURL, codec: format)
        let key = OwnedMailboxReceiptKey(generationHigh: 0x11223344, generationLow: 0x55667788,
                                         sequence: 7, requestID: "req-room-1")!
        _ = try journal.beginOwnedMailbox(owner, method: "spawn_reward", key: key)
        let row = try journal.ownedMailboxRow(owner, requestID: "req-room-1")
        check(row != nil, "expected keyed ownedMailbox row")
        check(row?.ownedMailbox == key, "key mismatch")
        check(row?.method == "spawn_reward", "method mismatch")
        try check(journal.ownedMailboxRow(owner, requestID: "other-req") == nil, "unrelated requestID must fail closed")

        // Wrong key fails closed without releasing.
        let badKey = OwnedMailboxReceiptKey(generationHigh: 0x11223344, generationLow: 0x55667788,
                                            sequence: 8, requestID: "req-room-1")!
        var released = false
        try check(!journal.settleOwnedMailbox(owner, key: badKey, receipt: ["ok": true]) {
            released = true
        }, "wrong key must not settle")
        check(!released, "release must not run on wrong key")

        // Exact key settles and removes pending entry.
        try check(journal.settleOwnedMailbox(owner, key: key, receipt: ["id": "req-room-1", "method": "spawn_reward"]) {
            released = true
        }, "exact key must settle")
        check(released, "release must run on exact key")
        try check(journal.ownedMailboxRow(owner, requestID: "req-room-1") == nil, "settled row must be cleared")

        // 2. Legacy unkeyed row remains readable for recovery fence, but ownedMailboxRow fails closed.
        let legacyURL = dir.appendingPathComponent("hades-legacy.json")
        let legacyJournal = RuntimeRecoveryJournal(path: legacyURL, codec: format)
        _ = try legacyJournal.begin(owner, method: "spawn_reward")
        try check(legacyJournal.ownedMailboxRow(owner, requestID: "req-room-1") == nil, "unkeyed row must fail closed")

        print("hades_reconnect_recovery_swift_ok")
    }
}
"""

C_HARNESS = r"""
#define _DARWIN_C_SOURCE 1
#include <pthread.h>
#include <stdint.h>
#include <stddef.h>
#define MGT_MAILBOX_RUNTIME_TEST 1
#include "CommandMailbox.c"

__attribute__((visibility("default")))
uint32_t test_success_outcome(void) { return MGT_MAILBOX_SUCCESS; }

__attribute__((visibility("default")))
uint32_t test_error_outcome(void) { return MGT_MAILBOX_ERROR; }

__attribute__((visibility("default")))
int test_is_definite(uint32_t outcome, int32_t status, const unsigned char *bytes, size_t len) {
    return mgtMailboxReceiptIsDefinite(outcome, status, bytes, len);
}

__attribute__((visibility("default")))
int test_refuse_unresolvable(int pending) {
    atomic_store_explicit(&receipt_pending, pending, memory_order_release);
    char out[256] = {0};
    return mgtMailboxRefuseUnresolvableInstall(out, sizeof(out));
}
"""


def run() -> None:
    session_src = (ROOT / "Modules/hades/worker/HadesWorkerSession.swift").read_text()
    for method in (
        "SelectedWorkerCommand.spawnReward.rawValue",
        "SelectedWorkerCommand.generateFishing.rawValue",
        "SelectedWorkerCommand.generateChaosGate.rawValue",
        "SelectedWorkerCommand.generateChamberObject.rawValue",
        "SelectedWorkerCommand.applyWorldExit.rawValue",
        "SelectedWorkerCommand.cancelWorldExit.rawValue",
        "SelectedWorkerCommand.applyWorldOccurrence.rawValue",
        "SelectedWorkerCommand.cancelWorldOccurrence.rawValue",
    ):
        assert method in session_src, method
    assert "recoversLostOutcomes = true" in (ROOT / "Modules/hades/frontend/HadesModule.swift").read_text()

    with TemporaryDirectory(prefix="mgt-hades-reconnect-") as directory:
        work = Path(directory)
        c_src = work / "harness.c"
        c_so = work / "harness.so"
        c_src.write_text(C_HARNESS)
        subprocess.run([
            os.environ.get("CC", "/usr/bin/cc"), "-std=c11", "-Wall", "-Wextra", "-Werror", "-Wno-unused-function",
            "-fPIC", "-dynamiclib",
            "-I", str(ROOT / "Modules/hades/native"),
            "-I", str(ROOT / "Native/CommandMailbox"),
            str(c_src), "-o", str(c_so),
        ], check=True)
        lib = ctypes.CDLL(str(c_so))
        lib.test_is_definite.argtypes = [ctypes.c_uint32, ctypes.c_int32, ctypes.c_char_p, ctypes.c_size_t]
        lib.test_is_definite.restype = ctypes.c_int
        lib.test_refuse_unresolvable.argtypes = [ctypes.c_int]
        lib.test_refuse_unresolvable.restype = ctypes.c_int
        lib.test_success_outcome.restype = ctypes.c_uint32
        lib.test_error_outcome.restype = ctypes.c_uint32
        SUCCESS = lib.test_success_outcome()
        ERROR = lib.test_error_outcome()

        ok_bytes = b'{"ok":true,"id":"r1","method":"spawn_reward"}'
        assert lib.test_is_definite(SUCCESS, 0, ok_bytes, len(ok_bytes)) == 1
        assert lib.test_is_definite(ERROR, 0, ok_bytes, len(ok_bytes)) == 0
        assert lib.test_is_definite(SUCCESS, 1, ok_bytes, len(ok_bytes)) == 0
        assert lib.test_is_definite(SUCCESS, 0, b"", 0) == 0
        for bad in (
            b'{"ok":true,"error":"prefix hades.error.outcomeUnknown suffix"}',
            b'{"ok":true,"error":"prefix hades.error.restartRequired suffix"}',
            b'{"ok":true,"error":"MGT_OUTCOME_UNKNOWN: lost"}',
            b'{"ok":true,"error":"MGT_RESIDENT_RESTART_REQUIRED: reload"}',
            b"\xff\xfe bad utf8",
        ):
            assert lib.test_is_definite(SUCCESS, 0, bad, len(bad)) == 0, bad

        assert lib.test_refuse_unresolvable(0) == 0
        assert lib.test_refuse_unresolvable(1) == -2

        swift_src = work / "Probe.swift"
        swift_src.write_text(SWIFT_HARNESS)
        binary = work / "probe"
        state = ROOT / "Sources/Backend/State"
        worker = ROOT / "Modules/hades/worker"
        subprocess.run([
            os.environ.get("SWIFTC", "swiftc"), "-swift-version", "6",
            "-package-name", "MacGamingTrainer",
            "-module-cache-path", str(work / "modules"),
            "-o", str(binary),
            str(ROOT / "Sources/Core/Runtime/TrainerJSON.swift"),
            str(state / "BackendFiles.swift"),
            str(state / "JournalFormat.swift"),
            str(state / "RuntimeRecovery.swift"),
            str(swift_src),
        ], check=True, timeout=180)
        cases = work / "cases"
        cases.mkdir()
        res = subprocess.run([str(binary), str(cases)], check=True, capture_output=True, text=True)
        assert "hades_reconnect_recovery_swift_ok" in res.stdout, res.stdout + res.stderr


if __name__ == "__main__":
    run()
