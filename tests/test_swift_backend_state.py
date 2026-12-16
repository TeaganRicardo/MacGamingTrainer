"""Existing Python and Swift workers exchange the same disposable storage."""

from base64 import b64decode
from unittest.mock import patch
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture

sys.path.insert(0, str(ROOT / "Backend"))
from core.persistence import ProfileStore, VersionedDocumentStore, normalize_shortcut_map
from core.runtime_recovery import ProcessLifetime, RecoveryDocument, RuntimeRecoveryJournal, process_identity

MGT_PLATFORM = "both"


class FixtureCodec:
    """Synthetic module formats: an exclusive marker and a receipt list."""
    def __init__(self, exclusive, version):
        self.exclusive = exclusive
        self.version = version

    def encode(self, document):
        raw = dict(pid=document.lifetime.pid, identity=document.lifetime.identity)
        if self.exclusive:
            raw.update(method=document.requests[0]["method"])
        else:
            raw.update(schemaVersion=self.version, requests=document.requests)
        return json.dumps(raw)

    def decode(self, raw):
        if self.exclusive:
            assert set(raw) == {"pid", "identity", "method"}
            rows = [dict(id=raw["method"], method=raw["method"], requestId=None, outcome="unknown", receipt=None)]
        else:
            assert raw["schemaVersion"] == self.version
            rows = raw["requests"]
        return RecoveryDocument(ProcessLifetime(raw["pid"], raw["identity"]), rows)


HARNESS = r'''
import Foundation

func require(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    if try !condition() { fatalError("state parity mismatch at line \(line)") }
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
func path(_ file: String) -> URL { root.appendingPathComponent(file) }
func verifyVersions() throws {
    let settings = VersionedDocumentStore(path: path("settings.json"), versions: 1...2)
    let old = try settings.load()!
    try require(old.version == 1 && old.document["enabled"] as? Bool == true)
    try settings.save(["enabled": false])
    let before = try Data(contentsOf: settings.path)
    do {
        try BackendFiles.write(Data("oops".utf8), to: settings.path) { throw BackendStorageError.fileChanged }
        fatalError("unexpected publication")
    } catch BackendStorageError.fileChanged {}
    try require(try Data(contentsOf: settings.path) == before)
    let future = VersionedDocumentStore(path: path("future.json"), versions: 1...2)
    do { try future.save([:]); fatalError("overwrote future preferences") }
    catch BackendStorageError.unsupportedVersion(3) {}
}

if CommandLine.arguments.count == 3 {
    if CommandLine.arguments[2] == "versions" {
        try verifyVersions()
        exit(0)
    }
    if CommandLine.arguments[2].hasPrefix("pipe-") {
        try scriptedChild(root, mode: CommandLine.arguments[2])
        exit(0)
    }
    if CommandLine.arguments[2] == "preferences" {
        let store = VersionedDocumentStore(path: path("race.json"), versions: 1...2, quarantineCorrupt: true)
        try require(try store.load() == nil)
        try store.save(["enabled": true])
    } else {
        let store = ProfileStore(root: path("race"), versions: 1...2, payloadKey: "settings",
                                 quarantineCorrupt: true) { payload, _ in payload }
        try require(try store.list().isEmpty)
        _ = try store.save("Test", payload: ["value": 42])
    }
    exit(0)
}
try checkRuntimeLifecycle(root)
let inputs = try BackendFiles.json(Data(contentsOf: path("inputs.json")))
#if canImport(Darwin)
let parent = ProcessLifetime.identify(getppid())
try require(parent?.identity == inputs["identity"] as? String)
let executable = TrainerTargetExecutable.path(for: getpid())!
try require(executable.hasSuffix("/StateProbe"))
#else
try require(ProcessLifetime.identify(getppid()) == nil && TrainerTargetExecutable.path(for: getpid()) == nil)
do {
    _ = try BackendTargetProbe(targetApplication: ["bundleIdentifier": "org.example.Fixture"]).isRunning()
    fatalError("live process discovery must be unavailable")
} catch BackendTargetError.identityUnavailable {}
#endif
let manifest = ["processName": "Sample", "bundleIdentifier": "org.example.Fixture"]
let app = path("Sample.app/Contents/MacOS/Sample").path
var probes = [Int32(12): app, 13: path("Decoy.app/Contents/MacOS/Sample").path]
var start = "token-a"
let probe = try BackendTargetProbe(targetApplication: manifest,
    candidates: { probes.keys.map { .init(pid: $0, command: "Sample") } },
    path: { probes[$0] }, identify: { ProcessLifetime(pid: $0, identity: start) })
try require(try probe.isRunning())
let target = try probe.locate { try require($0.executable.url.lastPathComponent == "Sample") }!
try require(target.lifetime.pid == 12)
let selectedApp = try probe.observedApplication()
try require(selectedApp?.lifetime == target.lifetime && selectedApp?.bundle == target.executable.bundle)
let unverified = try BackendTargetProbe(targetApplication: manifest,
    candidates: { [.init(pid: 12, command: "Sample")] }, path: { probes[$0] }, identify: { _ in nil })
try require(try unverified.observedApplication()?.lifetime == ProcessLifetime(pid: 12, identity: nil))
do { _ = try unverified.locate { _ in fatalError("verified unknown owner") }; fatalError("accepted unknown owner") }
catch BackendTargetError.identityUnavailable {}
let recycled = try BackendTargetProbe(targetApplication: manifest,
    candidates: { [.init(pid: 12, command: "Sample")] }, path: { start = "reused"; return probes[$0] },
    identify: { ProcessLifetime(pid: $0, identity: start) })
let changedApp = try recycled.observedApplication()
try require(changedApp?.lifetime == ProcessLifetime(pid: 12, identity: nil) && changedApp?.bundle == nil)
probes[14] = app
do { _ = try probe.locate { _ in }; fatalError("accepted two targets") } catch BackendTargetError.ambiguous {}
do { _ = try probe.observedApplication()?.lifetime; fatalError("observed ambiguous owner") } catch BackendTargetError.ambiguous {}
probes[14] = nil
do { _ = try probe.locate { _ in probes[12] = nil }; fatalError("accepted unreadable executable") }
catch BackendTargetError.replaced {}
try require(try probe.observedApplication()?.lifetime == nil)
probes[12] = app
do { _ = try probe.locate { _ in start = "other" }; fatalError("PID reused while verifying") }
catch BackendTargetError.replaced {}
let alias = try BackendTargetProbe(
    targetApplication: ["processName": "Alias", "executablePathSuffix": "Sample.app/Contents/MacOS/Sample"],
    candidates: { [.init(pid: 12, command: "Alias")] }, path: { probes[$0] })
try require(try alias.isRunning())
let legacy = ProcessLifetime(pid: 12, identity: "Mon Dec  7 19:01:00 2026")
try require(!target.lifetime.replaces(legacy))
try require(ProcessLifetime(pid: 12, identity: "ps-utc-v1:Mon Dec  7 19:01:00 2026")
    .same(ProcessLifetime(pid: 12, identity: "ps-utc-v1:Mon Dec 7 19:01:00 2026")))

// Exercise a scripted native sidecar receipt, not a debugger or socket.
enum BootstrapScript: CaseIterable {
    case expired, replacedBeforeSend, replacedDuringWrite, reboundBeforeSend
    case refused, released, lost, replacedAfterSend, reconnected
    case staleID, hello, attached, pendingResume, cleanup, tainted, missing, numericFlag, numericResult
    case uncertainError, mixedReply, refusedWithCleanup
}
func checkBootstrap(_ codec: any RecoveryCodec, target: BackendTarget) throws {
    let clean: [String: Any] = ["pid": NSNull(), "pendingResumePid": NSNull(), "cleanupPending": false, "tainted": false]
    let replacement = ProcessLifetime(pid: target.lifetime.pid, identity: "replaced")
    for script in BootstrapScript.allCases {
        let journal = RuntimeRecoveryJournal(path: path(UUID().uuidString), codec: codec)
        let session = RuntimeTargetSession<Bool, Int>(journal: journal, desired: true)
        let owner = try session.bind(target)
        let deadline = ContinuousClock.now.advanced(by: .seconds(script == .expired ? 0 : 5))
        var current = script == .replacedBeforeSend ? replacement : target.lifetime
        var sends = 0
        let result = try session.bootstrapMailbox(owner, method: "bootstrap", socketPath: "/fixture",
            deadline: deadline, definiteRefusals: ["incompatible", "outcome_unknown"], current: {
                if FileManager.default.fileExists(atPath: journal.path.path) {
                    if script == .replacedDuringWrite { return replacement }
                    if script == .reboundBeforeSend { session.detach() }
                }
                return current
            }) { request in
            sends += 1
            try require(request.lifetime == target.lifetime && request.socketPath == "/fixture" && request.deadline == deadline)
            try require(try journal.describe()?["method"] as? String == "bootstrap")
            try require(try journal.describe()?["outcome"] as? String == "unknown")
            var state = clean
            var reply: [String: Any] = ["id": request.id, "result": true]
            switch script {
            case .expired, .replacedBeforeSend, .replacedDuringWrite, .reboundBeforeSend: fatalError("sent after failed preflight")
            case .released: try session.observe(3, for: owner, verifiedReady: true)
            case .lost: throw POSIXError(.ETIMEDOUT)
            case .replacedAfterSend: current = replacement
            case .reconnected: _ = try session.bind(target)
            case .staleID: reply["id"] = UUID().uuidString
            case .hello: reply["result"] = ["capabilities": ["verifiedResidentHandoff"]]
            case .attached: state["pid"] = target.lifetime.pid
            case .pendingResume: state["pendingResumePid"] = target.lifetime.pid
            case .cleanup: state["cleanupPending"] = true
            case .tainted: state["tainted"] = true
            case .missing: state["pendingResumePid"] = nil
            case .numericFlag: state["tainted"] = 0
            case .numericResult: reply["result"] = 1
            case .refused, .refusedWithCleanup, .mixedReply, .uncertainError:
                if script != .mixedReply { reply["result"] = nil }
                if script == .refusedWithCleanup { state["cleanupPending"] = true }
                reply["error"] = ["code": script == .uncertainError ? "outcome_unknown" : "incompatible"]
            }
            reply["state"] = state
            return try BackendFiles.json(JSONSerialization.data(withJSONObject: reply))
        }
        try require(!session.ready && session.pending)
        try require(sends == (result == .notSent ? 0 : 1))
        switch script {
        case .expired, .replacedBeforeSend, .replacedDuringWrite, .reboundBeforeSend: try require(result == .notSent)
        case .refused: try require(result == .refused("incompatible"))
        case .released:
            try require(result == .released)
            try session.observe(4, for: owner, verifiedReady: true)
            try require(session.ready)
        default:
            try require(result == .unknown)
            let bytes = try Data(contentsOf: journal.path)
            let fresh = RuntimeRecoveryJournal(path: journal.path, codec: codec)
            let restarted = RuntimeTargetSession<Bool, Int>(journal: fresh, desired: true)
            let next = try restarted.bind(target)
            try restarted.observe(5, for: next, verifiedReady: true)
            try require(!restarted.ready)
            do {
                _ = try restarted.bootstrapMailbox(next, method: "bootstrap", socketPath: "/fixture",
                    deadline: deadline, current: { target.lifetime }) { _ in fatalError("retried unknown") }
                fatalError("ignored unresolved bootstrap")
            } catch RecoveryFailure.unknown {}
            try require(try Data(contentsOf: journal.path) == bytes)
            continue
        }
        try require(try journal.read() == nil)
    }
}

try checkChildPipes(root, target: target)
let single = RuntimeRecoveryJournal(path: path("single.json"),
    codec: JournalFormat.singleRequest(version: inputs["single"] as! Int))
let multi = RuntimeRecoveryJournal(path: path("multi.json"),
    codec: JournalFormat.receipts(version: inputs["multi"] as! Int))
for journal in [single, multi] {
    try checkBootstrap(journal.codec, target: target)
    let original = try Data(contentsOf: journal.path)
    let session = RuntimeTargetSession<Bool, Int>(journal: journal, desired: true)
    let owner = try session.bind(target)
    do {
        _ = try session.bootstrapMailbox(owner, method: "bootstrap", socketPath: "/fixture",
            deadline: .now.advanced(by: .seconds(5)), current: { target.lifetime }) { _ in fatalError("overwrote action") }
        fatalError("allowed bootstrap over an unknown action")
    } catch RecoveryFailure.unknown {}
    try session.observe(37, for: owner, verifiedReady: true)
    try require(!session.ready && session.observed == 37 && session.pending)
    try session.restoreIfReady(owner, method: "settings") { _, _ in fatalError("unknown replay") }
    do { _ = try session.begin(owner, method: "oneshot"); fatalError("replayed") }
    catch RecoveryFailure.unknown {}
    session.detach()
    try require(try journal.lifecycle(bound: nil, verifiedReady: false, inFlight: nil,
                                      observing: owner.lifetime) ==
                .init(phase: .detached, recovery: .receipt(.unknown, .verifiedSame)))
    try require(try Data(contentsOf: journal.path) == original)
    try require(try journal.describe()?["method"] as? String == "old-mutation")
    let replacement = try probe.locate { _ in }!
    let next = try session.bind(replacement)
    try require(!FileManager.default.fileExists(atPath: journal.path.path))
    do { try session.observe(99, for: owner, verifiedReady: true); fatalError("stale observer") }
    catch RecoveryFailure.lifetime {}
    try session.observe(3, for: next, verifiedReady: false)
    try session.restoreIfReady(next, method: "settings") { _, _ in fatalError("early restore") }
    try session.observe(4, for: next, verifiedReady: true)
    var count = 0
    try session.restoreIfReady(next, method: "settings") { desired, request in
        try require(desired && session.pending && session.observed == 4)
        try require(try journal.current(request, lifetime: next.lifetime))
        count += 1
    }
    try session.restoreIfReady(next, method: "settings") { _, _ in fatalError("double restore") }
    try require(!session.pending && session.observed == 4 && count == 1)
    let first = try session.begin(next, method: "same", requestID: "a")
    try session.complete(first, for: next)
    let current = try session.begin(next, method: "same", requestID: "c")
    do { try session.complete(first, for: next); fatalError("stale duplicate retired a new request") }
    catch RecoveryFailure.lifetime {}
    try require(try !journal.finish(first))
    try require(try journal.current(current, lifetime: next.lifetime))
    try require(!session.ready)
    try session.observe(7, for: next, verifiedReady: false)
    try session.complete(current, for: next)
    try require(!session.ready)
    do { _ = try session.begin(next, method: "new"); fatalError("completion overrode lost readiness") }
    catch RecoveryFailure.lifetime {}
    try session.observe(8, for: next, verifiedReady: true)
    session.stage(false)
    try session.restoreIfReady(next, method: "settings") { desired, _ in
        try require(!desired)
        session.stage(true)
    }
    try require(session.pending && session.desired)
    let confirmed = try session.begin(next, method: "known", requestID: "known-id")
    try journal.finish(confirmed, outcome: .confirmed, receipt: ["requestId": "known-id"])
    try require(try journal.describe()?["outcome"] as? String == "confirmed")
    let reconnected = try session.bind(replacement)
    let preserved = try Data(contentsOf: journal.path)
    do {
        let outcome = try session.bootstrapMailbox(reconnected, method: "bootstrap", socketPath: "/fixture",
            deadline: .now.advanced(by: .seconds(5)), allowConfirmed: true, current: { replacement.lifetime }) { request in
            try require(!journal.codec.exclusive)
            return ["id": request.id, "result": true,
                    "state": ["pid": NSNull(), "pendingResumePid": NSNull(), "cleanupPending": false, "tainted": false]]
        }
        try require(!journal.codec.exclusive && outcome == .released)
    } catch RecoveryFailure.confirmed { try require(journal.codec.exclusive) }
    try require(try Data(contentsOf: journal.path) == preserved)
    try session.observe(5, for: reconnected, verifiedReady: true)
    try require(!session.ready && session.observed == 5)
    do { _ = try session.begin(reconnected, method: "oneshot"); fatalError("lost confirmed receipt") }
    catch RecoveryFailure.confirmed {}
    try session.observe(6, for: reconnected, verifiedReady: true, retireConfirmed: true)
    try require(session.ready && session.observed == 6)
    let interrupted = try journal.begin(next.lifetime, method: "swift-mutation", requestID: "new-id")
    try require(try journal.current(interrupted, lifetime: next.lifetime))
    // Exit without finishing. The Python reader must preserve the unknown.
}
// The legacy marker has no wire ID. A new worker may publish identical
// bytes for a different request, or change a confirmation in place.
for replaced in [true, false] {
    let journal = RuntimeRecoveryJournal(path: path(replaced ? "republished.json" : "rewritten.json"),
                                         codec: JournalFormat.singleRequest(version: 2))
    let request = try journal.begin(target.lifetime, method: "same")
    if replaced {
        let pending = try Data(contentsOf: journal.path)
        try pending.write(to: journal.path, options: .atomic)
    } else {
        try require(try journal.finish(request, outcome: .confirmed, receipt: ["ackId": "old"]))
        try require(try journal.current(request, lifetime: target.lifetime))
        let old = try String(contentsOf: journal.path, encoding: .utf8)
        let newer = old.replacingOccurrences(of: "old", with: "new")
        try require(old != newer)
        let writer = try FileHandle(forWritingTo: journal.path)
        try writer.write(contentsOf: Data(newer.utf8))
        try writer.close()
    }
    let replacement = try Data(contentsOf: journal.path)
    try require(try !journal.current(request, lifetime: target.lifetime))
    try require(try !journal.finish(request, outcome: .confirmed, receipt: ["ackId": "stale"]))
    try require(try !journal.finish(request))
    try require(try Data(contentsOf: journal.path) == replacement)
}
// A failed unlink is not a completed request. Run without elevated
// privileges so ordinary directory permissions can model the failure.
if geteuid() != 0 {
    let directory = path("read-only")
    let journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("pending.json"),
                                         codec: JournalFormat.singleRequest(version: 2))
    let request = try journal.begin(target.lifetime, method: "status")
    try require(try journal.finish(request, outcome: .confirmed, receipt: ["ackId": "verified"]))
    let before = try Data(contentsOf: journal.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
    do { _ = try journal.finish(request); fatalError("retired read-only receipt") } catch {}
    try require(try journal.current(request, lifetime: target.lifetime))
    try require(try Data(contentsOf: journal.path) == before)
}
let malformedJournal = RuntimeRecoveryJournal(path: path("malformed.json"), codec: JournalFormat.singleRequest(version: 2))
let contents = try Data(contentsOf: malformedJournal.path)
do { try malformedJournal.prepare(target.lifetime); fatalError("retired malformed journal") }
catch BackendStorageError.malformed {}
try require(try Data(contentsOf: malformedJournal.path) == contents)
let oversized = VersionedDocumentStore(path: path("huge.json"), versions: 1...2, quarantineCorrupt: true)
do { _ = try oversized.load(); fatalError("quarantined future preferences") }
catch BackendStorageError.oversizedVersion {}
do { try oversized.save([:]); fatalError("overwrote future preferences") }
catch BackendStorageError.oversizedVersion {}
try verifyVersions()
let broken = VersionedDocumentStore(path: path("broken.json"), versions: 1...2, quarantineCorrupt: true)
try require(try broken.load() == nil)
for invalid in ["true", "1.0", "-1", "null", #""1""#] {
    let document = try BackendFiles.json(Data("{\"schemaVersion\":\(invalid)}".utf8))
    do { _ = try BackendFiles.schemaVersion(document); fatalError("accepted invalid schema") }
    catch BackendStorageError.malformed {}
}
let store = ProfileStore(root: path("profiles"), versions: 1...2, payloadKey: "settings",
                         slugLength: 24, payloadVersion: ("stateVersion", 2)) { payload, _ in payload }
let rows = try store.list()
try require(rows.count == 8)
// Python str.strip() leaves U+200B in the hashed name, but trims C0 separators.
let leading = try store.load("\u{200b}Base")
try require((leading["settings"] as? [String: Int])?["value"] == 2)
_ = try store.save("\u{1c}\u{85}Base\u{200b}\u{3000}\u{1f}", payload: ["value": 4])
_ = try store.delete("\u{200b}Base")
try require(rows.contains { $0["newerPayloadVersion"] as? String == "3" })
let legacyName = "Cafe\u{301}"
let record = try store.load(legacyName)
try require((record["settings"] as? [String: Int])?["value"] == 1)
try require((record["shortcuts"] as! NSDictionary) == (inputs["shortcuts"] as! NSDictionary))
_ = try store.save(legacyName, payload: ["value": 10], shortcuts: ["_layoutVersion": 1])
_ = try store.save("Café", payload: ["value": 20])
do { _ = try store.delete("future"); fatalError("deleted nested future profile") }
catch BackendStorageError.unsupportedVersion(3) {}
_ = try store.save("malformed", payload: ["value": 30], shortcuts: ["_layoutVersion": 2])
let opaque = store.path("opaque").deletingPathExtension().lastPathComponent
let exported = try store.manageNewer(action: "export", identifier: opaque)
try require(Data(base64Encoded: exported["profileBytes"] as! String) == Data(contentsOf: store.path("opaque")))
_ = try store.manageNewer(action: "copy", identifier: opaque, name: "archive")
do { _ = try store.manageNewer(action: "copy", identifier: opaque, name: "Café"); fatalError("clobbered profile") }
catch let error as NSError { try require(error.code == EEXIST) }
_ = try store.manageNewer(action: "copy", identifier: opaque, name: "remove")
let remove = store.path("remove").deletingPathExtension().lastPathComponent
_ = try store.manageNewer(action: "delete", identifier: remove)
try require(!FileManager.default.fileExists(atPath: store.path("remove").path))
let wide = ProfileStore(root: path("wide"), versions: 1...2, payloadKey: "settings",
                        payloadVersion: ("stateVersion", 2), quarantineCorrupt: true) { payload, _ in payload }
do { _ = try wide.load("wide"); fatalError("read oversized version") }
catch BackendStorageError.oversizedVersion {}
do { _ = try wide.save("wide", payload: [:]); fatalError("overwrote oversized version") }
catch BackendStorageError.oversizedVersion {}
do { _ = try wide.delete("wide"); fatalError("deleted oversized version") }
catch BackendStorageError.oversizedVersion {}
print("swift_backend_state_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-state-") as directory:
    root = Path(directory)
    for bundle, identifier in (("Sample", "org.example.Fixture"), ("Decoy", "other")):
        contents = root / (bundle + ".app") / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "MacOS/Sample").touch()
        (contents / "Info.plist").write_text(
            f"<plist><dict><key>CFBundleIdentifier</key><string>{identifier}</string></dict></plist>"
        )
    single = FixtureCodec(True, 5)
    multi = FixtureCodec(False, 3)
    first = RuntimeRecoveryJournal(root / "single.json", single, RuntimeError)
    second = RuntimeRecoveryJournal(root / "multi.json", multi, RuntimeError)
    lifetime = ProcessLifetime(12, "token-a")
    first.begin(lifetime, "old-mutation")
    second.begin(lifetime, "old-mutation", "old-id")
    shortcuts = {
        "_layoutVersion": 9,
        "toggle": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"},
        "futureRow": {"future": 4},
        "invalid": {"keyCode": True, "modifiers": 0, "keyLabel": "no"},
    }
    (root / "inputs.json").write_text(json.dumps({
        "identity": process_identity(os.getpid(), 2) if sys.platform == "darwin" else None,
        "single": single.version, "multi": multi.version, "shortcuts": normalize_shortcut_map(shortcuts),
    }))
    def settings(version):
        return VersionedDocumentStore(root / "settings.json", schema_version=version,
                                      defaults=dict, normalize=lambda raw, _: raw)
    settings(1).save({"enabled": True})
    (root / "broken.json").write_bytes(b"{broken")
    future = b'{"schemaVersion":3,"opaque":1}'
    (root / "future.json").write_bytes(future)
    store = ProfileStore(root / "profiles", schema_version=2, compatibility_floor=1, slug_length=24,
                         payload_key="settings", payload_version_key="stateVersion", payload_schema_version=2,
                         normalize_payload=lambda payload, _: payload, prepare_save_payload=lambda payload: payload)
    for index, name in enumerate(("Café", "Cafe\u0301", "malformed", "future")):
        store.save(name, {"value": index})
        path = store.path(name)
        raw = json.loads(path.read_bytes())
        if index == 1:
            raw.update(shortcuts=shortcuts, schemaVersion=1)
        elif index == 2:
            raw.update(shortcuts={**shortcuts, "_layoutVersion": True})
        elif index == 3:
            raw.update(stateVersion=3)
        path.write_text(json.dumps(raw))
    for value, name in enumerate(("Base", "\u200bBase", "Base\u200b"), 1):
        store.save(name, {"value": value})
    plain = store.path("Base").read_bytes()
    opaque = (b'{\r\n  "schemaVersion": 77, "name": "opaque", "other": [true, "comma, \\" quote", '
              b'{"precise": 4.1234567890123456789, "name":"Nested"}]\r\n}\r\n')
    store.path("opaque").write_bytes(opaque)
    old_shortcuts = json.dumps(shortcuts).encode()
    old_record = store.path("Cafe\u0301")
    opaque_shortcuts = old_shortcuts.replace(b'"future": 4', b'"future": 4.0000000000000000001')
    old_record.write_bytes(old_record.read_bytes().replace(old_shortcuts, opaque_shortcuts))
    (root / "malformed.json").write_bytes(b'{"pid":33,"identity":"known","method":"old",}')
    huge = 2**64 + 1
    huge_bytes = json.dumps({"schemaVersion": huge}).encode()
    (root / "huge.json").write_bytes(huge_bytes)
    wide = ProfileStore(root / "wide", schema_version=2, compatibility_floor=1, payload_key="settings",
                        payload_version_key="stateVersion", payload_schema_version=2,
                        normalize_payload=lambda payload, _: payload, prepare_save_payload=lambda payload: payload)
    wide.save("wide", {})
    wide_bytes = json.dumps({**json.loads(wide.path("wide").read_bytes()), "stateVersion": huge}).encode()
    wide.path("wide").write_bytes(wide_bytes)
    main = root / "main.swift"
    main.write_text(HARNESS)
    binary = root / "StateProbe"
    subprocess.run([
        "swiftc", "-swift-version", "6", *LINUX_FLAGS, ROOT / "Sources/Core/Runtime/TrainerTargetExecutable.swift",
        "-package-name", "MacGamingTrainer", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Core/Runtime/BackendWire.swift",
        *sorted((ROOT / "Sources/Backend/State").glob("*.swift")),
        ROOT / "tests/fixtures/swift/RuntimeLifecycle.swift",
        ROOT / "tests/fixtures/swift/BootstrapPipeProbe.swift", main, "-o", binary,
    ], check=True, timeout=90)
    launch_worker_fixture(
        [sys.executable, "-I", "-S", str(ROOT / "tests/fixtures/reference_fixture/worker_storage.py"),
         "versions", str(binary)], cwd=root, check=True, journey="native.swift_storage_versions",
        budgets={"native.swift_storage_versions": 15.0},
    )
    # A Python read pauses after observing the old bytes. The native handover
    # replaces the corrupt file before the old reader tries to quarantine it.
    race_preferences = VersionedDocumentStore(root / "race.json", schema_version=2, defaults=dict,
                                              normalize=lambda raw, _: raw, fallback_on_error=True)
    race_profiles = ProfileStore(root / "race", schema_version=2, compatibility_floor=1, payload_key="settings",
                                 normalize_payload=lambda payload, _: payload, prepare_save_payload=lambda payload: payload)
    stale = []
    for kind, target, read in (("preferences", race_preferences.path, race_preferences.load),
                               ("profiles", race_profiles.path("Test"), race_profiles.list)):
        target.parent.mkdir(exist_ok=True)
        target.write_text("{bad")
        read_text = Path.read_text
        def handover(path, *args, **kwargs):
            previous = read_text(path, *args, **kwargs)
            if path == target:
                launch_worker_fixture([str(binary), str(root), kind], journey="native.swift_backend_state",
                               budgets={"native.swift_backend_state": 15.0}, check=True)
            return previous
        with patch.object(Path, "read_text", handover):
            read()
        if not target.exists() or json.loads(target.read_text())["schemaVersion"] != 2:
            stale.append(kind)
    assert not stale, f"quarantined the replacement: {stale}"
    launch_worker_fixture([str(binary), str(root)], journey="native.swift_backend_state",
                   budgets={"native.swift_backend_state": 15.0}, check=True)
    assert (root / "huge.json").read_bytes() == huge_bytes
    assert wide.path("wide").read_bytes() == wide_bytes
    assert wide.list()[0]["newerPayloadVersion"] == str(huge)
    for journal in (first, second):
        assert journal.describe()["outcome"] == "unknown"
        assert journal.describe()["method"] == "swift-mutation"
        assert journal.describe(ProcessLifetime(12, "other")) is not None
        assert journal.describe(ProcessLifetime(12, "replacement")) is None
    assert settings(2).load() == {"enabled": False, "schemaVersion": 2}
    assert (root / "future.json").read_bytes() == future
    assert len(list(root.glob("broken.json.corrupt-*"))) == 1
    assert store.path("Base").read_bytes() == plain
    assert not store.path("\u200bBase").exists()
    assert store.load("Base\u200b")["settings"] == {"value": 4}
    assert store.load("Café")["settings"] == {"value": 20}
    assert store.load("Cafe\u0301")["settings"] == {"value": 10}
    assert json.loads(store.path("Cafe\u0301").read_bytes())["shortcuts"] == shortcuts
    assert json.loads(store.path("malformed").read_bytes())["shortcuts"] == {**shortcuts, "_layoutVersion": True}

    assert opaque_shortcuts in old_record.read_bytes()
    assert store.path("opaque").read_bytes() == opaque
    copy_id = store.path("archive").stem
    assert b64decode(store.manage_newer("export", copy_id)["profileBytes"]) == opaque.replace(b'"opaque"', b'"archive"')
