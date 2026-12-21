"""Official label cleanup, SJSON escapes, and error presentation through Swift."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

HARNESS = r'''
import Foundation

struct SourceCase: Decodable {
    let language, filename, source: String
    let ids: [String]
}

struct FailureCase: Decodable {
    let presentation: String
    let diagnostic: String?
}

struct Corpus: Decodable {
    let labels: [String]
    let sources: [SourceCase]
    let pendingRefusals: [FailureCase]
}

let corpus = try JSONDecoder().decode(Corpus.self, from: FileHandle.standardInput.readDataToEndOfFile())
let names = corpus.sources.map { fixture in
    let index = Hades2TextIndex(language: fixture.language,
                                sources: [(fixture.filename, Data(fixture.source.utf8))])
    return index.displayNames.filter { fixture.ids.contains($0.key) }
}
let refusals: [[String: Any]] = corpus.pendingRefusals.map { row in
    let raw = WorkerFailure("lua_error", row.presentation, diagnostic: row.diagnostic)
    let presented = Hades2RuntimeErrorPresentation.present(command: "status", failure: raw)
    return ["presentation": presented.presentation, "arguments": presented.presentationArguments,
            "code": presented.code, "diagnostic": presented.diagnostic as Any]
}
let output = try JSONSerialization.data(withJSONObject: [
    "labels": corpus.labels.map(Hades2TextRendering.clean), "sources": names, "refusals": refusals
])
FileHandle.standardOutput.write(output)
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
        "pendingRefusals": [{"presentation": pending}, {"presentation": "Raw failure", "diagnostic": prefixed}],
        "sources": [
            dict(language=language, filename=filename, source=source, ids=list(expected))
            for language, filename, source, expected in rows
        ],
    }
    with tempfile.TemporaryDirectory(prefix="mgt-h2-text-labels-") as temporary:
        harness = Path(temporary) / "main.swift"
        harness.write_text(HARNESS)
        binary = Path(temporary) / "text-labels"
        build_offline_fixture("hades2_worker_text_labels", modules=[], flags=(), output=binary, harness_sources=[
            worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
            worker / "Hades2RuntimeErrorPresentation.generated.swift",
            runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
            ROOT / "Sources/Backend/WorkerAdapter.swift", harness,
        ])
        actual = json.loads(subprocess.check_output([binary], input=json.dumps(corpus, ensure_ascii=False).encode()))
    assert actual["labels"] == list(CLEANED.values()), actual["labels"]
    assert len(actual["sources"]) == len(rows)
    for (language, filename, _, expected), received in zip(rows, actual["sources"]):
        assert received == expected, (language, filename, received, expected)
    assert actual["refusals"] == [
        {"presentation": "hades2.error.residentActionPending", "arguments": [], "code": "lua_error", "diagnostic": raw}
        for raw in (pending, prefixed)
    ], actual["refusals"]
    print("Hades II Worker: seven label cleanups, three bilingual SJSON cases, and two error presentations passed")


if __name__ == "__main__":
    main()
