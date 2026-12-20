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
