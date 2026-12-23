# mgt-test: both
"""Dead Cells reconnect recovery: single-request ownedMailbox journal and retained receipt validation."""
from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]


SWIFT_HARNESS = r"""
import Foundation

@main
struct DeadCellsReconnectProbe {
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        if try !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    }

    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let format = JournalFormat.singleRequest(version: 1, supportsOwnedMailbox: true)
        let owner = ProcessLifetime(pid: 9001, identity: "birth-dc")

        let journalURL = dir.appendingPathComponent("dc-journal.json")
        let journal = RuntimeRecoveryJournal(path: journalURL, codec: format)
        let key = OwnedMailboxReceiptKey(generationHigh: 0xAABBCCDD, generationLow: 0x11223344,
                                         sequence: 3, requestID: "dc-req-1")!
        _ = try journal.beginOwnedMailbox(owner, method: "set_money", key: key)
        let row = try journal.ownedMailboxRow(owner, requestID: "dc-req-1")
        check(row != nil && row?.ownedMailbox == key && row?.method == "set_money", "expected exact keyed row")
        try check(journal.ownedMailboxRow(owner, requestID: "dc-other") == nil, "unrelated requestID must fail closed")

        let wrongGen = OwnedMailboxReceiptKey(generationHigh: 0xAABBCCDD, generationLow: 0x11223345,
                                              sequence: 3, requestID: "dc-req-1")!
        try check(!journal.settleOwnedMailbox(owner, key: wrongGen, receipt: ["ok": true]) {},
              "wrong generation must fail closed")

        var accepted = false
        try check(journal.settleOwnedMailbox(owner, key: key, receipt: ["requestId": "dc-req-1"]) {
            accepted = true
        }, "exact key must settle")
        check(accepted, "release closure must run")
        try check(journal.ownedMailboxRow(owner, requestID: "dc-req-1") == nil, "row must be cleared after settle")

        for bad in [
            "MGT_OUTCOME_UNKNOWN: lost",
            "MGT_RESIDENT_RESTART_REQUIRED: reload",
            "1\toutcome_unknown",
            "1\trestart_required",
            "1\taborted",
            "too\tfew\ttokens",
        ] {
            check(DeadCellsLiveReceipt.provenRetainedReceipt(Data(bad.utf8), method: "set_money",
                                                             requestID: "dc-req-1", sequence: 3) == nil,
                  "must reject: \(bad)")
        }

        print("deadcells_reconnect_recovery_swift_ok")
    }
}
"""


def run() -> None:
    assert "recoversLostOutcomes = true" in (ROOT / "Modules/deadcells/frontend/DeadCellsModule.swift").read_text()
    with TemporaryDirectory(prefix="mgt-dc-reconnect-") as directory:
        work = Path(directory)
        swift_src = work / "Probe.swift"
        swift_src.write_text(SWIFT_HARNESS)
        binary = work / "probe"
        state = ROOT / "Sources/Backend/State"
        worker = ROOT / "Modules/deadcells/worker"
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
            str(worker / "DeadCellsLiveFields.swift"),
            str(worker / "DeadCellsLiveReceipt.swift"),
            str(swift_src),
        ], check=True, timeout=180)
        cases = work / "cases"
        cases.mkdir()
        res = subprocess.run([str(binary), str(cases)], check=True, capture_output=True, text=True)
        assert "deadcells_reconnect_recovery_swift_ok" in res.stdout, res.stdout + res.stderr


if __name__ == "__main__":
    run()
