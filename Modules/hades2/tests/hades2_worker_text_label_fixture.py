"""Independent text-label corpus for the shared portable Worker read suite."""

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

HARNESS = (Path(__file__).parent / "fixtures/Hades2TextLabelTests.swift").read_text(encoding="utf-8")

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


def prepare_text_label_fixture(directory: Path) -> tuple[Path, list[Path]]:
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
    fixture = directory / "text-labels.json"
    fixture.write_text(json.dumps(corpus, ensure_ascii=False), encoding="utf-8")
    harness = directory / "TextLabelTests.swift"
    harness.write_text(HARNESS)
    return fixture, [
        worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
        worker / "Hades2RuntimeErrorPresentation.generated.swift",
        runtime / "TrainerJSON.swift", runtime / "BackendWire.swift",
        ROOT / "Sources/Backend/WorkerAdapter.swift", harness,
    ]
