import Foundation
import XCTest
@testable import TrainerCore

final class ModuleResourceTests: XCTestCase {
    private func withResources(_ run: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let alpha = root.appendingPathComponent("Modules/alpha")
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
                TrainerModuleResources.url(moduleID: id, relativePath: path, extraRoots: [root], environment: [:])
            }

            XCTAssertNotNil(resource("alpha", "alpha.en.json"))
            XCTAssertNil(resource("../escape", "a.json"))
            XCTAssertNil(resource("alpha", "../b.json"))
            XCTAssertNil(resource("alpha", "flat_only.json"))
            XCTAssertNil(resource("beta", "alpha.en.json"))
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
                        #"{"schema\u0056ersion":1.0000000000000001,"entries":{}}"#] {
            XCTAssertNil(TrainerModuleStringTable.decodeTable(Data(payload.utf8)), payload)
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
            let path = root.appendingPathComponent("Modules/alpha/alpha.en.json")
            let newer = Data(#"{"schemaVersion":2,"entries":{"alpha.title":"Unsupported title"}}"#.utf8)
            try newer.write(to: path)
            let table = TrainerModuleStringTable(moduleID: "alpha", extraRoots: [root], environment: [:])
            XCTAssertEqual(table.string("alpha.title", language: .en), "alpha.title")
            XCTAssertEqual(table.string("alpha.title", language: .zhCN), "标题")
            XCTAssertFalse(table.hasKey("alpha.title"))
            XCTAssertEqual(try Data(contentsOf: path), newer)
        }
    }

    func testStringTablesResolveArgumentsWithoutReinterpretingPlaceholders() throws {
        try withResources { root in
            let table = TrainerModuleStringTable(
                moduleID: "alpha", extraRoots: [root], environment: [:],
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
