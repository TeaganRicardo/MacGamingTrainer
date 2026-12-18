"""Fixed receipts for Hades II read-only observation, catalog and page parsing."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation

if CommandLine.arguments.count == 2 {
    try verifyOfflineRecordedProjection(URL(fileURLWithPath: CommandLine.arguments[1]))
    exit(0)
}

typealias Object = [String: Any]
let data = FileHandle.standardInput.readDataToEndOfFile()
let fixtures = try JSONSerialization.jsonObject(with: data) as! [Object]
var observation = Hades2ResidentObservation()
var results = [Object]()
for input in fixtures {
    var result: Object = [:]
    var events = [String]()
    do {
        if let pages = input["pages"] as? [Object] {
            var index = 0
            let raw = try Hades2ResidentObservation.readPages(
                first: pages[0], resultLimit: input["limit"] as! Int,
                deadline: ContinuousClock.now.advanced(by: .seconds(input["expired"] as! Bool ? -1 : 10)),
                acknowledge: { events.append("ack") },
                readNext: { offset in
                    events.append(String(offset))
                    index += 1
                    return pages[index]
                })
            result["text"] = String(decoding: raw, as: UTF8.self)
        } else if let catalog = input["catalog"] as? Object {
            result["accepted"] = observation.acceptsCatalog(catalog, requested: input["requested"] as! String)
        } else {
            let response = try observation.consume(
                input["wire"] as! Object,
                revalidateText: { events.append("revalidate") },
                localize: { fresh in
                    events.append(fresh.keys.sorted().joined(separator: ","))
                    var projected = fresh
                    if var resources = fresh["resources"] as? [Object] {
                        resources[0]["label"] = "余烬 / Ash"
                        projected["resources"] = resources
                    }
                    return projected
                })
            result["payload"] = response.payload
            result["reset"] = response.generationReset
        }
    } catch {
        result["error"] = String(describing: error)
    }
    result["events"] = events
    result["generation"] = observation.generation ?? NSNull() as Any
    result["revision"] = observation.revision ?? NSNull() as Any
    results.append(result)
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: results))
'''


def observation(generation, revision, retained=(), **fields):
    return {"wire": dict(fields, __trainerObservation={
        "generation": generation, "revision": revision, "retained": list(retained),
    })}


def fixtures():
    def case(name, input, *, state=(None, None), events=(), **fields):
        generation, revision = state
        return name, input, dict(fields, generation=generation, revision=revision, events=list(events))

    resources = [{"count": 3, "label": "余烬 / Ash"}]
    fresh = dict(currentRunTraits=[{"id": "试验"}], elements=[], resources=resources)
    yield case("first generation projects fresh rows",
               observation("A", 1, resources=[{"count": 3}], elements=[], currentRunTraits=[{"id": "试验"}]),
               state=("A", 1), events=("revalidate", "currentRunTraits,elements,resources"), payload=fresh, reset=False)
    domains = ["resources", "elements", "currentRunTraits"]
    yield case("retained rows preserve localization and unrelated explicit null",
               observation("A", 2, domains, money=None), state=("A", 2), events=("money",),
               payload=dict(fresh, money=None), reset=False)
    handoff = {"__trainerTraitTrayHandoff": "closing"}
    yield case("tray handoff leaves the snapshot baseline intact", {"wire": handoff},
               state=("A", 2), payload=handoff, reset=False)
    yield case("fresh empty rows replace their previous collection",
               observation("A", 3, ["resources", "elements"], currentRunTraits=[]), state=("A", 3),
               events=("currentRunTraits",), payload=dict(fresh, currentRunTraits=[]), reset=False)
    for name, input, error in (
        ("revision did not advance", observation("A", 3), "Resident observation revision did not advance"),
        ("retained collection cannot also be fresh", observation("A", 4, ["resources"], resources=[]),
         "Invalid retained resident collection"),
        ("unknown retained collection", observation("A", 4, ["bad"]), "Invalid retained resident collection"),
        ("another generation cannot borrow retained rows", observation("B", 1, ["resources"]),
         "Resident collection baseline is unavailable"),
        ("boolean revision is not an integer", observation("B", True), "Invalid resident observation identity"),
        ("floating revision is not an integer", observation("B", 1.0), "Invalid resident observation identity"),
    ):
        yield case(name, input, state=("A", 3), error=error)
    yield case("new generation resets the baseline and keeps explicit null", observation("B", 1, elements=None),
               state=("B", 1), events=("revalidate", "elements"), payload={"elements": None}, reset=True)
    yield case("explicit null can be retained", observation("B", 2, ["elements"]),
               state=("B", 2), events=("",), payload={"elements": None}, reset=False)

    catalog = dict(catalogGeneration="B", boons=[], rewards=[], nativeRarityOrder=[], occurrenceTargets=[])
    for name, value, requested, accepted in (
        ("valid catalog", catalog, "B", True),
        ("catalog requires arrays", dict(catalog, rewards=None), "B", False),
        ("catalog cannot echo a different generation", dict(catalog, catalogGeneration="A"), "B", False),
        ("catalog request cannot use the old generation", catalog, "A", False),
    ):
        yield case(name, {"catalog": value, "requested": requested}, state=("B", 2), accepted=accepted)
    detached = {"connected": False}
    yield case("detached observation clears the baseline", {"wire": detached},
               events=("connected",), payload=detached, reset=False)
    yield case("retaining rows after detach requires a fresh baseline", observation("B", 3, ["elements"]),
               error="Resident collection baseline is unavailable")

    unicode = ("é", 1)
    yield case("Unicode generation creates its own baseline", observation("é", 1, resources=[{"count": 4}]),
               state=unicode, events=("revalidate", "resources"),
               payload={"resources": [{"count": 4, "label": "余烬 / Ash"}]}, reset=False)
    yield case("canonically equivalent generation is byte-distinct", observation("e\u0301", 2, ["resources"]),
               state=unicode, error="Resident collection baseline is unavailable")
    yield case("catalog identity also uses exact Unicode bytes",
               {"catalog": dict(catalog, catalogGeneration="e\u0301"), "requested": "é"},
               state=unicode, accepted=False)

    # Paged replies count UTF-8 bytes and acknowledge only a valid non-final page.
    limit = 262_144
    pieces = ["月🌙" * (limit // 10), "火" * (limit // 6), "末尾"]
    text = "".join(pieces)
    total = len(text.encode())
    pages, offset = [], 0
    for fragment in pieces:
        pages.append(dict(__trainerStatusPage=fragment, totalBytes=total, offset=offset))
        offset += len(fragment.encode())
    first_ack = ("ack", str(pages[1]["offset"]))
    second_ack = (*first_ack, "ack", str(pages[2]["offset"]))
    yield case("UTF-8 byte paging and no final acknowledgement",
               dict(pages=pages, limit=limit, expired=False), state=unicode, events=second_ack, text=text)
    yield case("expired deadline cannot acknowledge a partial reply",
               dict(pages=pages, limit=limit, expired=True), state=unicode, error="Timed out receiving resident status")
    for name, index, change, events, error in (
        ("boolean first offset", 0, {"offset": False}, (), "Unexpected resident snapshot page"),
        ("small reply not eligible for paging", 0, {"totalBytes": limit}, (), "Invalid resident status length"),
        ("later page changed declared length", 1, {"totalBytes": total + 1}, first_ack, "Unexpected resident snapshot page"),
        ("later page counted characters instead of bytes", 1, {"offset": len(pieces[0])}, first_ack,
         "Unexpected resident snapshot page"),
        ("empty fragment", 1, {"__trainerStatusPage": ""}, first_ack, "Missing resident status fragment"),
        ("final fragment exceeds declared length", 2, {"__trainerStatusPage": "比末尾更长"}, second_ack,
         "Resident status exceeds its declared length"),
    ):
        broken = pages.copy()
        broken[index] = dict(broken[index], **change)
        yield case(name, dict(pages=broken, limit=limit, expired=False), state=unicode, events=events, error=error)


def check_cached_catalog_receipts(first, replayed, conflict, *, request_id, host_version, module_version):
    identity = dict(id=request_id, type="result", gameID="hades2",
                    protocolVersion=host_version, moduleProtocolVersion=module_version)
    assert all(first[key] == value for key, value in identity.items())
    assert first["ok"] is True and replayed == first
    assert conflict == dict(identity, ok=False, error={
        "code": "duplicate_conflict", "presentation": "host.backend.error.invalidRequest",
        "diagnostic": "request id was reused with different content",
    }), conflict


def check_recorded_projection(binary, root):
    """Replay the read-only part of RecordedReads through the real projection and router."""
    module = ROOT / "Modules/hades2"
    manifest = json.loads((module / "module.json").read_bytes())
    terms = module / manifest["supportedBuild"]["referenceDirectory"] / "ui_terminology.json"

    def text(english, chinese, emoji):
        return {language: f'Id="Leaf" InheritFrom="Root" Id="Root" DisplayName="{title}" Description="{title} {emoji}"'
                for language, title in (("en", english), ("zh-CN", chinese))}

    def read(request, command="status", **params):
        return {"id": request, "command": command, "params": params}

    first = text("Root", "树根", "🌱")
    replacement = text("Ripe", "熟成", "🌾")
    # The same resident read supplies both resource and mounted-trait labels.
    rows = dict(resources=[{"id": "Leaf", "count": 12}], currentRunTraits=[{"name": "Leaf"}], elements=[])
    catalog = dict(catalogGeneration="A", rewards=[{"kind": "trait", "trait": "Leaf", "group": "exact"}],
                   boons=[], nativeRarityOrder=[], occurrenceTargets=[])
    catalog_a = read("catalog-a", "catalog", generation="A")
    frames = [
        dict(command="status", payload=observation("A", 1, **rows)["wire"]),
        dict(command="catalog", payload=catalog),
        dict(command="status", payload=observation("A", 2, tuple(rows), money=None)["wire"], text=replacement),
        dict(command="status", payload=observation("B", 1, **rows)["wire"]),
        dict(command="catalog", payload=dict(catalog, catalogGeneration="B")),
    ]
    requests = [read("hello", "hello"), read("status-a"), catalog_a, catalog_a,
                read("catalog-a", "catalog", generation="B"), read("status-retained"),
                read("status-b"), read("catalog-b", "catalog", generation="B")]
    fixture = root / "recorded-projection.json"
    fixture.write_text(json.dumps(dict(terminology=str(terms), text=first, frames=frames, requests=requests),
                                  ensure_ascii=False), encoding="utf-8")
    actual = json.loads(subprocess.check_output([binary, fixture]))
    assert actual["replayedBytes"] and actual["replays"] == 1 and actual["revalidations"] == 2
    assert actual["dispatched"] == ["status-a", "catalog-a", "status-retained", "status-b", "catalog-b"]
    replies = actual["replies"]
    assert [r["id"] for r in replies] == [r["id"] for r in requests]
    for response in replies:
        assert response["type"] == "result" and response["gameID"] == "hades2"
        assert response["protocolVersion"] == 6 and response["moduleProtocolVersion"] == 25
    assert replies[0]["ok"] is True and replies[0]["targetScope"] == {"kind": "independent"}
    check_cached_catalog_receipts(replies[2], replies[3], replies[4],
                                 request_id="catalog-a", host_version=6, module_version=25)
    for i in (1, 2, 3, 5, 6, 7):
        assert replies[i]["ok"] is True and replies[i]["targetScope"] == {"kind": "process", "pid": 4242}
    original, retained, fresh = (replies[i]["result"] for i in (1, 5, 6))
    assert all(retained[key] == original[key] for key in rows)
    assert retained["money"] is None
    for projected, names, emoji in ((original, ("Root", "树根"), "🌱"), (fresh, ("Ripe", "熟成"), "🌾")):
        en, zh = names
        resource, = projected["resources"]
        trait, = projected["currentRunTraits"]
        description = {language: {"text": f"{label} {emoji}", "textId": "Root", "unavailableValues": False}
                       for language, label in (("en", en), ("zh-CN", zh))}
        assert (resource["id"], resource["count"], resource["englishName"], resource["name"]) == ("Leaf", 12, en, zh)
        assert (trait["name"], trait["englishName"], trait["displayName"]) == ("Leaf", en, zh)
        assert resource["officialDescription"] == trait["officialDescription"] == description
        assert "__trainerObservation" not in projected
    for i, generation in ((2, "A"), (7, "B")):
        payload = replies[i]["result"]
        assert payload["catalogGeneration"] == generation and payload["boons"] == payload["nativeRarityOrder"] == []
        reward, = payload["rewards"]
        assert reward["trait"] == "Leaf"
        expected = original if generation == "A" else fresh
        assert reward["officialDescription"] == expected["resources"][0]["officialDescription"]
    print(f"Hades II worker: {len(replies)} recorded read-only receipt and projection controls passed")


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-h2-observation-") as temporary:
        fixture = Path(temporary) / "main.swift"
        fixture.write_text(HARNESS)
        binary = Path(temporary) / "observe"
        module = ROOT / "Modules/hades2"
        worker = module / "worker"
        shared = ROOT / "Sources/Backend"
        wire = ROOT / "Sources/Core/Runtime"
        # Pure projection, text and router types only; no worker entry or transport.
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            *(worker / f"{name}.swift" for name in (
                "Hades2ResidentObservation", "Hades2CatalogLocalization", "Hades2CatalogRules",
                "Hades2TextIndex", "Hades2TextRendering",
            )),
            wire / "TrainerJSON.swift", wire / "BackendWire.swift",
            shared / "WorkerAdapter.swift", shared / "WorkerRouter.swift",
            module / "tests/fixtures/Hades2OfflineRecordedProjection.swift",
            fixture,
        ])
        names, inputs, expected = zip(*fixtures())
        actual = json.loads(subprocess.check_output([binary], input=json.dumps(inputs, ensure_ascii=False).encode()))
        assert len(actual) == len(expected)
        for name, received, baseline in zip(names, actual, expected):
            assert received == baseline, (name, str(received)[:240], str(baseline)[:240])
        print(f"Hades II worker: {len(inputs)} independent read-only observations, catalogs and page cases passed")
        check_recorded_projection(binary, fixture.parent)


if __name__ == "__main__":
    main()
