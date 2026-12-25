import Foundation
import XCTest
@testable import TrainerCore

final class GamePackLocationTests: XCTestCase {
    private struct RawCommandRow: Decodable {
        let name: String
        let timeoutSeconds: TimeInterval
        let requiresTrustedTarget: Bool
        let requiresTargetOwnership: Bool
        let supportsOfflineIntent: Bool
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func binariesDirectory() -> URL {
        #if os(macOS)
        return Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        return URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let dir = base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func stageStandaloneReferencePack(at packDir: URL, workerBinary: URL) throws -> GamePackManifest {
        let fm = FileManager.default
        try fm.createDirectory(at: packDir, withIntermediateDirectories: true)

        let workerRelPath = "worker/reference_fixture-worker"
        let workerDest = packDir.appendingPathComponent(workerRelPath)
        try fm.createDirectory(at: workerDest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: workerBinary, to: workerDest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workerDest.path)

        let fixtureRoot = repoRoot().appendingPathComponent("ContractFixtures/reference_module")
        let cmdURL = fixtureRoot.appendingPathComponent("commands.json")
        let commandRows = try JSONDecoder().decode([RawCommandRow].self, from: Data(contentsOf: cmdURL))
        let commands = commandRows.map {
            TrainerCommandRule(
                name: $0.name,
                timeoutSeconds: $0.timeoutSeconds,
                requiresTrustedTarget: $0.requiresTrustedTarget,
                requiresTargetOwnership: $0.requiresTargetOwnership,
                supportsOfflineIntent: $0.supportsOfflineIntent
            )
        }

        let resources: [(source: URL, destination: String)] = [
            (fixtureRoot.appendingPathComponent("frontend/Presentation/Localization/reference_fixture.en.json"),
             "reference_fixture.en.json"),
            (fixtureRoot.appendingPathComponent("frontend/Presentation/Localization/reference_fixture.zh-CN.json"),
             "reference_fixture.zh-CN.json"),
            (cmdURL, "commands.json"),
            (fixtureRoot.appendingPathComponent("frontend/Presentation/SidebarIcon.icns"), "SidebarIcon.icns"),
        ]

        let workerData = try Data(contentsOf: workerDest)
        let workerHash = try GamePackValidator.sha256Hex(of: workerData)
        var fileEntries: [GamePackManifest.FileEntry] = [
            GamePackManifest.FileEntry(path: workerRelPath, sha256: workerHash, bytes: Int64(workerData.count)),
        ]
        var resourcePaths: [String] = []
        for item in resources {
            let dest = packDir.appendingPathComponent(item.destination)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: item.source)
            try data.write(to: dest)
            let hash = try GamePackValidator.sha256Hex(of: data)
            fileEntries.append(GamePackManifest.FileEntry(
                path: item.destination,
                sha256: hash,
                bytes: Int64(data.count)
            ))
            resourcePaths.append(item.destination)
        }
        fileEntries.sort { $0.path < $1.path }
        resourcePaths.sort()

        let manifest = GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion,
            id: "reference_fixture",
            displayName: "Reference Fixture",
            packVersion: "1.0.0",
            moduleProtocolVersion: 1,
            hostProtocolRange: GamePackValidator.defaultCoreHostRange,
            requiredCoreCapabilities: ["file_channel_v1"],
            worker: GamePackManifest.WorkerBinary(
                path: workerRelPath,
                architectures: ["arm64", "x86_64"],
                sha256: workerHash,
                signingIdentifier: "com.gao.macgamingtrainer.reference-fixture.reference_fixture-worker"
            ),
            targetApplication: GamePackManifest.TargetApplication(
                processName: "Reference Fixture Target",
                bundleIdentifier: "com.example.macgamingtrainer.reference_fixture"
            ),
            steamAppId: nil,
            saveManagement: GamePackManifest.SaveManagement(
                roots: [GamePackManifest.SaveRoot(id: "main", path: "~/ReferenceFixture/Saves", include: ["Slot1.json"])],
                hotBackup: true,
                restorePolicy: "hotPreferred",
                stagedRestore: true
            ),
            supportedBuild: nil,
            capabilities: GamePackManifest.HostCapabilities(
                recoversLostOutcomes: false,
                quitResetSettingsPaths: [],
                presentationKeyPrefix: "referenceFixture.",
                sidebarIconResource: "SidebarIcon.icns"
            ),
            commands: commands,
            resources: resourcePaths,
            files: fileEntries
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var encoded = try encoder.encode(manifest)
        encoded.append(10)
        try encoded.write(to: packDir.appendingPathComponent(GamePackManifest.fileName))
        return manifest
    }

    @MainActor
    func testStandalonePackLocationResolvesResourcesStringsAndWorker() async throws {
        let workerBinary = binariesDirectory().appendingPathComponent("reference_fixture-worker")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: workerBinary.path),
            "Missing reference_fixture-worker at \(workerBinary.path)"
        )

        let temp = try makeTempDirectory(prefix: "mgt-pack-loc-standalone-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let packDir = temp.appendingPathComponent("external-pack", isDirectory: true)
        let manifest = try stageStandaloneReferencePack(at: packDir, workerBinary: workerBinary)

        let location = try GamePackLocation.loadStandalonePack(at: packDir)
        let canonicalPack = packDir.resolvingSymlinksInPath()
        XCTAssertEqual(location.moduleID, "reference_fixture")
        XCTAssertEqual(location.rootURL, canonicalPack)
        XCTAssertEqual(location.manifestURL, canonicalPack.appendingPathComponent("pack.json"))
        XCTAssertEqual(location.workerExecutableURL, canonicalPack.appendingPathComponent("worker/reference_fixture-worker"))
        XCTAssertEqual(location.manifest, manifest)

        // Declared resources resolve through GamePackLocation and TrainerModuleResources.
        XCTAssertEqual(
            location.resourceURL(relativePath: "commands.json"),
            canonicalPack.appendingPathComponent("commands.json")
        )
        XCTAssertEqual(
            TrainerModuleResources.url(in: location, relativePath: "reference_fixture.en.json"),
            canonicalPack.appendingPathComponent("reference_fixture.en.json")
        )
        XCTAssertNotNil(TrainerModuleResources.data(in: location, relativePath: "SidebarIcon.icns"))
        let enObject = try XCTUnwrap(TrainerModuleResources.jsonObject(in: location, relativePath: "reference_fixture.en.json"))
        XCTAssertNotNil(enObject["entries"])

        // Non-resource pack entries and traversal attempts are refused.
        for badPath in [
            "pack.json",
            "worker/reference_fixture-worker",
            "../external-pack/commands.json",
            "/etc/passwd",
            "a\\commands.json",
            "does_not_exist.json",
            "",
        ] {
            XCTAssertNil(location.resourceURL(relativePath: badPath), badPath)
            XCTAssertNil(TrainerModuleResources.data(in: location, relativePath: badPath), badPath)
        }

        // String table loads exclusively from packLocation without Bundle.main or MGT_MODULE_RESOURCES_ROOT.
        let stringTable = TrainerModuleStringTable(packLocation: location)
        XCTAssertTrue(stringTable.hasKey("referenceFixture.metric.gold"))
        XCTAssertEqual(stringTable.string("referenceFixture.metric.gold", language: .en), "Gold")
        XCTAssertEqual(stringTable.string("referenceFixture.metric.gold", language: .zhCN), "金币")
        XCTAssertEqual(
            stringTable.string("referenceFixture.error.failed", language: .en, arguments: ["Game", "7"]),
            "Fixture request failed (Game, 7)."
        )

        // A declared resource replaced after opening the pack must not resolve
        // through a symlink (not merely fail the undeclared-resource guard).
        let outsideFile = temp.appendingPathComponent("secret.json")
        try Data("{}".utf8).write(to: outsideFile)
        let commandsFile = packDir.appendingPathComponent("commands.json")
        let commandsBytes = try Data(contentsOf: commandsFile)
        try FileManager.default.removeItem(at: commandsFile)
        try FileManager.default.createSymbolicLink(at: commandsFile, withDestinationURL: outsideFile)
        XCTAssertNil(location.resourceURL(relativePath: "commands.json"))
        XCTAssertNil(TrainerModuleResources.data(in: location, relativePath: "commands.json"))
        XCTAssertThrowsError(try GamePackLocation.loadStandalonePack(at: packDir)) { error in
            XCTAssertEqual(error as? GamePackValidationError, .symlinkRejected("commands.json"))
        }

        // Restore valid clean pack before launching worker.
        try FileManager.default.removeItem(at: commandsFile)
        try commandsBytes.write(to: commandsFile)
        let verifiedLocation = try GamePackLocation.loadStandalonePack(at: packDir)
        let descriptor = try verifiedLocation.makeDescriptor()
        let admissionTable = try verifiedLocation.makeCommandAdmissionTable()
        XCTAssertEqual(descriptor.id, "reference_fixture")

        // Stage save slot in disposable HOME to verify save_editor_open uses pack.json localization.
        let homeDir = temp.appendingPathComponent("home", isDirectory: true)
        let saveDir = homeDir.appendingPathComponent("ReferenceFixture/Saves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try Data(#"{"formatVersion":1,"gold":77}"#.utf8).write(to: saveDir.appendingPathComponent("Slot1.json"))

        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["HOME=\(homeDir.path)", "CFFIXED_USER_HOME=\(homeDir.path)", verifiedLocation.workerExecutableURL.path],
            forceKillDelay: 0.2
        )
        let client = BackendClient(process: process)
        defer { client.stop() }

        var replies: [BackendReply] = []
        var mismatches: [BackendFailure] = []
        var clientErrors: [BackendFailure] = []
        var stderrLines: [String] = []
        var terminatedStatus: Int32?

        try client.start(
            scriptURL: verifiedLocation.manifestURL,
            requirement: descriptor.protocolRequirement,
            onRequestStarted: { _, _ in },
            onReply: { replies.append($0) },
            onProtocolMismatch: { mismatches.append($0) },
            onStderr: { stderrLines.append($0) },
            onLog: { _ in },
            onTermination: { status, _ in terminatedStatus = status },
            onClientError: { failure, _ in clientErrors.append(failure) }
        )

        var helloOK: Bool?
        client.sendHello { helloOK = $0 }
        let helloDeadline = Date().addingTimeInterval(5.0)
        while Date() < helloDeadline, helloOK == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(helloOK, true, "stderr=\(stderrLines) mismatches=\(mismatches) errors=\(clientErrors)")

        func sendAndWait(_ command: String, params: [String: Any] = [:]) async throws -> BackendReply {
            let previousCount = replies.count
            var done: Bool?
            client.send(
                command,
                body: .legacy(params),
                operation: command,
                timeout: admissionTable.rule(for: command)?.timeout ?? 6.0,
                completion: { done = $0 }
            )
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline, done == nil {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(done, true, "command=\(command) errors=\(clientErrors) stderr=\(stderrLines)")
            XCTAssertGreaterThan(replies.count, previousCount)
            return replies[previousCount]
        }

        let statusReply = try await sendAndWait("status")
        XCTAssertTrue(statusReply.success)
        let connectReply = try await sendAndWait("connect")
        XCTAssertTrue(connectReply.success)
        let goldReply = try await sendAndWait("set_gold", params: ["value": 77])
        XCTAssertTrue(goldReply.success)
        let observedGold = (goldReply.result?["gold"] as? Int) ?? (goldReply.state?["gold"] as? Int)
        XCTAssertEqual(observedGold, 77)

        let editorReply = try await sendAndWait(
            "save_editor_open",
            params: ["source": ["rootId": "main", "relativePath": "Slot1.json"], "language": "zh-CN"]
        )
        XCTAssertTrue(editorReply.success)
        let domains = try XCTUnwrap(editorReply.result?["domains"] as? [[String: Any]])
        XCTAssertEqual(domains.first?["id"] as? String, "inventory")
        XCTAssertEqual(domains.first?["title"] as? String, "物品栏")

        XCTAssertTrue(mismatches.isEmpty)
        XCTAssertTrue(clientErrors.isEmpty)

        client.stop()
        let stopDeadline = Date().addingTimeInterval(3.0)
        while Date() < stopDeadline, (client.isStarted || terminatedStatus == nil) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(client.isStarted)
    }

    func testBundledPackLocationResolvesPathsAndRefusesSymlinkOrProjection() throws {
        let temp = try makeTempDirectory(prefix: "mgt-pack-loc-bundled-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let contents = temp.appendingPathComponent("App.app/Contents", isDirectory: true)
        let helpers = contents.appendingPathComponent("Helpers", isDirectory: true)
        let moduleDir = contents.appendingPathComponent("Resources/Modules/sample_mod", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: moduleDir, withIntermediateDirectories: true)

        let regularLocale = moduleDir.appendingPathComponent("sample.en.json")
        try Data(#"{"entries":{"sample.title":"Title"}}"#.utf8).write(to: regularLocale)
        let outside = temp.appendingPathComponent("outside.json")
        try Data(#"{"secret":true}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: moduleDir.appendingPathComponent("linked.json"),
            withDestinationURL: outside
        )

        let bundled = GamePackLocation.bundled(moduleID: "sample_mod", contentsURL: contents)
        XCTAssertEqual(bundled.moduleID, "sample_mod")
        XCTAssertEqual(bundled.workerExecutableURL, contents.appendingPathComponent("Helpers/sample_mod-worker"))
        XCTAssertEqual(bundled.manifestURL, contents.appendingPathComponent("Resources/Modules/sample_mod/module.json"))
        XCTAssertEqual(bundled.rootURL, moduleDir)
        XCTAssertNil(bundled.manifest)
        XCTAssertEqual(bundled.resourceURL(relativePath: "sample.en.json"), regularLocale.resolvingSymlinksInPath())
        XCTAssertNil(bundled.resourceURL(relativePath: "linked.json"))
        XCTAssertNil(bundled.resourceURL(relativePath: "../escape"))

        XCTAssertThrowsError(try bundled.makeDescriptor()) { error in
            guard case GamePackValidationError.unreadableManifest = error else {
                return XCTFail("Expected .unreadableManifest, got \(error)")
            }
        }
        XCTAssertThrowsError(try bundled.makeCommandAdmissionTable()) { error in
            guard case GamePackValidationError.unreadableManifest = error else {
                return XCTFail("Expected .unreadableManifest, got \(error)")
            }
        }

        let badIDLocation = GamePackLocation.bundled(moduleID: "../escape", contentsURL: contents)
        XCTAssertNil(badIDLocation.resourceURL(relativePath: "sample.en.json"))
    }
}
