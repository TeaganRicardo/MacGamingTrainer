
import Foundation
import XCTest

typealias Object = [String: Any]

final class FixtureContracts: XCTestCase {
    func testSpeedReceiptDelta() throws {
        // Exercise the production Host-delta builder with a previously applied
        // coefficient equal to this receipt's value, not a synthetic full reply.
        let applied = try JSONSerialization.jsonObject(with: Data("""
        {"connected":true,"gameSpeed":1.125,"runGold":21,"runtimeDiagnostics":{"gameSpeedAppliedValue":1.125},
         "featureErrorPresentations":{},"preferenceApplyError":null}
        """.utf8)) as! Object
        let receipt = Hades2PublishedState.delta(applied, previous: applied, retainsSpeedReceipt: true)
        XCTAssertTrue(Set(receipt.keys) == ["connected", "gameSpeed", "runtimeDiagnostics",
                                          "featureErrorPresentations", "preferenceApplyError"])
        XCTAssertTrue(receipt["connected"] as? Bool == true && receipt["gameSpeed"] as? Double == 1.125)
        XCTAssertTrue((receipt["runtimeDiagnostics"] as? Object)?["gameSpeedAppliedValue"] as? Double == 1.125)
        XCTAssertTrue(Hades2PublishedState.delta(applied, previous: applied, retainsSpeedReceipt: false).isEmpty)
        var following = applied
        following["runGold"] = 33
        let ordinary = Hades2PublishedState.delta(following, previous: applied, retainsSpeedReceipt: false)
        XCTAssertTrue(Set(ordinary.keys) == ["runGold"] && ordinary["runGold"] as? Int == 33)
    }

    func testObservationReceipts() throws {
        // A partial read or a late reply cannot create or rebind a baseline.
        var cache = OwnerBoundObservation<Data, Int>()
        let a = Data([1]), b = Data([2])
        cache.bind(a)
        XCTAssertFalse(cache.update(for: a) { $0 += 1 })
        XCTAssertTrue(cache.publish(7, for: a))
        cache.bind(b)
        XCTAssertNil(cache.value(for: b))
        XCTAssertFalse(cache.publish(9, for: a))
        XCTAssertFalse(cache.update(for: a) { $0 += 1 })
        XCTAssertTrue(cache.publish(10, for: b))
        XCTAssertTrue(cache.update(for: b) { $0 += 1 })
        XCTAssertEqual(cache.value(for: b), 11)
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CORPUS"])
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        let fixtures = try XCTUnwrap(corpus["inputs"] as? [Object])
        let names = try XCTUnwrap(corpus["names"] as? [String])
        let expected = try XCTUnwrap(corpus["expected"] as? [Object])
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
        XCTAssertEqual(results.count, expected.count)
        XCTAssertEqual(results.count, names.count)
        for ((name, received), baseline) in zip(zip(names, results), expected) {
            let actual = try JSONSerialization.data(withJSONObject: received, options: [.sortedKeys])
            let gold = try JSONSerialization.data(withJSONObject: baseline, options: [.sortedKeys])
            // Compare bytes, rather than applying Swift String Unicode equivalence.
            XCTAssertTrue(actual == gold, "\(name): \(String(decoding: actual.prefix(240), as: UTF8.self)) vs \(String(decoding: gold.prefix(240), as: UTF8.self))")
        }
    }
}
