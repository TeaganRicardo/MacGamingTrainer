"""Verify real Host ownership and save browsing with disposable locks and workers."""

MGT_PLATFORM = "macos"

from pathlib import Path
import shutil
import subprocess
import tempfile

from fixture_budgets.core_runtime import JOURNEY_BUDGETS
from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
assert SWIFTC and PYTHON, "swiftc and python3 are required for the Host ownership fixture"

WORKER = r'''
import json
from pathlib import Path
import sys

for line in sys.stdin:
    request = json.loads(line)
    command = request["command"]
    with Path(__file__).with_suffix(".requests").open("a") as trace:
        trace.write(command + "\n")
    result = {}
    if command == "core.save.list":
        result["snapshots"] = [{"id": "fixture-save", "name": "Disposable save"}]
    print(json.dumps({
        "type": "result", "id": request["id"], "ok": True, "result": result,
        "protocolVersion": 1, "moduleProtocolVersion": 1, "gameID": sys.argv[-1],
    }), flush=True)
'''

HARNESS = r'''
import Foundation
import SwiftUI

@MainActor final class FixtureModel: TrainerHostModel {
    let session: TrainerBackendSession
    let connected = false
    let statusTitle = TrainerTextToken(key: "fixture")
    let connectionDetailText = TrainerTextToken(key: "fixture")
    var hostActionsEnabled: Bool { !session.currentStatus.busy }

    init(session: TrainerBackendSession) { self.session = session }
    func connectFromHost(reason: TrainerHostConnectReason) {
        session.send("connect", operation: "fixture.connect")
    }
    func disconnectFromHost() { fatalError("the fixture never connects to a process") }
    func refreshFromHost() { session.send("status", operation: "fixture.status") }
    func backendPayloadTarget(_ payload: [String: Any]) -> TrainerBackendPayloadTarget { .independent }
}

enum FixtureModule: TrainerGameModule {
    static let descriptor = GameModuleDescriptor(
        id: "ownership-fixture", displayName: "Ownership Fixture",
        targetProcessName: "MGT Synthetic Ownership Fixture",
        targetBundleIdentifier: "test.ownership.game",
        expectedHostProtocolVersion: 1, expectedModuleProtocolVersion: 1,
        supportsSaveManagement: true
    )
    static let presentation = TrainerGamePresentation()

    static func makeModel(services: TrainerModuleServices) -> FixtureModel {
        FixtureModel(session: services.session)
    }
    static func makeContent(model: FixtureModel) -> some View { EmptyView() }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

@main struct FixtureMain {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let python = URL(fileURLWithPath: CommandLine.arguments[2])
        let script = root.appendingPathComponent("worker.py")
        let trace = script.deletingPathExtension().appendingPathExtension("requests")

        func makeContext(_ directory: URL) -> TrainerGameContext<FixtureModule> {
            let client = BackendClient(process: BackendProcess(executableURL: python))
            let session = TrainerBackendSession(client: client, acquireTargetOwnership: {
                try TrainerTargetOwnership.acquire(
                    directory: directory, processName: FixtureModule.descriptor.targetProcessName,
                    bundleIdentifier: FixtureModule.descriptor.targetBundleIdentifier
                )
            })
            return TrainerGameContext(session: session, backendScriptURL: script,
                logSink: TrainerLogSink(url: root.appendingPathComponent("host.log")))
        }
        func wait(_ predicate: () -> Bool, line: UInt = #line) {
            let deadline = Date(timeIntervalSinceNow: 5)
            while !predicate() && Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            precondition(predicate(), "fixture timed out at line \(line)")
        }
        func commands() -> [String] {
            (try? String(contentsOf: trace, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        }
        func verifyOffline(_ context: TrainerGameContext<FixtureModule>, issue: String) {
            wait { context.canOpenSaveManagementFromHost && !context.backendStatus.busy }
            let card = context.connectionStatusCard(onLaunch: { fatalError("sidebar dispatched launch without ownership") })
            precondition(!card.primaryActionEnabled)
            guard case .unavailable(_, let reason) = card.primaryActionOverride else {
                fatalError("missing unavailable reason")
            }
            precondition(reason.key == issue)
            let before = commands().count
            card.performPrimaryAction()
            card.onRefresh()
            context.performConnectionAction()
            for (command, trusted, exclusive) in [
                ("mutate", true, false), ("launch", false, true), ("save-intent", false, true),
            ] {
                var refusal: BackendFailure?
                context.session.send(command, operation: "fixture", requiresTrustedTarget: trusted,
                    requiresTargetOwnership: exclusive, failed: { refusal = $0 })
                precondition(refusal?.presentation == issue, "live request must fail at admission")
            }
            context.saveManager.refresh()
            wait { !context.saveManager.busy }
            precondition(context.saveManager.snapshots.map(\.id) == ["fixture-save"])
            precondition(commands().dropFirst(before).allSatisfy { $0.hasPrefix("core.save.") },
                         "the offline context sent a live command")
        }

        let occupied = root.appendingPathComponent("occupied")
        var owner: TrainerGameContext<FixtureModule>? = makeContext(occupied)
        let contender = makeContext(occupied)
        wait { owner?.canOpenSaveManagementFromHost == true && owner?.backendStatus.busy == false }
        precondition(owner?.connectionStatusCard(onLaunch: nil).primaryActionEnabled == true)
        owner?.performConnectionAction()
        wait { commands().contains("connect") && owner?.backendStatus.busy == false }
        verifyOffline(contender, issue: "host.liveSession.occupied")

        var stopped = false
        owner?.prepareForTermination { stopped = true }
        wait { stopped && owner?.session.isStarted == false }
        owner = nil
        let before = commands().filter { $0 == "connect" }.count
        contender.connectionStatusCard(onLaunch: nil).onRefresh()
        wait { commands().contains("status") && !contender.backendStatus.busy }
        let recoveredCard = contender.connectionStatusCard(onLaunch: nil)
        precondition(recoveredCard.primaryActionEnabled && contender.session.targetOwnershipIssue == nil)
        recoveredCard.performPrimaryAction()
        wait { commands().filter { $0 == "connect" }.count == before + 1 && !contender.backendStatus.busy }

        let unusable = root.appendingPathComponent("unusable")
        try Data("obstruction".utf8).write(to: unusable)
        let blocked = makeContext(unusable)
        verifyOffline(blocked, issue: "host.liveSession.lockUnavailable")
        try FileManager.default.removeItem(at: unusable)
        blocked.connectionStatusCard(onLaunch: nil).onRefresh()
        wait { blocked.connectionStatusCard(onLaunch: nil).primaryActionEnabled }
        contender.prepareForTermination {}
        blocked.prepareForTermination {}
        wait { !contender.session.isStarted && !blocked.session.isStarted }
        print("host_target_ownership_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-host-ownership-") as directory:
    fixture = Path(directory)
    source = fixture / "main.swift"
    binary = fixture / "host"
    source.write_text(HARNESS)
    (fixture / "worker.py").write_text(WORKER)
    compile_swift_test(harness_sources=[source], output=binary, swiftc=SWIFTC, cwd=ROOT)
    launch_fixture(
        [str(binary), directory, PYTHON], check=True,
        journey="native.host_target_ownership", budgets=JOURNEY_BUDGETS, cwd=ROOT,
    )


# A synthetic executable exercises the Hades I path probe without starting the game.
clang = shutil.which("clang")
assert clang, "clang is required for the synthetic process identity fixture"

with tempfile.TemporaryDirectory(prefix="mgt-target-process-") as temporary:
    temporary = Path(temporary)
    fixture_source = temporary / "fixture.c"
    fixture_source.write_text("#include <unistd.h>\nint main(void) { for (;;) sleep(1); }\n")
    target_executable = temporary / "Hades/Game.macOS.app/Contents/MacOS/Game.macOS"
    unrelated_executable = temporary / "Other/Game.macOS"
    for executable in (target_executable, unrelated_executable):
        executable.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run([clang, str(fixture_source), "-o", str(executable)], check=True)

    harness = r'''
import AppKit
import Foundation

@main struct FixtureMain {
    static func main() {
        let expectedPID = pid_t(Int32(CommandLine.arguments[1])!)
        let expectedRunning = CommandLine.arguments[2] == "true"
        let monitor = TrainerTargetProcessMonitor(
            processName: "Game.macOS",
            bundleIdentifier: "",
            executablePathSuffix: "Hades/Game.macOS.app/Contents/MacOS/Game.macOS"
        )
        precondition(monitor.isRunning == expectedRunning, "unexpected target presence")
        if expectedRunning {
            precondition(monitor.targetObservation.processIdentifier == expectedPID,
                         "monitor returned the wrong process identifier")
        }
    }
}
'''
    swift_source = temporary / "monitor.swift"
    swift_binary = temporary / "monitor"
    swift_source.write_text(harness)
    compile_swift_test(harness_sources=[swift_source], output=swift_binary, swiftc=SWIFTC, cwd=ROOT)

    for executable, expected in (
        (target_executable, "true"),
        (unrelated_executable, "false"),
    ):
        process = subprocess.Popen([str(executable)])
        try:
            launch_fixture(
                [str(swift_binary), str(process.pid), expected],
                check=True,
                journey='native.host_target_ownership', budgets=JOURNEY_BUDGETS,
                cwd=ROOT,
            )
        finally:
            process.terminate()
            process.wait(timeout=5)

print("host_target_process_monitor_ok: kernel path discovery and same-name rejection")
