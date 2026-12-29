"""Build a relocated Reference Worker with disposable fault probes for both clients."""

import json
import shutil

from reference_module_project import build_reference_worker, create_swift_project


# Exercise unusual receipts and abrupt exits without adding test commands to
# either module contract. Only the disposable fixture copies receive probes.
SWIFT_PROBES = r"""
        currentError = nil
        switch params["probe"] as? String {
        case "lease", "lose-mutation":
            let root = URL(fileURLWithPath: params["root"] as! String)
            let file = root.appendingPathComponent("owner.lock")
            lease = open(file.path, O_RDWR | O_CREAT, 0o600)
            precondition(lease >= 0 && flock(lease, LOCK_EX | LOCK_NB) == 0)
            closeMarker = root.appendingPathComponent("closed")
            let journal = RuntimeRecoveryJournal(path: root.appendingPathComponent("test-receipts.json"),
                                                 codec: JournalFormat.receipts(version: 4))
            let lifetime = ProcessLifetime(pid: 1234, identity: "stable")
            if params["probe"] as? String == "lose-mutation" {
                _ = try journal.begin(lifetime, method: command, requestID: requestID)
                kill(getpid(), SIGKILL)
                fatalError("unreachable")
            }
            let pending = try journal.describe(observing: lifetime)
            return WorkerReply(["pending": pending as Any])
        case "exit": exit(7)
        case "hold": sleep(30)
        case "echo": return WorkerReply(["echo": params["text"]!])
        case "unencodable":
            _ = try dispatch(command, params: ["value": params["value"]!], requestID: requestID)
            currentError = WorkerReply(["gold": Double.nan])
            return WorkerReply(["gold": Double.nan])
        case "unknown":
            _ = try dispatch(command, params: ["value": params["value"]!], requestID: requestID)
            currentError = WorkerReply(["gold": gold], target: ["kind": "process", "pid": 42])
            throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
        default: break
        }
"""

def prepare_peer(root):
    checkout = root / "project"
    module = create_swift_project(checkout)
    adapter = module / "worker/ReferenceWorker.swift"
    source = adapter.read_text().replace("func close() {", """
    private var lease: Int32 = -1
    private var closeMarker: URL?
    func close() {
        if let closeMarker {
            let state = fcntl(STDIN_FILENO, F_GETFD) < 0 ? "stdin-closed" : "closed"
            try! Data(state.utf8).write(to: closeMarker, options: .withoutOverwriting)
            #if canImport(Darwin)
            Darwin.close(lease)
            #else
            Glibc.close(lease)
            #endif
        }
    """)
    start = source.index("{", source.index("func dispatch(")) + 1
    source = source[:start] + SWIFT_PROBES + source[start:]
    adapter.write_text(source.rstrip()[:-1] + """
    private var currentError: WorkerReply?
    func stateForError() -> WorkerErrorObservation? { currentError?.errorObservation }
}
""")
    source_manifest = module / "module.json"
    declaration = json.loads(source_manifest.read_bytes())
    declaration["packVersion"] = "7.8.9"
    source_manifest.write_text(json.dumps(declaration))
    worker = root / "SwiftWorker"
    build_reference_worker(checkout, worker)
    runtime = root / "relocated-runtime"
    runtime.mkdir()
    manifest = runtime / "module.json"
    shutil.copy2(source_manifest, manifest)
    for asset in declaration["appResources"]:
        destination = runtime / asset["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(module / asset["source"], destination)
    shutil.rmtree(checkout)
    assert not checkout.exists()
    home = root / "home"
    home.mkdir()
    return worker, manifest, home
