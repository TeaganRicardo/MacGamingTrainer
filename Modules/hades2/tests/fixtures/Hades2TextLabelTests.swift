
import Foundation
import XCTest

struct SourceCase: Decodable {
    let language, filename, source: String
    let expected: [String: String]
}

struct FailureCase: Decodable {
    let presentation: String
    let diagnostic: String?
}

struct Corpus: Decodable {
    let labels, expectedLabels: [String]
    let sources: [SourceCase]
    let pendingRefusals: [FailureCase]
}

extension FixtureContracts {
    private func matchesExactly(_ actual: [String: String], _ expected: [String: String]) throws -> Bool {
        try JSONSerialization.data(withJSONObject: actual, options: [.sortedKeys])
            == JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys])
    }

    func testTextLabels() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_LABEL_CORPUS"])
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        // The independent oracle compares Unicode scalars, not Swift's
        // canonical-equivalence view of String equality.
        XCTAssertEqual(corpus.labels.map { Data(Hades2TextRendering.clean($0).utf8) },
                       corpus.expectedLabels.map { Data($0.utf8) })
        var unicodeNegativeChecks = 0
        for row in corpus.sources {
            let index = Hades2TextIndex(language: row.language, sources: [(row.filename, Data(row.source.utf8))])
            let received = index.displayNames.filter { row.expected.keys.contains($0.key) }
            XCTAssertTrue(try matchesExactly(received, row.expected), "\(row.language) / \(row.filename): \(received) vs \(row.expected)")
            if let label = row.expected["Objective_Escapes"] {
                var differentBytes = row.expected
                differentBytes["Objective_Escapes"] = label.replacingOccurrences(
                    of: "\u{03A9}", with: "\u{2126}", options: .literal
                )
                XCTAssertEqual(received, differentBytes, "control: Swift regards Ω and Ω as equivalent")
                XCTAssertFalse(try matchesExactly(received, differentBytes), "label oracle accepted different UTF-8")
                unicodeNegativeChecks += 1
            }
        }
        XCTAssertEqual(unicodeNegativeChecks, 2, "exercise the negative control in both languages")

        for row in corpus.pendingRefusals {
            let raw = WorkerFailure("lua_error", row.presentation, diagnostic: row.diagnostic)
            let presented = Hades2RuntimeErrorPresentation.present(command: "status", failure: raw)
            XCTAssertEqual(Data(presented.presentation.utf8), Data("hades2.error.residentActionPending".utf8))
            XCTAssertTrue(presented.presentationArguments.isEmpty)
            XCTAssertEqual(Data(presented.code.utf8), Data("lua_error".utf8))
            XCTAssertEqual(presented.diagnostic.map { Data($0.utf8) },
                           Data((row.diagnostic ?? row.presentation).utf8))
        }
    }
}
