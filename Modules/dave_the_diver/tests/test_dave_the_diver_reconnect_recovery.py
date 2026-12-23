# mgt-test: macos
"""Dave the Diver reconnect recovery: v2 journal migration, Snapshot.provenRetainedReceipt, and native control/definite/reset-guard hooks."""
from pathlib import Path
import ctypes
import os
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]


SWIFT_HARNESS = r"""
import Foundation

enum SelectedWorkerCommand: Equatable {
    case disableAll, disconnect, setFeature, setGameSpeed, setLock, setMultiplier, setValue, status
    case setItemCount, waterCrops, ripenCrops, breedFish
}
struct DavePreferences {
    let switches: [String] = []
    let speed: Float = 1
    let rates: [String: Float] = [:]
    let locks: Set<String> = []
    let values: [String: Double] = [:]
}
final class DaveLive { static let unavailable = WorkerFailure.invalid("unavailable") }

@main
struct DaveReconnectProbe {
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        if try !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let format = JournalFormat.ownedMailboxReceipts(version: 2, migratesReceipts: 1)
        let owner = ProcessLifetime(pid: 77, identity: "birth-dave")

        let v1URL = dir.appendingPathComponent("dave-v1.json")
        let v1Data = #"{"schemaVersion":1,"pid":77,"identity":"birth-dave","requests":[{"id":"d1","method":"set_gold","requestId":"req-1","outcome":"unknown","receipt":null}]}"#
        try Data(v1Data.utf8).write(to: v1URL)
        let v1Journal = RuntimeRecoveryJournal(path: v1URL, codec: format)
        try check(v1Journal.ownedMailboxRow(owner, requestID: "req-1") == nil, "migrated unkeyed row must fail closed")

        let v3URL = dir.appendingPathComponent("dave-v3.json")
        try Data(#"{"schemaVersion":3,"pid":77,"identity":"birth-dave","requests":[]}"#.utf8).write(to: v3URL)
        let v3Journal = RuntimeRecoveryJournal(path: v3URL, codec: format)
        var rejectedNewer = false
        do { _ = try v3Journal.ownedMailboxRow(owner, requestID: "req-1") } catch { rejectedNewer = true }
        check(rejectedNewer, "version 3 journal must be refused")

        let journalURL = dir.appendingPathComponent("dave-v2.json")
        let journal = RuntimeRecoveryJournal(path: journalURL, codec: format)
        let key = OwnedMailboxReceiptKey(generationHigh: 0xDEAD, generationLow: 0xBEEF,
                                         sequence: 4, requestID: "dave-req-1")!
        _ = try journal.beginOwnedMailbox(owner, method: "set_gold", key: key)
        let row = try journal.ownedMailboxRow(owner, requestID: "dave-req-1")
        check(row != nil && row?.ownedMailbox == key && row?.method == "set_gold", "expected exact keyed row")
        try check(journal.ownedMailboxRow(owner, requestID: "wrong-req") == nil, "wrong requestID must fail closed")

        var released = false
        try check(!journal.settleOwnedMailbox(owner, key: OwnedMailboxReceiptKey(
            generationHigh: 0xDEAD, generationLow: 0xBEEF, sequence: 5, requestID: "dave-req-1"
        )!, receipt: ["ok": true]) { released = true }, "wrong sequence must fail closed")
        check(!released, "release must not run on wrong sequence")

        try check(journal.settleOwnedMailbox(owner, key: key, receipt: ["requestId": "dave-req-1"]) {
            released = true
        }, "exact key must settle")
        check(released, "release must run on exact key")
        try check(journal.ownedMailboxRow(owner, requestID: "dave-req-1") == nil, "settled row must be cleared")

        var validReply = Array(repeating: UInt32(0), count: 25 + 30)
        validReply[0] = UInt32(DaveLive.Packet.tag)
        validReply[2] = 1
        validReply[6] = 1
        validReply[12] = 42
        validReply[21] = Float(1).bitPattern
        validReply[22] = Float(1).bitPattern
        let goodReply = try JSONEncoder().encode(validReply)
        guard let proven = DaveLive.Snapshot.provenRetainedReceipt(goodReply, method: "set_gold",
                                                                   requestID: "dave-req-1", sequence: 4) else {
            FileHandle.standardError.write(Data("FAIL: valid Dave reply array must be accepted\n".utf8))
            exit(1)
        }
        check((proven["requestId"] as? String) == "dave-req-1", "requestId mismatch")
        check((proven["method"] as? String) == "set_gold", "method mismatch")
        check((proven["accepted"] as? Bool) == true, "accepted mismatch")
        check((proven["generation"] as? Int) == 42, "generation mismatch")

        var badTag = validReply
        badTag[0] = 0
        let badTagBytes = try JSONEncoder().encode(badTag)
        check(DaveLive.Snapshot.provenRetainedReceipt(badTagBytes, method: "set_gold",
                                                      requestID: "dave-req-1", sequence: 4) == nil,
              "wrong tag must be rejected")

        var badFrozen = validReply
        badFrozen[19] = 2049
        let badFrozenBytes = try JSONEncoder().encode(badFrozen)
        check(DaveLive.Snapshot.provenRetainedReceipt(badFrozenBytes, method: "set_gold",
                                                      requestID: "dave-req-1", sequence: 4) == nil,
              "frozenFish > 2048 must be rejected")

        var badReleases = validReply
        badReleases[17] = 512
        let badReleasesBytes = try JSONEncoder().encode(badReleases)
        check(DaveLive.Snapshot.provenRetainedReceipt(badReleasesBytes, method: "set_gold",
                                                      requestID: "dave-req-1", sequence: 4) == nil,
              "releases & ~511 != 0 must be rejected")

        var badRate = validReply
        badRate[21] = Float(101).bitPattern
        let badRateBytes = try JSONEncoder().encode(badRate)
        check(DaveLive.Snapshot.provenRetainedReceipt(badRateBytes, method: "set_gold",
                                                      requestID: "dave-req-1", sequence: 4) == nil,
              "rate outside 1...100 must be rejected")

        for bad in ["", "[]", "{}", "[1,2,3]", "[1,-2,3]", "not-json", "[1,\"a\"]"] {
            check(DaveLive.Snapshot.provenRetainedReceipt(Data(bad.utf8), method: "set_gold",
                                                          requestID: "dave-req-1", sequence: 4) == nil,
                  "must reject: \(bad)")
        }

        print("dave_reconnect_recovery_swift_ok")
    }
}
"""

C_HARNESS = r"""
#define _DARWIN_C_SOURCE 1
#include <pthread.h>
#include <stdint.h>
#include <stddef.h>
#include "CommandMailbox.c"

#if !defined(MGT_MAILBOX_HAS_CONTROL) || !defined(MGT_MAILBOX_RETAINS_RECEIPT)
#error "Dave the Diver CommandMailbox.c must define MGT_MAILBOX_HAS_CONTROL and MGT_MAILBOX_RETAINS_RECEIPT"
#endif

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
    assert "recoversLostOutcomes = true" in (ROOT / "Modules/dave_the_diver/frontend/DaveTheDiverModule.swift").read_text()

    with TemporaryDirectory(prefix="mgt-dave-reconnect-") as directory:
        work = Path(directory)
        c_src = work / "harness.c"
        c_so = work / "harness.so"
        c_src.write_text(C_HARNESS)
        subprocess.run([
            os.environ.get("CC", "/usr/bin/cc"), "-std=c11", "-Wall", "-Wextra", "-Werror", "-Wno-unused-function",
            "-fPIC", "-dynamiclib",
            "-I", str(ROOT / "Modules/dave_the_diver/native"),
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

        assert lib.test_is_definite(SUCCESS, 0, b"[1,2,3]", 7) == 1
        assert lib.test_is_definite(SUCCESS, 0, b"[0]", 3) == 1
        assert lib.test_is_definite(ERROR, 0, b"[1,2,3]", 7) == 0
        assert lib.test_is_definite(SUCCESS, 1, b"[1,2,3]", 7) == 0
        for bad in (b"", b"[]", b"{}", b"[1,-2]", b"[1,a]", b"MGT_OUTCOME_UNKNOWN: lost"):
            assert lib.test_is_definite(SUCCESS, 0, bad, len(bad)) == 0, bad

        assert lib.test_refuse_unresolvable(0) == 0
        assert lib.test_refuse_unresolvable(1) == -2

        swift_src = work / "Probe.swift"
        swift_src.write_text(SWIFT_HARNESS)
        binary = work / "probe"
        state = ROOT / "Sources/Backend/State"
        live = ROOT / "Modules/dave_the_diver/worker/Live"
        subprocess.run([
            os.environ.get("SWIFTC", "swiftc"), "-swift-version", "6",
            "-package-name", "MacGamingTrainer",
            "-module-cache-path", str(work / "modules"),
            "-o", str(binary),
            str(ROOT / "Sources/Core/Runtime/TrainerJSON.swift"),
            str(ROOT / "Sources/Core/Runtime/BackendWire.swift"),
            str(ROOT / "Sources/Backend/WorkerAdapter.swift"),
            str(state / "BackendFiles.swift"),
            str(state / "JournalFormat.swift"),
            str(state / "RuntimeRecovery.swift"),
            str(live / "DavePacket.swift"),
            str(swift_src),
        ], check=True, timeout=180)
        cases = work / "cases"
        cases.mkdir()
        res = subprocess.run([str(binary), str(cases)], check=True, capture_output=True, text=True)
        assert "dave_reconnect_recovery_swift_ok" in res.stdout, res.stdout + res.stderr


if __name__ == "__main__":
    run()
