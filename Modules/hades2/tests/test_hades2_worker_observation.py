"""Fixed receipts for Hades II read-only observation, catalog and page parsing."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from swiftpm_offline_fixture import build_offline_fixture

HARNESS = r'''
import Foundation

typealias Object = [String: Any]

// Exercise the production Host-delta builder with a previously applied
// coefficient equal to this receipt's value, not a synthetic full reply.
let applied = try JSONSerialization.jsonObject(with: Data("""
{"connected":true,"gameSpeed":1.125,"runGold":21,"runtimeDiagnostics":{"gameSpeedAppliedValue":1.125},
 "featureErrorPresentations":{},"preferenceApplyError":null}
""".utf8)) as! Object
let receipt = Hades2PublishedState.delta(applied, previous: applied, retainsSpeedReceipt: true)
precondition(Set(receipt.keys) == ["connected", "gameSpeed", "runtimeDiagnostics",
                                  "featureErrorPresentations", "preferenceApplyError"])
precondition(receipt["connected"] as? Bool == true && receipt["gameSpeed"] as? Double == 1.125)
precondition((receipt["runtimeDiagnostics"] as? Object)?["gameSpeedAppliedValue"] as? Double == 1.125)
precondition(Hades2PublishedState.delta(applied, previous: applied, retainsSpeedReceipt: false).isEmpty)
var following = applied
following["runGold"] = 33
let ordinary = Hades2PublishedState.delta(following, previous: applied, retainsSpeedReceipt: false)
precondition(Set(ordinary.keys) == ["runGold"] && ordinary["runGold"] as? Int == 33)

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


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-h2-observation-") as temporary:
        fixture = Path(temporary) / "main.swift"
        fixture.write_text(HARNESS)
        binary = Path(temporary) / "observe"
        build_offline_fixture("hades2_observation_decoder", modules=[], flags=(), output=binary,
                              harness_sources=[ROOT / "Modules/hades2/worker/Hades2ResidentObservation.swift",
                                               ROOT / "Modules/hades2/worker/Hades2PublishedState.swift", fixture])
        names, inputs, expected = zip(*fixtures())
        actual = json.loads(subprocess.check_output([binary], input=json.dumps(inputs, ensure_ascii=False).encode()))
        assert len(actual) == len(expected)
        for name, received, baseline in zip(names, actual, expected):
            assert received == baseline, (name, str(received)[:240], str(baseline)[:240])
        print(f"Hades II worker: {len(inputs)} independent read-only observations, catalogs and page cases passed")
        print("hades2_speed_receipt_delta_ok")


if __name__ == "__main__":
    main()
