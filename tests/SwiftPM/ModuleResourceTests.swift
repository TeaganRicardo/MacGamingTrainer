import Foundation
import XCTest
@testable import TrainerCore

final class ModuleResourceTests: XCTestCase {
    private func withResources(_ run: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let alpha = root.appendingPathComponent("Resources/Modules/alpha")
        try FileManager.default.createDirectory(at: alpha, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"entries":{}}"#.utf8).write(to: root.appendingPathComponent("flat_only.json"))
        let texts = [
            "en": ["alpha.title": "Title", "alpha.onlyEn": "EN", "alpha.banner": "{term:greeting} - {0} [{2}]"],
            "zh-CN": ["alpha.title": "标题", "alpha.banner": "{term:greeting} - {0} [{2}]"],
        ]
        for (language, entries) in texts {
            let bytes = try JSONSerialization.data(withJSONObject: ["entries": entries])
            try bytes.write(to: alpha.appendingPathComponent("alpha.\(language).json"))
        }
        try run(root)
    }

    func testResourcesStayWithinTheirModuleNamespace() throws {
        try withResources { root in
            func resource(_ id: String, _ path: String) -> URL? {
                GamePackLocation.bundled(moduleID: id, contentsURL: root).resourceURL(relativePath: path)
            }

            XCTAssertNotNil(resource("alpha", "alpha.en.json"))
            XCTAssertNil(resource("../escape", "a.json"))
            XCTAssertNil(resource("alpha", "../b.json"))
            XCTAssertNil(resource("alpha", "flat_only.json"))
            XCTAssertNil(resource("beta", "alpha.en.json"))
            let folder = root.appendingPathComponent("Resources/Modules/alpha")
            let directory = folder.appendingPathComponent("folder.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            XCTAssertNil(resource("alpha", "folder.json"))
            let link = folder.appendingPathComponent("alias.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("alpha.en.json"))
            XCTAssertNil(resource("alpha", "alias.json"))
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
        try withResources { root in
            let path = root.appendingPathComponent("Resources/Modules/alpha/alpha.en.json")
            let newer = Data(#"{"schemaVersion":2,"entries":{"alpha.title":"Unsupported title"}}"#.utf8)
            try newer.write(to: path)
            let table = TrainerModuleStringTable(packLocation: .bundled(moduleID: "alpha", contentsURL: root))
            XCTAssertEqual(table.string("alpha.title", language: .en), "alpha.title")
            XCTAssertEqual(table.string("alpha.title", language: .zhCN), "标题")
            XCTAssertFalse(table.hasKey("alpha.title"))
            XCTAssertEqual(try Data(contentsOf: path), newer)
        }
    }

    func testCommonConnectionStatesUseCoreVocabulary() {
        let cases: [(TrainerConnectionStatus, String)] = [
            (.connected, "host.connected"), (.disconnected, "host.disconnected"),
            (.running, "host.status.running"), (.notRunning, "host.status.notRunning"),
            (.notInstalled, "host.status.notInstalled"), (.incompatible, "host.status.incompatible"),
            (.restartRequired, "host.status.restartRequired"), (.backendStopped, "host.status.backendStopped"),
            (.exiting, "host.status.exiting"), (.operable, "host.status.operable"),
            (.awaitingScene, "host.status.awaitingScene"), (.loading, "host.status.loading"),
            (.mainMenu, "host.status.mainMenu"), (.inRun, "host.status.run"),
        ]
        for (state, key) in cases { XCTAssertEqual(state.title, TrainerTextToken(key: key)) }
        let gameText = TrainerTextToken(key: "alpha.status.specialScene", arguments: ["1"])
        XCTAssertEqual(TrainerConnectionStatus.module(gameText).title, gameText)
        var reads = 0
        func pid() -> Int? { reads += 1; return 47 }
        XCTAssertEqual(TrainerConnectionStatus.detail(.build, value: "", pid: pid()).key, "host.status.awaitingDetect")
        XCTAssertEqual(TrainerConnectionStatus.detail(.version, value: "", pid: pid()).key, "host.status.awaitingDetect")
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(TrainerConnectionStatus.detail(.version, value: "1.2", pid: nil),
                       .init(key: "host.status.versionDetail", arguments: ["1.2"]))
        XCTAssertEqual(TrainerConnectionStatus.detail(.version, value: "1.2", pid: pid()),
                       .init(key: "host.status.versionDetailWithPID", arguments: ["1.2", "47"]))
        XCTAssertEqual(TrainerConnectionStatus.detail(.build, value: "38284", pid: nil),
                       .init(key: "host.status.buildDetail", arguments: ["38284"]))
        XCTAssertEqual(TrainerConnectionStatus.detail(.build, value: "38284", pid: pid()),
                       .init(key: "host.status.buildDetailWithPID", arguments: ["38284", "47"]))
        XCTAssertEqual(reads, 2)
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
        try withResources { root in
            let table = TrainerModuleStringTable(
                packLocation: .bundled(moduleID: "alpha", contentsURL: root),
                transform: { text, language in
                    text.replacingOccurrences(of: "{term:greeting}", with: language == .en ? "Hello" : "你好")
                }
            )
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
