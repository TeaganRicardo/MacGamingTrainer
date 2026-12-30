import Foundation
import XCTest
@testable import TrainerCore

final class GamePackManifestTests: XCTestCase {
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

    private func makeRule(
        _ name: String,
        timeout: TimeInterval = 6.0,
        trusted: Bool = false,
        ownership: Bool = false,
        offline: Bool = false
    ) -> TrainerCommandRule {
        TrainerCommandRule(
            name: name,
            timeoutSeconds: timeout,
            requiresTrustedTarget: trusted,
            requiresTargetOwnership: ownership,
            supportsOfflineIntent: offline
        )
    }

    private func loadCommands(from url: URL) throws -> [TrainerCommandRule] {
        let rows = try JSONDecoder().decode([RawCommandRow].self, from: Data(contentsOf: url))
        return rows.map {
            TrainerCommandRule(
                name: $0.name,
                timeoutSeconds: $0.timeoutSeconds,
                requiresTrustedTarget: $0.requiresTrustedTarget,
                requiresTargetOwnership: $0.requiresTargetOwnership,
                supportsOfflineIntent: $0.supportsOfflineIntent
            )
        }
    }

    private struct BuiltFixturePack {
        let packDirectory: URL
        let manifestURL: URL
        let manifest: GamePackManifest
        let jsonData: Data
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let dir = base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func stagePackDirectory(
        at packDir: URL,
        id: String = "reference_fixture",
        displayName: String = "Reference Fixture",
        packVersion: String = "1.0.0",
        moduleProtocolVersion: Int = 1,
        hostProtocolRange: GamePackManifest.ProtocolRange = GamePackValidator.defaultCoreHostRange,
        requiredCoreCapabilities: [String] = ["file_channel_v1"],
        workerRelPath: String = "worker/reference_fixture-worker",
        workerSourceURL: URL? = nil,
        architectures: [String] = ["arm64", "x86_64"],
        signingIdentifier: String? = nil,
        resourceMap: [(source: URL, destination: String)]? = nil,
        commands: [TrainerCommandRule]? = nil,
        capabilities: GamePackManifest.HostCapabilities = GamePackManifest.HostCapabilities(
            recoversLostOutcomes: false,
            quitResetSettingsPaths: [],
            presentationKeyPrefix: "referenceFixture.",
            sidebarIconResource: "SidebarIcon.icns"
        ),
        saveManagement: GamePackManifest.SaveManagement? = GamePackManifest.SaveManagement(
            roots: [GamePackManifest.SaveRoot(id: "main", path: "~/ReferenceFixture/Saves", include: ["Slot1.json"])],
            hotBackup: true,
            restorePolicy: "hotPreferred",
            stagedRestore: true
        ),
        supportedBuild: GamePackManifest.SupportedBuild? = nil,
        steamAppId: String? = nil
    ) throws -> BuiltFixturePack {
        let fm = FileManager.default
        try fm.createDirectory(at: packDir, withIntermediateDirectories: true)

        let workerDest = packDir.appendingPathComponent(workerRelPath)
        try fm.createDirectory(at: workerDest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let workerSourceURL {
            if fm.fileExists(atPath: workerDest.path) { try fm.removeItem(at: workerDest) }
            try fm.copyItem(at: workerSourceURL, to: workerDest)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workerDest.path)
        } else {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: workerDest)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workerDest.path)
        }

        let effectiveCommands: [TrainerCommandRule]
        if let commands {
            effectiveCommands = commands
        } else {
            let cmdURL = repoRoot().appendingPathComponent("ContractFixtures/reference_module/commands.json")
            effectiveCommands = try loadCommands(from: cmdURL)
        }

        let effectiveResources: [(source: URL, destination: String)]
        if let resourceMap {
            effectiveResources = resourceMap
        } else {
            let fixtureRoot = repoRoot().appendingPathComponent("ContractFixtures/reference_module")
            effectiveResources = [
                (fixtureRoot.appendingPathComponent("resources/Localization/reference_fixture.en.json"),
                 "reference_fixture.en.json"),
                (fixtureRoot.appendingPathComponent("resources/Localization/reference_fixture.zh-CN.json"),
                 "reference_fixture.zh-CN.json"),
                (fixtureRoot.appendingPathComponent("commands.json"), "commands.json"),
                (fixtureRoot.appendingPathComponent("resources/SidebarIcon.icns"), "SidebarIcon.icns"),
            ]
        }

        var fileEntries: [GamePackManifest.FileEntry] = []
        let workerData = try Data(contentsOf: workerDest)
        let workerHash = try GamePackValidator.sha256Hex(of: workerData)
        fileEntries.append(GamePackManifest.FileEntry(
            path: workerRelPath,
            sha256: workerHash,
            bytes: Int64(workerData.count)
        ))

        var resourceDestinations: [String] = []
        for item in effectiveResources {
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
            resourceDestinations.append(item.destination)
        }

        fileEntries.sort { $0.path < $1.path }
        resourceDestinations.sort()

        let manifest = GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion,
            id: id,
            displayName: displayName,
            packVersion: packVersion,
            moduleProtocolVersion: moduleProtocolVersion,
            hostProtocolRange: hostProtocolRange,
            requiredCoreCapabilities: requiredCoreCapabilities,
            worker: GamePackManifest.WorkerBinary(
                path: workerRelPath,
                architectures: architectures,
                sha256: workerHash,
                signingIdentifier: signingIdentifier ?? "com.gao.macgamingtrainer.\(id)-worker"
            ),
            targetApplication: GamePackManifest.TargetApplication(
                processName: "Reference Fixture Target",
                bundleIdentifier: "com.example.macgamingtrainer.\(id)"
            ),
            steamAppId: steamAppId,
            saveManagement: saveManagement,
            supportedBuild: supportedBuild,
            capabilities: capabilities,
            commands: effectiveCommands,
            resources: resourceDestinations,
            files: fileEntries
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(manifest)
        data.append(10)
        let manifestURL = packDir.appendingPathComponent(GamePackManifest.fileName)
        try data.write(to: manifestURL)
        return BuiltFixturePack(packDirectory: packDir, manifestURL: manifestURL, manifest: manifest, jsonData: data)
    }

    private func replaceFirstRegex(
        _ pattern: String,
        in text: String,
        with replacement: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        let range = text.range(of: pattern, options: .regularExpression)
        XCTAssertNotNil(range, "Pattern did not match: \(pattern)", file: file, line: line)
        guard let range else { return text }
        var copy = text
        copy.replaceSubrange(range, with: replacement)
        return copy
    }

    private func assertValidationError(
        _ expression: @autoclosure () throws -> Any,
        file: StaticString = #filePath,
        line: UInt = #line,
        verify: (GamePackValidationError) -> Void
    ) {
        do {
            _ = try expression()
            XCTFail("Expected GamePackValidationError", file: file, line: line)
        } catch let error as GamePackValidationError {
            verify(error)
        } catch {
            XCTFail("Unexpected error type \(type(of: error)): \(error)", file: file, line: line)
        }
    }

    func testCommandAdmissionTableRulesOverridesAndRefusals() throws {
        // Core rules are always present and cannot be suppressed.
        let bareTable = try TrainerCommandAdmissionTable(packCommands: [makeRule("status")])
        XCTAssertEqual(bareTable.rule(for: "hello")?.timeoutSeconds, 6.0)
        XCTAssertEqual(bareTable.rule(for: "hello")?.requiresTrustedTarget(connected: true), false)
        XCTAssertEqual(bareTable.rule(for: "core.runtime.recover_outcome")?.timeoutSeconds, 20.0)
        XCTAssertEqual(bareTable.rule(for: "core.runtime.recover_outcome")?.requiresTargetOwnership, true)
        XCTAssertEqual(bareTable.rule(for: "core.runtime.recover_outcome")?.requiresTrustedTarget(connected: false), false)

        let expectedCoreSave = [
            "core.save.list", "core.save.backup", "core.save.rename", "core.save.set_retention",
            "core.save.protect", "core.save.delete", "core.save.delete_leftover", "core.save.open_folder",
            "core.save.restore", "core.save.cancel_staged", "core.save.apply_staged",
        ]
        for name in expectedCoreSave {
            let rule = try XCTUnwrap(bareTable.rule(for: name), name)
            XCTAssertEqual(rule.timeoutSeconds, 15.0, name)
            XCTAssertFalse(rule.requiresTrustedTarget, name)
            XCTAssertFalse(rule.requiresTargetOwnership, name)
            XCTAssertFalse(rule.supportsOfflineIntent, name)
        }

        // Fail-closed on undeclared commands and rawValue conversion.
        XCTAssertNil(bareTable.rule(for: "undeclared_command"))
        XCTAssertNil(bareTable.rule(for: "load_profile"))
        XCTAssertNil(TrainerCommandRule(rawValue: "status"))

        // Shared defaults opt-in and pack override.
        let overriddenLoadProfile = makeRule("load_profile", timeout: 12.5, trusted: false, ownership: true, offline: false)
        let withDefaults = try TrainerCommandAdmissionTable(
            packCommands: [overriddenLoadProfile],
            includeSharedDefaults: true
        )
        XCTAssertEqual(withDefaults.rule(for: "diagnostics")?.timeoutSeconds, 6.0)
        XCTAssertEqual(withDefaults.rule(for: "save_editor_open")?.timeoutSeconds, 35.0)
        XCTAssertEqual(withDefaults.rule(for: "save_editor_close")?.timeoutSeconds, 10.0)
        XCTAssertEqual(withDefaults.rule(for: "save_editor_apply")?.timeoutSeconds, 30.0)
        XCTAssertEqual(withDefaults.rule(for: "load_profile"), overriddenLoadProfile)

        // Strict Decodable refuses extra/build-only fields like "controls".
        let dirtyRuleJSON = Data(
            #"{"name":"set_enabled","timeoutSeconds":6.0,"requiresTrustedTarget":true,"requiresTargetOwnership":true,"supportsOfflineIntent":true,"controls":[]}"#.utf8
        )
        XCTAssertThrowsError(try JSONDecoder().decode(TrainerCommandRule.self, from: dirtyRuleJSON))

        // Invalid names, reserved commands, duplicates, bad timeouts, and invalid offline intents fail closed.
        for badName in ["BadName", "with-dash", "has.dot", "123_abc", "trailing_", "double__underscore", ""] {
            XCTAssertThrowsError(try TrainerCommandAdmissionTable(packCommands: [makeRule(badName)]), badName) { error in
                XCTAssertEqual(error as? TrainerCommandAdmissionError, .invalidCommandName(badName))
            }
        }
        for reserved in ["hello", "core.save.list", "core.runtime.recover_outcome", "core.future"] {
            XCTAssertThrowsError(try TrainerCommandAdmissionTable(packCommands: [makeRule(reserved)]), reserved) { error in
                XCTAssertEqual(error as? TrainerCommandAdmissionError, .reservedCommand(reserved))
            }
        }
        XCTAssertThrowsError(try TrainerCommandAdmissionTable(packCommands: [makeRule("ping"), makeRule("ping")])) { error in
            XCTAssertEqual(error as? TrainerCommandAdmissionError, .duplicateCommand("ping"))
        }
        for badTimeout in [0.0, -5.0, Double.nan, Double.infinity, 1e-12, 86_400.1, 1e30] {
            XCTAssertFalse(makeRule("ping", timeout: badTimeout).isValid)
            XCTAssertThrowsError(
                try TrainerCommandAdmissionTable(packCommands: [makeRule("ping", timeout: badTimeout)]),
                "\(badTimeout)"
            ) { error in
                XCTAssertEqual(error as? TrainerCommandAdmissionError, .invalidTimeout("ping"))
            }
        }
        XCTAssertThrowsError(
            try TrainerCommandAdmissionTable(packCommands: [makeRule("offline_bad", trusted: false, offline: true)])
        ) { error in
            XCTAssertEqual(error as? TrainerCommandAdmissionError, .offlineIntentRequiresTrustedTarget("offline_bad"))
        }

        for allowedTimeout in [1e-9, 12.5, 86_400] {
            let rule = makeRule("ping", timeout: allowedTimeout)
            XCTAssertTrue(rule.isValid)
            let table = try TrainerCommandAdmissionTable(packCommands: [rule])
            XCTAssertEqual(table.rule(for: "ping")?.timeoutSeconds, allowedTimeout)
        }
        let unownedOffline = makeRule("offline_unowned", trusted: true, ownership: false, offline: true)
        XCTAssertFalse(unownedOffline.isValid)
        XCTAssertThrowsError(try TrainerCommandAdmissionTable(packCommands: [unownedOffline])) { error in
            XCTAssertEqual(error as? TrainerCommandAdmissionError, .offlineIntentRequiresTargetOwnership("offline_unowned"))
        }

        // Offline intent relaxes trust only while disconnected.
        let offlineRule = makeRule("toggle_god", timeout: 6.0, trusted: true, ownership: true, offline: true)
        XCTAssertTrue(offlineRule.offlineIntent(connected: false))
        XCTAssertFalse(offlineRule.offlineIntent(connected: true))
        XCTAssertFalse(offlineRule.requiresTrustedTarget(connected: false))
        XCTAssertTrue(offlineRule.requiresTrustedTarget(connected: true))

        // Load all 5 real commands.json files into TrainerCommandAdmissionTable.
        let commandFiles: [(id: String, url: URL, status: String)] = [
            ("reference_fixture", repoRoot().appendingPathComponent("ContractFixtures/reference_module/commands.json"), "status"),
            ("deadcells", repoRoot().appendingPathComponent("Modules/deadcells/commands.json"), "pack_status"),
            ("dave_the_diver", repoRoot().appendingPathComponent("Modules/dave_the_diver/commands.json"), "status"),
            ("hades", repoRoot().appendingPathComponent("Modules/hades/commands.json"), "status"),
            ("hades2", repoRoot().appendingPathComponent("Modules/hades2/commands.json"), "status"),
        ]
        for (id, url, status) in commandFiles {
            let rules = try loadCommands(from: url)
            XCTAssertFalse(rules.isEmpty, id)
            let table = try TrainerCommandAdmissionTable(packCommands: rules)
            XCTAssertNotNil(table.rule(for: status), id)
            if id == "deadcells" {
                XCTAssertNil(table.rule(for: "status"), id)
            }
            XCTAssertNotNil(table.rule(for: "hello"), id)
            XCTAssertNil(table.rule(for: "not_a_declared_command"), id)
        }
    }

    func testValidPackValidationAndProjectionWithDSStoreTolerance() throws {
        let temp = try makeTempDirectory(prefix: "mgt-pack-valid-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let packDir = temp.appendingPathComponent("reference_fixture.pack", isDirectory: true)
        let widerRange = GamePackManifest.ProtocolRange(
            minimum: MGTModuleManifestContract.minimumHostProtocolVersion,
            maximum: MGTModuleManifestContract.hostProtocolVersion + 2
        )
        let built = try stagePackDirectory(at: packDir, hostProtocolRange: widerRange)

        // Regular .DS_Store files anywhere in the pack directory are tolerated without appearing in files[].
        try Data([0, 1, 2, 3]).write(to: packDir.appendingPathComponent(".DS_Store"))
        try Data([4, 5]).write(to: packDir.appendingPathComponent("worker/.DS_Store"))

        let validated = try GamePackValidator.validatePack(at: packDir)
        XCTAssertEqual(validated, built.manifest)

        let descriptor = try validated.makeDescriptor()
        XCTAssertEqual(descriptor.id, "reference_fixture")
        XCTAssertEqual(descriptor.displayName, "Reference Fixture")
        XCTAssertEqual(descriptor.targetProcessName, "Reference Fixture Target")
        XCTAssertEqual(descriptor.targetBundleIdentifier, "com.example.macgamingtrainer.reference_fixture")
        XCTAssertEqual(
            descriptor.expectedHostProtocolRange,
            BackendHostProtocolRange(
                minimum: MGTModuleManifestContract.minimumHostProtocolVersion,
                maximum: MGTModuleManifestContract.hostProtocolVersion
            )
        )
        XCTAssertEqual(descriptor.requiredModuleProtocolVersion, 1)
        XCTAssertTrue(descriptor.swiftWorker)
        XCTAssertTrue(descriptor.supportsSaveManagement)

        let table = try validated.makeCommandAdmissionTable()
        XCTAssertEqual(table.rule(for: "set_gold")?.requiresTrustedTarget, true)
        XCTAssertEqual(table.rule(for: "core.save.list")?.timeoutSeconds, 15.0)
        XCTAssertNil(table.rule(for: "invented_command"))
    }

    func testResourceCatalogPreservesExactIntegerParameters() throws {
        let declaration = #"""
        {"id":"items","title":"items","icon":"chest","catalog":"resources.json",
         "count":{"minimum":0.5,"maximum":9999},"action":{"command":"set","valueParam":"count"}}
        """#
        let editor = try JSONDecoder().decode(GamePackWorkbench.ResourceEditor.self, from: Data(declaration.utf8))
        XCTAssertEqual(editor.count.minimum, 0.5)

        func parameters(_ fields: String) throws -> [String: GamePackWorkbench.Constant] {
            let catalog = #"""
            {"groups":[{"id":"c","names":{"en":"Currency","zh-CN":"货币"}}],
             "items":[{"id":"coins","group":"c","names":{"en":"Coin 1.50","zh-CN":"金币"},
                       "params":{\#(fields)}}]}
            """#
            return try GamePackWorkbench.ResourceCatalog.validated(Data(catalog.utf8), editor: editor).items[0].params
        }
        for value in [Int.min, -9_007_199_254_740_993, 0, 9_007_199_254_740_993, Int.max] {
            XCTAssertEqual(try parameters(#""item":\#(value)"#), ["item": .integer(value)])
        }
        XCTAssertEqual(try parameters(#""item":-0,"flag":true,"store":"1e3""#),
                       ["item": .integer(0), "flag": .bool(true), "store": .string("1e3")])
        for token in ["0.5", "-0.0", "1e0", "1E+3", "-1e-1", "1.0000000000000000000000001",
                      "9007199254740993.0", "9223372036854775808", "-9223372036854775809"] {
            XCTAssertThrowsError(try parameters(#""valid":3,"item":\#(token)"#), token) { error in
                XCTAssertTrue(String(describing: error).contains("parameters must use exact integer tokens"), token)
            }
        }
        for token in ["01", "+1", "1e", "NaN", "null", "[1.0]", #"{"key":1}"#, #"{"params":{"key":0.5}}"#] {
            XCTAssertThrowsError(try parameters(#""item":\#(token)"#), token)
        }
        XCTAssertThrowsError(try parameters(#""item":1,"i\u0074em":2"#)) { error in
            XCTAssertTrue(String(describing: error).contains("Duplicate JSON key 'item'"))
        }
        XCTAssertThrowsError(try parameters(#""item":1,"#))
    }

    func testManifestSchemaAndStructuralRefusals() throws {
        let temp = try makeTempDirectory(prefix: "mgt-pack-refusal-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let packDir = temp.appendingPathComponent("valid.pack", isDirectory: true)
        let built = try stagePackDirectory(
            at: packDir,
            supportedBuild: GamePackManifest.SupportedBuild(
                architecture: "arm64",
                uuid: "11111111-2222-3333-4444-555555555555",
                originalExecutableSHA256: String(repeating: "a", count: 64),
                steamBuildID: "12345",
                contentBuildInfo: nil,
                bundleVersion: "100",
                buildVersion: nil
            ),
            steamAppId: "99999"
        )
        let rawText = String(decoding: built.jsonData, as: UTF8.self)
        var rawJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: built.jsonData) as? [String: Any])

        // Guarantee 2: packSchemaVersion 2 with extra unknown v2 fields AND altered
        // numeric types on v1 integer fields (appearing even before packSchemaVersion)
        // refuses with .unsupportedSchemaVersion(2).
        let orderedV2 = """
        {"moduleProtocolVersion": 2.0, "hostProtocolRange": {"minimum": 1.0, "maximum": 2.0}, "files": [{"path": "x", "sha256": "\(String(repeating: "a", count: 64))", "bytes": 1.5}], "futureCapabilities": ["v2_only"], "packSchemaVersion": 2}
        """
        assertValidationError(try GamePackValidator.validateManifestData(Data(orderedV2.utf8))) { error in
            XCTAssertEqual(error, .unsupportedSchemaVersion(2))
        }

        for nonIntSchema in [
            #"{"packSchemaVersion":{}}"#,
            #"{"packSchemaVersion":[]}"#,
            #"{"packSchemaVersion":null}"#,
        ] {
            assertValidationError(try GamePackValidator.validateManifestData(Data(nonIntSchema.utf8))) { error in
                XCTAssertEqual(error, .invalidField("packSchemaVersion must be an integer."))
            }
        }

        for (raw, expected) in [
            (#"{}"#, GamePackValidationError.invalidField("packSchemaVersion is required.")),
            (#"{"packSchemaVersion":true}"#, .invalidField("packSchemaVersion must be an integer.")),
            (#"{"packSchemaVersion":1e0}"#, .invalidField("packSchemaVersion must be an integer.")),
            (#"{"packSchemaVersion":9999999999999999999999}"#, .unsupportedSchemaVersion(Int.max)),
            (#"{"packSchemaVersion":-9999999999999999999999}"#, .invalidField("packSchemaVersion must be an integer.")),
            (#"{"files":[{"bytes":1e0}],"moduleProtocolVersion":1.0,"packSchemaVersion":1}"#,
             .invalidField("Expected exact integer JSON token, found '1e0'.")),
        ] {
            assertValidationError(try GamePackValidator.validateManifestData(Data(raw.utf8))) {
                XCTAssertEqual($0, expected)
            }
        }
        // A duplicate key is malformed even when its second spelling is escaped
        // or the schema is not yet understood by this version of Core.
        for raw in [
            #"{"packSchemaVersion":2,"\u0070ackSchemaVersion":1}"#,
            #"{"packSchemaVersion":2,"future":{"key":1,"\u006bey":2}}"#,
            #"{"packSchemaVersion":1,"future":[1,]}"#,
        ] {
            assertValidationError(try GamePackValidator.validateManifestData(Data(raw.utf8))) { error in
                guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
            }
        }
        for malformed in [Data([0xEF, 0xBB, 0xBF]) + built.jsonData, built.jsonData + Data([0]), rawText.data(using: .utf16)!] {
            assertValidationError(try GamePackValidator.validateManifestData(malformed)) { error in
                guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
            }
        }
        // A Data slice can have a nonzero starting index: token offsets still
        // refer to the original bytes and exact byte sizes must not round.
        let padded = (Data([0]) + built.jsonData).dropFirst()
        XCTAssertEqual(try GamePackValidator.validateManifestData(padded), built.manifest)

        // Case-variant PACK.JSON inside resources/files is refused at manifest validation.
        for alias in ["PACK.JSON", "PACK.JSON/nested", "pack.json/nested"] {
            var badResourceCase = rawJSON
            badResourceCase["resources"] = [alias]
            assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: badResourceCase))) { error in
                guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
            }
        }

        // packSchemaVersion 0 refuses with .unsupportedSchemaVersion(0).
        var v0 = rawJSON
        v0["packSchemaVersion"] = 0
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: v0))) { error in
            XCTAssertEqual(error, .unsupportedSchemaVersion(0))
        }

        // Exact integer checks: packSchemaVersion: 1.0, moduleProtocolVersion: 1e0, hostProtocolRange.minimum: 1.0, files[*].bytes: 1e1.
        let floatSchema = replaceFirstRegex(#""packSchemaVersion"\s*:\s*1\b"#, in: rawText, with: "\"packSchemaVersion\": 1.0")
        assertValidationError(try GamePackValidator.validateManifestData(Data(floatSchema.utf8))) { error in
            guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
        }

        let expModuleProto = replaceFirstRegex(#""moduleProtocolVersion"\s*:\s*1\b"#, in: rawText, with: "\"moduleProtocolVersion\": 1e0")
        assertValidationError(try GamePackValidator.validateManifestData(Data(expModuleProto.utf8))) { error in
            guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
        }

        let minHost = MGTModuleManifestContract.minimumHostProtocolVersion
        let floatRange = replaceFirstRegex(
            #""minimum"\s*:\s*\#(minHost)\b"#,
            in: rawText,
            with: "\"minimum\": \(minHost).0"
        )
        assertValidationError(try GamePackValidator.validateManifestData(Data(floatRange.utf8))) { error in
            guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
        }

        let firstBytes = built.manifest.files[0].bytes
        let expBytes = replaceFirstRegex(#""bytes"\s*:\s*\#(firstBytes)\b"#, in: rawText, with: "\"bytes\": 1e1")
        assertValidationError(try GamePackValidator.validateManifestData(Data(expBytes.utf8))) { error in
            guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
        }

        for bytes: Int64 in [9_007_199_254_740_993, .max] {
            let precise = replaceFirstRegex(#""bytes"\s*:\s*\#(firstBytes)\b"#, in: rawText, with: "\"bytes\": \(bytes)")
            let parsed = try GamePackValidator.validateManifestData(Data(precise.utf8))
            XCTAssertTrue(parsed.files.contains(where: { $0.bytes == bytes }))
        }
        let beyondInt64 = replaceFirstRegex(#""bytes"\s*:\s*\#(firstBytes)\b"#, in: rawText, with: "\"bytes\": 9223372036854775808")
        assertValidationError(try GamePackValidator.validateManifestData(Data(beyondInt64.utf8))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        // Duplicate JSON keys (top-level & nested).
        let dupTop = replaceFirstRegex(
            #""id"\s*:\s*"reference_fixture""#,
            in: rawText,
            with: "\"id\": \"reference_fixture\", \"id\": \"reference_fixture\""
        )
        assertValidationError(try GamePackValidator.validateManifestData(Data(dupTop.utf8))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        let dupNested = replaceFirstRegex(
            #""minimum"\s*:\s*\#(minHost)\b"#,
            in: rawText,
            with: "\"minimum\": \(minHost), \"minimum\": \(minHost)"
        )
        assertValidationError(try GamePackValidator.validateManifestData(Data(dupNested.utf8))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        // Trailing commas in object and array.
        let explicitTrailingObj = "{\"packSchemaVersion\": 1, \"id\": \"x\",}"
        assertValidationError(try GamePackValidator.validateManifestData(Data(explicitTrailingObj.utf8))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }
        let trailingArr = replaceFirstRegex(
            #""file_channel_v1"\s*\]"#,
            in: rawText,
            with: "\"file_channel_v1\", ]"
        )
        assertValidationError(try GamePackValidator.validateManifestData(Data(trailingArr.utf8))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        // Unknown top-level and nested build-only keys.
        var withFrontend = rawJSON
        withFrontend["frontend"] = ["swiftModule": "ReferenceFixture"]
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: withFrontend))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        var withRefDir = rawJSON
        var buildObj = try XCTUnwrap(withRefDir["supportedBuild"] as? [String: Any])
        buildObj["referenceDirectory"] = "Modules/reference/reference"
        withRefDir["supportedBuild"] = buildObj
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: withRefDir))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        // Explicit null optional field rejected cleanly.
        var withNullOptional = rawJSON
        withNullOptional["steamAppId"] = NSNull()
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: withNullOptional))) { error in
            guard case .malformedJSON = error else { return XCTFail("Expected .malformedJSON, got \(error)") }
        }

        // Incompatible hostProtocolRange.
        var badRange = rawJSON
        badRange["hostProtocolRange"] = ["minimum": 99, "maximum": 100]
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: badRange))) { error in
            XCTAssertEqual(
                error,
                .incompatibleHostProtocol(
                    pack: GamePackManifest.ProtocolRange(minimum: 99, maximum: 100),
                    core: GamePackValidator.defaultCoreHostRange
                )
            )
        }

        // Missing requiredCoreCapabilities.
        var missingCap = rawJSON
        missingCap["requiredCoreCapabilities"] = ["file_channel_v1", "quantum_sync_v9"]
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: missingCap))) { error in
            XCTAssertEqual(error, .missingCoreCapability("quantum_sync_v9"))
        }

        // Bad presentationKeyPrefix ("host.", "host.sub.", "noDot").
        for badPrefix in ["host.", "host.sub.", "noDot"] {
            var badCaps = rawJSON
            var capsObj = try XCTUnwrap(badCaps["capabilities"] as? [String: Any])
            capsObj["presentationKeyPrefix"] = badPrefix
            badCaps["capabilities"] = capsObj
            assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: badCaps))) { error in
                guard case .invalidField = error else { return XCTFail("Expected .invalidField for \(badPrefix), got \(error)") }
            }
        }

        // Bad quitResetSettingsPaths.
        for badSettingsPath in ["../escape.json", "/abs/path.json", ".DS_Store"] {
            var badCaps = rawJSON
            var capsObj = try XCTUnwrap(badCaps["capabilities"] as? [String: Any])
            capsObj["quitResetSettingsPaths"] = [badSettingsPath]
            badCaps["capabilities"] = capsObj
            assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: badCaps))) { error in
                guard case .invalidField = error else { return XCTFail("Expected .invalidField for \(badSettingsPath), got \(error)") }
            }
        }

        // Bad worker.signingIdentifier.
        var badSigning = rawJSON
        var workerObj = try XCTUnwrap(badSigning["worker"] as? [String: Any])
        workerObj["signingIdentifier"] = "com.example.macgamingtrainer.other-worker"
        badSigning["worker"] = workerObj
        assertValidationError(try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: badSigning))) { error in
            guard case .invalidField = error else { return XCTFail("Expected .invalidField, got \(error)") }
        }

        // Worker SHA mismatch against files inventory in manifest data itself.
        var workerHashMismatch = rawJSON
        var mismatchWorkerObj = try XCTUnwrap(workerHashMismatch["worker"] as? [String: Any])
        let flipped = built.manifest.worker.sha256.hasPrefix("0") ? "1" : "0"
        let fakeHash = flipped + String(built.manifest.worker.sha256.dropFirst())
        mismatchWorkerObj["sha256"] = fakeHash
        workerHashMismatch["worker"] = mismatchWorkerObj
        assertValidationError(
            try GamePackValidator.validateManifestData(try JSONSerialization.data(withJSONObject: workerHashMismatch))
        ) { error in
            guard case .fileHashMismatch = error else { return XCTFail("Expected .fileHashMismatch, got \(error)") }
        }

        rawJSON.removeAll()
    }

    func testPackOnDiskIntegrityAndSymlinkRefusals() throws {
        let temp = try makeTempDirectory(prefix: "mgt-pack-disk-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let fm = FileManager.default

        // 1. Same-size content modification triggers fileHashMismatch.
        let hashPack = temp.appendingPathComponent("hash.pack", isDirectory: true)
        _ = try stagePackDirectory(at: hashPack)
        let cmdFile = hashPack.appendingPathComponent("commands.json")
        var cmdBytes = try Data(contentsOf: cmdFile)
        cmdBytes[0] = cmdBytes[0] == UInt8(ascii: "[") ? UInt8(ascii: " ") : UInt8(ascii: "[")
        try cmdBytes.write(to: cmdFile)
        assertValidationError(try GamePackValidator.validatePack(at: hashPack)) { error in
            guard case .fileHashMismatch(let path, _, _) = error else {
                return XCTFail("Expected .fileHashMismatch, got \(error)")
            }
            XCTAssertEqual(path, "commands.json")
        }

        // 2. Worker binary byte-size mismatch triggers fileSizeMismatch.
        let sizePack = temp.appendingPathComponent("size.pack", isDirectory: true)
        let sizeBuilt = try stagePackDirectory(at: sizePack)
        let workerFile = sizePack.appendingPathComponent(sizeBuilt.manifest.worker.path)
        var workerBytes = try Data(contentsOf: workerFile)
        workerBytes.append(0x0a)
        try workerBytes.write(to: workerFile)
        assertValidationError(try GamePackValidator.validatePack(at: sizePack)) { error in
            guard case .fileSizeMismatch(let path, _, _) = error else {
                return XCTFail("Expected .fileSizeMismatch, got \(error)")
            }
            XCTAssertEqual(path, sizeBuilt.manifest.worker.path)
        }

        // 3. Missing declared file triggers .missingFile.
        let missingPack = temp.appendingPathComponent("missing.pack", isDirectory: true)
        _ = try stagePackDirectory(at: missingPack)
        try fm.removeItem(at: missingPack.appendingPathComponent("SidebarIcon.icns"))
        assertValidationError(try GamePackValidator.validatePack(at: missingPack)) { error in
            XCTAssertEqual(error, .missingFile("SidebarIcon.icns"))
        }

        // 4. Unlisted extra file triggers .unexpectedFile.
        let extraPack = temp.appendingPathComponent("extra.pack", isDirectory: true)
        _ = try stagePackDirectory(at: extraPack)
        try Data("rogue".utf8).write(to: extraPack.appendingPathComponent("rogue.txt"))
        assertValidationError(try GamePackValidator.validatePack(at: extraPack)) { error in
            XCTAssertEqual(error, .unexpectedFile("rogue.txt"))
        }

        // 5. Symlink file inside pack triggers .symlinkRejected.
        let symFilePack = temp.appendingPathComponent("symfile.pack", isDirectory: true)
        _ = try stagePackDirectory(at: symFilePack)
        let externalTarget = temp.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: externalTarget)
        try fm.createSymbolicLink(
            at: symFilePack.appendingPathComponent("linked.txt"),
            withDestinationURL: externalTarget
        )
        assertValidationError(try GamePackValidator.validatePack(at: symFilePack)) { error in
            XCTAssertEqual(error, .symlinkRejected("linked.txt"))
        }

        // 6. Symlink pack.json triggers .symlinkRejected("pack.json").
        let symManifestPack = temp.appendingPathComponent("symmanifest.pack", isDirectory: true)
        _ = try stagePackDirectory(at: symManifestPack)
        let movedManifest = temp.appendingPathComponent("external-pack.json")
        try fm.moveItem(at: symManifestPack.appendingPathComponent(GamePackManifest.fileName), to: movedManifest)
        try fm.createSymbolicLink(
            at: symManifestPack.appendingPathComponent(GamePackManifest.fileName),
            withDestinationURL: movedManifest
        )
        assertValidationError(try GamePackValidator.validatePack(at: symManifestPack)) { error in
            XCTAssertEqual(error, .symlinkRejected(GamePackManifest.fileName))
        }

        // 7. Symlink pack root directory triggers .symlinkRejected.
        let symRootLink = temp.appendingPathComponent("linked-pack-root")
        try fm.createSymbolicLink(at: symRootLink, withDestinationURL: hashPack)
        assertValidationError(try GamePackValidator.validatePack(at: symRootLink)) { error in
            XCTAssertEqual(error, .symlinkRejected("linked-pack-root"))
        }
    }

    @MainActor
    func testReferenceWorkerRunsFromStandaloneValidatedPack() async throws {
        let workerBinary = binariesDirectory().appendingPathComponent("reference_fixture-worker")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: workerBinary.path),
            "Missing reference_fixture-worker at \(workerBinary.path)"
        )

        let temp = try makeTempDirectory(prefix: "mgt-pack-live-")
        defer { try? FileManager.default.removeItem(at: temp) }
        let packDir = temp.appendingPathComponent("reference_fixture.pack", isDirectory: true)
        let homeDir = temp.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)

        let built = try stagePackDirectory(at: packDir, workerSourceURL: workerBinary)
        let validated = try GamePackValidator.validatePack(at: packDir)
        let descriptor = try validated.makeDescriptor()
        let admissionTable = try validated.makeCommandAdmissionTable()
        XCTAssertNotNil(admissionTable.rule(for: "set_gold"))

        let stagedWorkerURL = packDir.appendingPathComponent(validated.worker.path)
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["HOME=\(homeDir.path)", "CFFIXED_USER_HOME=\(homeDir.path)", stagedWorkerURL.path],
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
            scriptURL: built.manifestURL,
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
            var completionResult: Bool?
            client.send(
                command,
                body: .legacy(params),
                operation: command,
                timeout: admissionTable.rule(for: command)?.timeout ?? 6.0,
                completion: { completionResult = $0 }
            )
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline, completionResult == nil {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(completionResult, true, "command=\(command) errors=\(clientErrors) stderr=\(stderrLines)")
            XCTAssertGreaterThan(replies.count, previousCount)
            return replies[previousCount]
        }

        let statusReply = try await sendAndWait("status")
        XCTAssertEqual(statusReply.gameID, "reference_fixture")
        XCTAssertTrue(statusReply.success)

        let connectReply = try await sendAndWait("connect")
        XCTAssertTrue(connectReply.success)
        let observedConnected = (connectReply.result?["connected"] as? Bool) ?? (connectReply.state?["connected"] as? Bool)
        XCTAssertEqual(observedConnected, true)

        let goldReply = try await sendAndWait("set_gold", params: ["value": 42])
        XCTAssertTrue(goldReply.success)
        let observedGold = (goldReply.result?["gold"] as? Int) ?? (goldReply.state?["gold"] as? Int)
        XCTAssertEqual(observedGold, 42)

        XCTAssertTrue(mismatches.isEmpty)
        XCTAssertTrue(clientErrors.isEmpty)

        client.stop()
        let stopDeadline = Date().addingTimeInterval(3.0)
        while Date() < stopDeadline, (client.isStarted || terminatedStatus == nil) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(client.isStarted)
    }
}
