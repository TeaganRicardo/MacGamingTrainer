"""Exercise the unified App's Swift routes with quiet, synthetic packaged peers."""
import json
import os
from pathlib import Path
import re
import tempfile

from macos_fixture_policy import FixtureWorker, launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint
from generate_game_binding import descriptor_source
from product_support import load_selection

MGT_PLATFORM = "macos"

HARNESS = r'''
let args = CommandLine.arguments
if args.count == 4 && args[2] == "--game" {
    let module = descriptors.first { $0.id == args[3] }!
    precondition(URL(fileURLWithPath: args[1]).deletingLastPathComponent().lastPathComponent == module.id)
    let identity = BackendProtocolExpectation(gameID: module.id,
        hostProtocolVersion: module.expectedHostProtocolVersion,
        moduleProtocolVersion: module.expectedModuleProtocolVersion)
    // This synthetic peer deliberately mutates otherwise valid receipts.
    // Keep its raw test envelope local rather than exposing it in transport.
    func fixtureEnvelope(_ id: String, ok: Bool) -> [String: Any] {
        ["id": id, "type": "result", "ok": ok, "gameID": identity.gameID,
         "protocolVersion": identity.hostProtocolVersion,
         "moduleProtocolVersion": identity.moduleProtocolVersion]
    }
    func emit(_ message: [String: Any]) throws {
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: message) + Data([10]))
    }
    var refusedID: String?
    while let line = readLine() {
        let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
        let id = request["id"] as! String
        let command = request["command"] as! String
        if command == "missing" { continue }
        if command == "mismatch" {
            var wrong = fixtureEnvelope("PRIVATE-request-id", ok: true)
            wrong["result"] = [:] as [String: Any]
            try emit(wrong)
            wrong["id"] = id
            wrong["gameID"] = "PRIVATE-game-id"
            try emit(wrong)
            continue
        }
        if let previous = refusedID {
            // Contradict a settled refusal while another request is in flight.
            var late = fixtureEnvelope(previous, ok: true)
            late["result"] = ["value": "PRIVATE-late"]
            try emit(late)
            refusedID = nil
        }
        if command == "refuse" || command == "uncertain" {
            var reply = fixtureEnvelope(id, ok: false)
            // A refusal's identifier code is recorded. A code that is not an
            // identifier is replaced, even when it starts like one.
            let code = command == "refuse" ? "fixture_refused" : "fixture_code\nPRIVATE-code"
            reply["error"] = ["code": code, "presentation": "PRIVATE-label",
                "diagnostic": "PRIVATE-detail", "arguments": ["PRIVATE-argument"],
                "recoveryPath": "/PRIVATE-save", "outcomeUnknown": command == "uncertain"]
            reply["state"] = ["value": "PRIVATE-state"]
            try emit(reply)
            if command == "refuse" { refusedID = id }
        } else {
            var reply = fixtureEnvelope(id, ok: true)
            reply["result"] = ["value": "PRIVATE-result"]
            try emit(reply)
        }
    }
    return
}

let requestedLocale = args[args.firstIndex(of: "-AppleLocale")! + 1]
precondition(Locale.current.region?.identifier == String(requestedLocale.suffix(2)))
precondition(Locale.preferredLanguages.first?.hasPrefix(String(requestedLocale.prefix(2))) == true)

let root = URL(fileURLWithPath: args[1])
let contents = root.appendingPathComponent("App/Contents")
func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(6)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), "request or shutdown did not settle")
}
for descriptor in descriptors {
    let helper = contents.appendingPathComponent("Helpers/\(descriptor.id)-worker")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: args[2]), to: helper)
    let sink = TrainerLogSink(gameID: descriptor.id, homeDirectory: root)
    sink.targetLifetimeChanged(running: true, identity: .init(
        processName: "Fixture", bundleIdentifier: "test.fixture", processIdentifier: 42))
    func run(_ commands: [String]) throws {
        let session = TrainerBackendSession(bundledFor: descriptor, contentsURL: contents)
        try session.start(descriptor: descriptor, applyPayload: { _ in }, resetGameState: {},
            log: { sink.append($0) }, backendLog: { sink.append($0, source: "BACKEND") },
            unscopedBackendLog: { sink.appendUnscopedBackend($0) })
        for command in commands {
            var done: Bool?
            session.send(command, params: ["value": "PRIVATE-param"], operation: "PRIVATE-operation",
                operationArguments: ["PRIVATE-title"], announceSuccess: false,
                timeout: command == "missing" ? 0.15 : 5, requiresTrustedTarget: false,
                started: { if command == "retired" { session.invalidateTargetObservation() } },
                completion: { done = $0 })
            if command == "missing" {
                // The timeout also cancels this queued request. It was never dispatched.
                session.send("unsent", operation: "ignored", started: { preconditionFailure("unexpected dispatch") })
            }
            wait { done != nil }
            if command == "hello" {
                let log = sink.exportSnapshot().logs["backend.log"]!
                precondition(log.contains(" BACKEND RequestOutcome "), "missing outcome before shutdown")
            }
            precondition(done == ["hello", "status", "retired"].contains(command))
        }
        session.stop()
        wait { !session.isStarted }
        session.flushDiagnostics()
    }
    try run(["hello", "refuse", "status", "uncertain", "retired", "missing"])
    try run(["mismatch"])
    let exported = sink.exportSnapshot().logs
    for name in ["host.log", "backend.log"] {
        let file = sink.currentSessionURL()!.appendingPathComponent(name)
        let persisted = try String(contentsOf: file, encoding: .utf8)
        precondition(exported[name] == persisted)
    }
}
'''

selection = load_selection("all")
routes = [module for module in selection.modules if module.id in selection.swift_ids]
assert routes
with tempfile.TemporaryDirectory(prefix="mgt-request-outcomes-") as tmp:
    root = Path(tmp)
    declarations = ["import Foundation"]
    for module in routes:
        declarations.append(f"enum {module.frontend.module_type} {{}}")
        declarations.append(descriptor_source(module, swift_worker=True))
    descriptors = ", ".join(f"{module.frontend.module_type}.descriptor" for module in routes)
    source = root / "Harness.swift"
    source.write_text("\n".join(declarations) + main_actor_entrypoint(f"let descriptors = [{descriptors}]\n" + HARNESS))
    host = root / "Harness"
    build_offline_fixture("backend_request_outcomes", harness_sources=[source], output=host)

    def outcomes(log):
        return [json.loads(line.split(" RequestOutcome ", 1)[1])
                for line in log.splitlines() if " RequestOutcome " in line]

    for language, locale in (("en", "en_US"), ("zh-Hans", "zh_CN")):
        home = root / locale
        contents = home / "App/Contents"
        (contents / "Helpers").mkdir(parents=True)
        for module in routes:
            manifest = contents / f"Resources/Modules/{module.id}/module.json"
            manifest.parent.mkdir(parents=True)
            manifest.write_text(json.dumps({"id": module.id}))
        launch_fixture([str(host), str(home), FixtureWorker(str(host)),
                        "-AppleLanguages", f"({language})", "-AppleLocale", locale], check=True,
                       env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                       journey="native.backend_request_outcomes", provisional=True)

        for module in routes:
            directory = home / "Library/Application Support/MacGamingTrainer" / module.id
            bundle, = (directory / "sessions").iterdir()
            host_log = (bundle / "host.log").read_text()
            backend = (bundle / "backend.log").read_text()
            ids = dict(re.findall(r"request (\w+) · ([A-F0-9-]+)", host_log))
            assert re.search(r"queued unsent · [A-F0-9-]+", host_log), host_log
            # A failure records its command and code, so a session log says
            # which request failed and why without quoting the worker's text.
            expected = {"hello": ("success", None), "refuse": ("error", "fixture_refused"),
                        "status": ("success", None), "uncertain": ("unknown", "unrecognized"),
                        "missing": ("unknown", "backend_timeout"), "mismatch": ("unknown", "protocol_mismatch")}

            def record(name, outcome, code=None):
                value = {"request_id": ids[name], "command": name, "outcome": outcome}
                if code:
                    value["code"] = code
                return value

            records = outcomes(backend)
            print(locale, module.id, [(item["command"], item["outcome"], item.get("code")) for item in records])
            assert records == [record(name, *result) for name, result in expected.items()]
            assert all(backend.count(item["request_id"]) == 1 for item in records)
            unscoped = (directory / "trainer-host.log").read_text()
            assert outcomes(unscoped) == [record("retired", "success")]
            assert "PRIVATE-" not in backend + unscoped + host_log
