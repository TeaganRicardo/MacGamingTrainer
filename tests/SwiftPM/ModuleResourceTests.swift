import Foundation
import XCTest
@testable import TrainerCore

final class ModuleResourceTests: XCTestCase {
    private func withResources(_ run: (URL, GamePackLocation) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let alpha = root.appendingPathComponent("Alpha.mgtpack")
        try FileManager.default.createDirectory(at: alpha, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"entries":{}}"#.utf8).write(to: root.appendingPathComponent("flat_only.json"))
        let texts = [
            "en": ["alpha.title": "Title", "alpha.onlyEn": "EN", "alpha.banner": "Hello - {0} [{2}]"],
            "zh-CN": ["alpha.title": "标题", "alpha.banner": "你好 - {0} [{2}]"],
        ]
        let resources = texts.keys.sorted().map { "alpha.\($0).json" }
        let workerPath = "worker/alpha-worker"
        let worker = alpha.appendingPathComponent(workerPath)
        try FileManager.default.createDirectory(at: worker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: worker)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)
        for (language, entries) in texts {
            let bytes = try JSONSerialization.data(withJSONObject: ["entries": entries])
            try bytes.write(to: alpha.appendingPathComponent("alpha.\(language).json"))
        }
        let files = try (resources + [workerPath]).sorted().map { path in
            let data = try Data(contentsOf: alpha.appendingPathComponent(path))
            return GamePackManifest.FileEntry(path: path, sha256: try GamePackValidator.sha256Hex(of: data), bytes: Int64(data.count))
        }
        let manifest = GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion,
            id: "alpha", displayName: "Alpha", packVersion: "1.0.0", moduleProtocolVersion: 1,
            hostProtocolRange: GamePackValidator.defaultCoreHostRange,
            requiredCoreCapabilities: ["file_channel_v1"],
            worker: .init(path: workerPath, architectures: ["arm64"], sha256: files.first(where: { $0.path == workerPath })!.sha256,
                          signingIdentifier: "com.example.mgt.alpha-worker"),
            targetApplication: .init(processName: "Alpha Fixture", bundleIdentifier: "com.example.mgt.alpha"),
            steamAppId: nil, saveManagement: nil, supportedBuild: nil,
            capabilities: .init(recoversLostOutcomes: false, quitResetSettingsPaths: [], presentationKeyPrefix: "alpha."),
            commands: [], resources: resources, files: files)
        try JSONEncoder().encode(manifest).write(to: alpha.appendingPathComponent("pack.json"))
        try run(root, GamePackLocation.loadStandalonePack(at: alpha))
    }

    func testResourcesStayWithinTheirModuleNamespace() throws {
        try withResources { root, location in
            XCTAssertNotNil(location.resourceURL(relativePath: "alpha.en.json"))
            for path in ["../escape/a.json", "../b.json", "flat_only.json", "../Beta.mgtpack/alpha.en.json"] {
                XCTAssertNil(location.resourceURL(relativePath: path))
            }
            let folder = location.rootURL
            let directory = folder.appendingPathComponent("alpha.en.json")
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            XCTAssertNil(location.resourceURL(relativePath: "alpha.en.json"))
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: root.appendingPathComponent("flat_only.json"))
            XCTAssertNil(location.resourceURL(relativePath: "alpha.en.json"))
        }
    }

    func testStringTableSchemaAcceptsLegacyAndVersionOne() {
        for header in ["", #""schemaVersion":1,"#, #""language":"en","#] {
            let data = Data(("{" + header + #""entries":{"alpha.title":"Title"}}"#).utf8)
            XCTAssertEqual(TrainerModuleStringTable.decodeTable(data), ["alpha.title": "Title"])
        }
    }

    func testStringTableSchemaRejectsUnsupportedOrMalformedVersions() {
        for version in ["0", "-1", "2", "2147483647", "1.5", "1.0", "1e0", "1.0000000000000001",
                        "1.00000000000000000000000000000000000000000000001",
                        "0.99999999999999999999999999999999999", "true", "false", "null", #""1""#, "[]", "{}"] {
            let data = Data((#"{"schemaVersion":"# + version + #", "entries":{"alpha.title":"Title"}}"#).utf8)
            XCTAssertNil(TrainerModuleStringTable.decodeTable(data), "Accepted schemaVersion \(version)")
        }
    }

    func testSchemaTokenReadsOnlyTheTopLevelVersionKey() {
        let escaped = #"{"schema\u0056ersion":1,"entries":{"schemaVersion":"2","title":"\"schemaVersion\":2"}}"#
        XCTAssertEqual(TrainerModuleStringTable.decodeTable(Data(escaped.utf8)),
                       ["schemaVersion": "2", "title": #""schemaVersion":2"#])
        let nested = #"{"extra":{"schemaVersion":2},"entries":{"alpha.title":"Title"},"schemaVersion": 1 }"#
        XCTAssertEqual(TrainerModuleStringTable.decodeTable(Data(nested.utf8)), ["alpha.title": "Title"])
        let versionOne = #"{"schemaVersion":1,"entries":{"alpha.title":"Title"}}"#
        let utf8BOM = Data([0xef, 0xbb, 0xbf]) + Data(versionOne.utf8)
        XCTAssertEqual(TrainerModuleStringTable.decodeTable(utf8BOM), ["alpha.title": "Title"])
        XCTAssertNil(TrainerModuleStringTable.decodeTable(versionOne.data(using: .utf16)!))
        for payload in [#"{"schemaVersion":1,"schemaVersion":2,"entries":{}}"#,
                        #"{"schemaVersion":1,"schema\u0056ersion":1,"entries":{}}"#,
                        #"{"schema\u0056ersion":1.0000000000000001,"entries":{}}"#,
                        #"{"entries":{"key":"a","k\u0065y":"b"}}"#,
                        #"{"schemaVersion":1,"entries":{},"entr\u0069es":{}}"#] {
            XCTAssertNil(TrainerModuleStringTable.decodeTable(Data(payload.utf8)), payload)
        }
    }

    func testStringTableChecksVersionSpellingIndependentlyOfOtherNumbers() throws {
        let valid = #"{"extra":[0,1.0,2],"schemaVersion":1,"entries":{"zero":"0","one":"\u0031"}}"#
        XCTAssertEqual(try TrainerJSON.moduleStringEntries(Data(valid.utf8)), ["zero": "0", "one": "1"])

        let unsupported = #"{"extra":1,"schemaVersion":1e0,"entries":{}}"#
        XCTAssertThrowsError(try TrainerJSON.moduleStringEntries(Data(unsupported.utf8))) { error in
            guard case TrainerJSON.ModuleStringTableError.unsupportedVersion = error else {
                return XCTFail("Lost the unsupported version diagnostic: \(error)")
            }
        }
        for invalid in [#"{"extra":{"x":1,"\u0078":2},"entries":{}}"#,
                        #"{"extra":[1,],"entries":{}}"#,
                        #"{"schemaVersion":1,"entries":{"zero":0}}"#] {
            XCTAssertThrowsError(try TrainerJSON.moduleStringEntries(Data(invalid.utf8)))
        }
    }

    func testStringTableSchemaRejectsMalformedEntries() {
        for payload in [#"{"schemaVersion":1}"#, #"{"schemaVersion":1,"entries":null}"#,
                        #"{"schemaVersion":1,"entries":[]}"#, #"{"schemaVersion":1,"entries":{"key":1}}"#,
                        #"{"schemaVersion":1,"entries":{"key":null}}"#, "[]", "null", "not JSON"] {
            XCTAssertNil(TrainerModuleStringTable.decodeTable(Data(payload.utf8)), payload)
        }
        XCTAssertEqual(TrainerModuleStringTable.decodeTable(Data(#"{"schemaVersion":1,"entries":{}}"#.utf8)), [:])
    }

    func testUnsupportedTableDoesNotLoadOrDisableOtherLanguages() throws {
        try withResources { _, location in
            let path = location.rootURL.appendingPathComponent("alpha.en.json")
            let newer = Data(#"{"schemaVersion":2,"entries":{"alpha.title":"Unsupported title"}}"#.utf8)
            try newer.write(to: path)
            let table = TrainerModuleStringTable(packLocation: location)
            XCTAssertEqual(table.string("alpha.title", language: .en), "alpha.title")
            XCTAssertEqual(table.string("alpha.title", language: .zhCN), "标题")
            XCTAssertFalse(table.hasKey("alpha.title"))
            XCTAssertEqual(try Data(contentsOf: path), newer)
        }
    }

    func testCoreConnectionFallbacksAndPackStatus() {
        XCTAssertEqual(TrainerConnectionStatus.connected.title, .init(key: "host.connected"))
        XCTAssertEqual(TrainerConnectionStatus.disconnected.title, .init(key: "host.disconnected"))
        XCTAssertEqual(TrainerConnectionStatus.loading.title, .init(key: "host.status.loading"))
        let text = TrainerTextToken(key: "alpha.status.specialScene", arguments: ["1"])
        XCTAssertEqual(TrainerConnectionStatus.module(text).title, text)
    }

    func testLiteralAndMissingPlaceholderHandling() {
        let plain = "e\u{301} 🧭 100% }"
        let rendered = TrainerModuleStringTable.substitute(plain, arguments: ["value"], dropUnfilled: true) { _, _ in
            XCTFail("a literal string should not resolve arguments")
            return ""
        }
        XCTAssertTrue(rendered.utf8.elementsEqual(plain.utf8))
        XCTAssertEqual(TrainerModuleStringTable.substitute("{0} {2} {01}", arguments: []), "{0} {2} {01}")
        XCTAssertEqual(TrainerModuleStringTable.substitute("{0} {2} {01}", arguments: [], dropUnfilled: true), "  {01}")
        XCTAssertEqual(TrainerModuleStringTable.substitute("\u{0600}{0}", arguments: ["ok"]), "\u{0600}ok")
    }

    func testStringTablesResolveArgumentsWithoutReinterpretingPlaceholders() throws {
        try withResources { _, location in
            let table = TrainerModuleStringTable(packLocation: location)
            XCTAssertTrue(table.hasKey("alpha.title"))
            XCTAssertFalse(table.hasKey("alpha.onlyEn"))
            XCTAssertEqual(table.string("alpha.banner", language: .en, arguments: ["alpha.title", "Ignored"]),
                           "Hello - Title []")
            XCTAssertEqual(table.string("alpha.banner", language: .zhCN, arguments: ["World"]), "你好 - World []")
            XCTAssertEqual(table.string("alpha.banner", language: .en, arguments: ["literal {2} {1}", "tail"]),
                           "Hello - literal {2} {1} []")
            XCTAssertEqual(TrainerModuleStringTable.substitute("{1} / {0}", arguments: ["literal {1}", "literal {0}"]),
                           "literal {0} / literal {1}")
        }
    }
}
