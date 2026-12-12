"""Differential replay of Hades II's read-only resident protocol; no game or debugger."""

import copy
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from games.hades2 import resident_session as resident
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation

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


class Pages:
    pid = 42

    def acknowledge_result(self):
        self.events.append("ack")

    def execute(self, command):
        self.events.append(command.split("readStatusPage(")[1].split(",")[0])
        return json.dumps(next(self.pages))


def reference(inputs):
    transport = Pages()
    session = resident.Hades2ResidentSession(transport, bootstrap="")
    results = []
    for item in inputs:
        events = transport.events = []
        result = {"events": events}

        def localize(payload):
            events.append(",".join(sorted(payload)))
            if "resources" in payload:
                payload["resources"][0]["label"] = "余烬 / Ash"
            return payload

        try:
            if "pages" in item:
                transport.pages = iter(item["pages"][1:])
                timeout = -1 if item["expired"] else 10
                with patch.object(resident, "LUA_EXPRESSION_TIMEOUT_SECONDS", timeout):
                    result["text"] = session._read_snapshot_pages(item["pages"][0], None)
            elif "catalog" in item:
                with patch.object(transport, "execute", return_value=json.dumps(item["catalog"])), \
                     patch.object(resident, "localize_catalog", side_effect=lambda payload: payload):
                    result["accepted"] = session.catalog(item["requested"]) is not None
                events.clear()  # Only compare the decoded catalog's generation and mandatory fields.
            else:
                with patch.object(resident, "localize_catalog", side_effect=localize), \
                     patch.object(resident, "revalidate_display_names", side_effect=lambda: events.append("revalidate")):
                    result["payload"], result["reset"] = session._localize_observation(copy.deepcopy(item["wire"]))
        except (TimeoutError, ValueError) as error:
            result["error"] = str(error)
        result.update(generation=session.catalog_generation, revision=session._observation_revision)
        results.append(result)
    return results


def fixtures():
    domains = ["resources", "elements", "currentRunTraits"]
    yield observation("A", 1, resources=[{"count": 3}], elements=[], currentRunTraits=[{"id": "试验"}])
    yield observation("A", 2, domains, money=None)
    yield {"wire": {"__trainerTraitTrayHandoff": "closing"}}
    yield observation("A", 3, ["resources", "elements"], currentRunTraits=[])
    yield observation("A", 3)
    yield observation("A", 4, ["resources"], resources=[])
    yield observation("A", 4, ["bad"])
    yield observation("B", 1, ["resources"])
    yield observation("B", True)
    yield observation("B", 1.0)
    yield observation("B", 1, elements=None)
    yield observation("B", 2, ["elements"])
    catalog = dict(catalogGeneration="B", boons=[], rewards=[], nativeRarityOrder=[], occurrenceTargets=[])
    for value in (catalog, dict(catalog, rewards=None), dict(catalog, catalogGeneration="A")):
        yield {"catalog": value, "requested": "B"}
    yield {"catalog": catalog, "requested": "A"}
    yield {"wire": {"connected": False}}
    yield observation("B", 3, ["elements"])
    yield observation("é", 1, resources=[{"count": 4}])
    yield observation("e\u0301", 2, ["resources"])
    yield {"catalog": dict(catalog, catalogGeneration="e\u0301"), "requested": "é"}

    limit = resident.LUA_TRANSPORT_RESULT_LIMIT_BYTES
    pieces = ["月🌙" * (limit // 10), "火" * (limit // 6), "末尾"]
    total = len("".join(pieces).encode())
    pages, offset = [], 0
    for text in pieces:
        pages.append(dict(__trainerStatusPage=text, totalBytes=total, offset=offset))
        offset += len(text.encode())
    yield dict(pages=pages, limit=limit, expired=False)
    yield dict(pages=pages, limit=limit, expired=True)
    for index, change in [(0, {"offset": False}), (0, {"totalBytes": limit}), (1, {"totalBytes": total + 1}),
                          (1, {"offset": len(pieces[0])}), (1, {"__trainerStatusPage": ""}),
                          (2, {"__trainerStatusPage": "比末尾更长"})]:
        broken = pages.copy()
        broken[index] = dict(broken[index], **change)
        yield dict(pages=broken, limit=limit, expired=False)


with tempfile.TemporaryDirectory(prefix="mgt-h2-observation-") as temporary:
    fixture = Path(temporary) / "main.swift"
    fixture.write_text(HARNESS)
    binary = Path(temporary) / "observe"
    compile_swift_test(modules=[], flags=(), output=binary,
                       harness_sources=[ROOT / "Modules/hades2/worker/Hades2ResidentObservation.swift", fixture])
    inputs = list(fixtures())
    expected = reference(inputs)
    actual = json.loads(subprocess.check_output([binary], input=json.dumps(inputs, ensure_ascii=False).encode()))
    assert len(actual) == len(expected)
    for index, (received, baseline) in enumerate(zip(actual, expected)):
        assert received == baseline, (index, str(received)[:240], str(baseline)[:240])
    print(f"Hades II worker: {len(inputs)} resident observations, catalog and page cases match")
