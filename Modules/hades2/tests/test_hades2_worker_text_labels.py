"""Official label cleanup, SJSON escapes, and error presentation through Swift."""

MGT_PLATFORM = "both"

import json
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from offline_xctest import run_offline_xctest  # noqa: E402

HARNESS = r'''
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

final class FixtureContracts: XCTestCase {
    func testTextLabels() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CORPUS"])
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertEqual(corpus.labels.map(Hades2TextRendering.clean), corpus.expectedLabels)
        for row in corpus.sources {
            let index = Hades2TextIndex(language: row.language, sources: [(row.filename, Data(row.source.utf8))])
            let received = index.displayNames.filter { row.expected.keys.contains($0.key) }
            XCTAssertEqual(received, row.expected, "\(row.language) / \(row.filename)")
        }

        for row in corpus.pendingRefusals {
            let raw = WorkerFailure("lua_error", row.presentation, diagnostic: row.diagnostic)
            let presented = Hades2RuntimeErrorPresentation.present(command: "status", failure: raw)
            XCTAssertEqual(presented.presentation, "hades2.error.residentActionPending")
            XCTAssertTrue(presented.presentationArguments.isEmpty)
            XCTAssertEqual(presented.code, "lua_error")
            XCTAssertEqual(presented.diagnostic, row.diagnostic ?? row.presentation)
        }
    }
}
'''

CLEANED = {
    "(#Echo) 回声祝福": "回声祝福",
    "（#Echo） 回声祝福": "回声祝福",
    "{#Echo}回声祝福": "回声祝福",
    "#Echo 回声祝福": "回声祝福",
    "{#Emph}Soul Tonic": "Soul Tonic",
    "{!Icons.Mana} Moon Boon": "Moon Boon",
    "{UnrenderableControl}Clean Name": "Clean Name",
}


def fixtures():
    yield "zh-CN", "Traits.zh-CN.sjson", """
Thing = { Id = "EchoMockTrait" DisplayName = "(#Echo) 回声之赐" }
Mana = { Id = "MaxManaDrop" DisplayName = "{#Emph}灵魂滋补剂" }
Owner = { Id = "ArcanaOwner" DisplayName = "猎手" }
Child = { Id = "ArcanaMountedTrait" InheritFrom = "ArcanaOwner" }
Grandchild = { Id = "ArcanaTrayTrait" InheritFrom = "ArcanaMountedTrait" }
""", {
        "EchoMockTrait": "回声之赐",
        "MaxManaDrop": "灵魂滋补剂",
        "ArcanaMountedTrait": "猎手",
        "ArcanaTrayTrait": "猎手",
    }
    for language, title in (("en", 'The "Quiet" Shore'), ("zh-CN", '“静谧”之岸的"回声"')):
        labels = {
            "Quoted": title,
            "Newline": "First\nSecond",
            "CarriageReturn": "First\rSecond",
            "Tab": "First\tSecond",
            "LiteralNewline": r"Literal \n marker",
            "LiteralEscapes": r"Literal \r \t \\ markers",
            "LiteralQuote": 'A \\"quoted" path',
            "Markup": r"{#Emph}Literal \n marker",
            "Objective_Escapes": r"{$Keywords.LiteralNewline} {!Icons.Omega}{!Icons.ObjectiveSeparator}Press {A2}",
        }
        records = []
        expected = {}
        for identifier, value in labels.items():
            records.append('{ Id = "' + identifier + '" DisplayName = ' + json.dumps(value, ensure_ascii=False) + " }")
            if identifier != "Objective_Escapes":
                child = "Child_" + identifier
                records.append('{ Id = "' + child + '" InheritFrom = "' + identifier + '" }')
                expected[identifier] = expected[child] = value.replace("{#Emph}", "")
        expected["Objective_Escapes"] = r"Literal \n marker Ω"
        yield language, f"Escapes.{language}.sjson", "\n".join(records), expected


def main():
    worker = ROOT / "Modules/hades2/worker"
    rows = list(fixtures())
    pending = "Resident update is waiting for an accepted action to finish"
    prefixed = '[string "worker.lua"]:27: ' + pending
    runtime = ROOT / "Sources/Core/Runtime"
    corpus = {
        "labels": list(CLEANED),
        "expectedLabels": list(CLEANED.values()),
        "pendingRefusals": [{"presentation": pending}, {"presentation": "Raw failure", "diagnostic": prefixed}],
        "sources": [
            dict(language=language, filename=filename, source=source, expected=expected)
            for language, filename, source, expected in rows
        ],
    }
    with tempfile.TemporaryDirectory(prefix="mgt-h2-text-labels-") as temporary:

        case = Path(temporary)
        fixture = case / "corpus.json"
        fixture.write_text(json.dumps(corpus, ensure_ascii=False), encoding="utf-8")
        harness = case / "TextLabelTests.swift"
        harness.write_text(HARNESS)
        run_offline_xctest("hades2_worker_text_labels", methods=["testTextLabels"],
                          inputs={"CORPUS": fixture}, test_sources=[
            worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
            worker / "Hades2RuntimeErrorPresentation.generated.swift",
            runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
            ROOT / "Sources/Backend/WorkerAdapter.swift", harness,
        ])
    print("Hades II Worker: seven label cleanups, three bilingual SJSON cases, and two error presentations passed")


if __name__ == "__main__":
    main()
