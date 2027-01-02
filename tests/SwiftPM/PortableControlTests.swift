import Foundation
import XCTest
@testable import TrainerCore

final class PortableControlTests: XCTestCase {
    func testDeclaredPercentReceiptFeedbackAndPreciseRange() throws {
        typealias Edit = GamePackWorkbench.Metric.Edit
        let decoder = JSONDecoder()
        let feedback = #""receiptFeedback":{"waiting":"sample.waiting","saved":"sample.saved","applied":"sample.applied"}"#
        let action = #""action":{"command":"set","valueParam":"value"}"#
        func edit(_ bounds: String, _ notice: String = "") throws -> Edit {
            try decoder.decode(Edit.self, from: Data(("{" + bounds + "," + action + notice + "}").utf8))
        }
        let percent = try edit(#""percent":{"minimum":100,"maximum":2000,"step":100,"factor":true,"reset":1}"#, "," + feedback)
        XCTAssertEqual(percent.receiptFeedback?.waiting, "sample.waiting")
        XCTAssertEqual(percent.receiptFeedback?.saved, "sample.saved")
        XCTAssertEqual(percent.receiptFeedback?.applied, "sample.applied")
        guard case let .percent(declared) = percent.bounds, let field = declared.editor else { return XCTFail("percent edit") }
        XCTAssertEqual(field.declaredRejection(.invalidStep), .init(key: "host.percent.steppedRange", arguments: ["100","2000","100","100","200"]))
        XCTAssertEqual(field.declaredRejection(.outsideRange), field.declaredRejection(.invalidStep))
        XCTAssertEqual(field.rejection(.invalidStep), .init(key: "host.percent.invalid"))
        XCTAssertEqual(TrainerPercentField.wholeGameSpeed.declaredRejection(.outsideRange), .init(key: "host.percent.wholeRange", arguments: ["25","300"]))
        XCTAssertEqual(TrainerPercentField.wholeGameSpeed.declaredRejection(.invalidStep), .init(key: "host.percent.wholeRange", arguments: ["25","300"]))
        XCTAssertEqual(TrainerPercentField.wholeGameSpeed.declaredRejection(.legacyFactor(percent: "150")), .init(key: "host.percent.legacyFactor", arguments: ["150"]))
        XCTAssertNil(try edit(#""count":{"minimum":0,"maximum":100}"#).receiptFeedback)
        XCTAssertThrowsError(try edit(#""count":{"minimum":0,"maximum":100}"#, "," + feedback))
        XCTAssertThrowsError(try edit(#""percent":{"minimum":0,"maximum":100}"#, #","receiptFeedback":{"waiting":"sample.waiting","saved":"sample.saved"}"#))
    }

    func testNativePercentResetAndAddedPoints() throws {
        let decoder = JSONDecoder()
        func percent(_ reset: String) throws -> GamePackWorkbench.Percent {
            try decoder.decode(GamePackWorkbench.Percent.self, from: Data((#"{"minimum":0,"maximum":100,"step":null"# + reset + "}").utf8))
        }
        let native = try percent(#","reset":null"#)
        XCTAssertTrue(native.resetsToNative)
        XCTAssertNil(native.reset)
        XCTAssertEqual(try native.editor!.parse("0"), 0)
        let zero = try percent(#","reset":0"#)
        XCTAssertFalse(zero.resetsToNative)
        XCTAssertEqual(zero.reset, 0)
        XCTAssertFalse(try percent("").resetsToNative)
        let points = try percent(#","meaning":"addedPoints""#).editor!
        XCTAssertEqual(points.display(5.5), "5.5%")
        XCTAssertEqual(try points.parse("5.5"), 5.5)
    }

    func testDeclaredSpeedKeepsExactEditingSeparateFromQuickControls() throws {
        func row(_ percent: String) throws -> GamePackWorkbench.Row {
            let json = #"{"kind":"speed","id":"speed","title":"speed","icon":"timer","action":{"command":"set","valueParam":"value"}"# + percent + "}"
            return try JSONDecoder().decode(GamePackWorkbench.Row.self, from: Data(json.utf8))
        }
        let wide = try row(#","percent":{"minimum":0,"maximum":1000,"factor":true,"step":null,"reset":1}"#)
        let locale = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(try wide.speedField.parse("993.125", locale: locale), 9.93125)
        XCTAssertEqual(wide.speedGesture(wide.speedField.speedShortcutTarget(9.93125, decreasing: false)), 10)
        XCTAssertEqual(wide.speedGesture(-1), 0)
        XCTAssertThrowsError(try wide.speedField.parse("1000.01", locale: locale))
        XCTAssertEqual(TrainerSliderMapping.gameSpeed(within: wide.speedField.encodedBounds).marks, [0.1, 0.5, 1, 2, 5])
        let stepped = try row(#","percent":{"minimum":25,"maximum":303,"factor":true,"step":5,"reset":1}"#)
        XCTAssertEqual(stepped.speedGesture(3.04, rounding: .up), 3)
        XCTAssertEqual(stepped.speedGesture(0.57, rounding: .down), 0.55)
        XCTAssertThrowsError(try stepped.speedField.parse("57", locale: locale))
        let original = try row("")
        XCTAssertEqual(original.speedField.encodedBounds, 0.25...3)
        XCTAssertEqual(original.speedGesture(0.993), 0.99)
        XCTAssertThrowsError(try original.speedField.parse("99.3", locale: locale))
    }

    func testSpeedShortcutFeedbackAndContinuationAreSeparate() {
        typealias Feedback = WorkbenchState.ShortcutFeedback
        let requested = 1.12, native = Double(Float(1.12))
        func receipt(_ tag: String?, connected: Bool = true, independent: Bool = false,
                     awaitingRuntime: Bool = false, desired: Double = 1.12,
                     readback: [String: Any]? = nil) -> (Feedback, Double?) {
            var control: [String: Any] = ["value": desired]
            control["readback"] = readback
            var report: [String: Any] = ["connected": connected, "controls": ["speed": control]]
            report["shortcutFeedback"] = tag
            return WorkbenchState.speedShortcutReceipt(report, controlID: "speed", requested: requested,
                singlePrecision: true, independent: independent, awaitingRuntime: awaitingRuntime)
        }
        let setting: [String: Any] = ["kind": "setting"]
        let actual: [String: Any] = ["kind": "configured", "value": native]
        let wrong: [String: Any] = ["kind": "configured", "value": 1.0]
        func expect(_ outcome: (Feedback, Double?), _ feedback: Feedback, _ effective: Double? = nil,
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(outcome.0, feedback, file: file, line: line)
            XCTAssertEqual(outcome.1, effective, file: file, line: line)
        }
        for tag in [nil, "deferred", "completed"] as [String?] {
            expect(receipt(tag, connected: false, independent: true, readback: setting), .deferred)
            expect(receipt(tag, connected: false, readback: setting), .deferred)
            expect(receipt(tag, awaitingRuntime: true, readback: actual), .deferred)
        }
        expect(receipt("deferred", readback: actual), .deferred)
        expect(receipt("completed", readback: actual), .completed, requested)
        expect(receipt(nil, readback: actual), .completed, requested)
        expect(receipt("completed", readback: wrong), .unconfirmed)
        expect(receipt(nil, readback: wrong), .unconfirmed)
        expect(receipt("completed", readback: ["kind": "configured"]), .unconfirmed)
        expect(receipt("completed", readback: ["kind": "previous"]), .unconfirmed)
        expect(receipt("unconfirmed", readback: actual), .unconfirmed)
        expect(receipt("enabled", readback: actual), .unconfirmed)
        expect(receipt("completed", desired: 1.13, readback: actual), .unconfirmed)
        expect(receipt(nil, readback: setting), .unconfirmed)
        expect(receipt("completed", readback: setting), .unconfirmed)
        expect(receipt(nil, desired: native, readback: ["kind": "coefficient"]), .completed, native)
        expect(receipt("completed", desired: native, readback: ["kind": "coefficient"]), .completed, native)
        expect(receipt("completed", readback: ["kind": "unavailable"]), .unconfirmed)
        expect(receipt(nil, readback: ["kind": "configured"]), .unconfirmed)
        expect(receipt("completed", independent: true, readback: actual), .deferred)
        expect(receipt("unconfirmed", connected: false, independent: true, readback: setting), .unconfirmed)
        expect(receipt(nil), .completed, requested) // previous protocol's implicit coefficient
    }

    func testShortcutFeedbackBelongsToAcceptedReceipt() {
        typealias Feedback = WorkbenchState.ShortcutFeedback
        var failure = BackendFailure(code: "timeout", presentation: "timeout", diagnostic: nil,
                                     recoveryPath: nil, presentationArguments: [])
        XCTAssertFalse(Feedback.isUnconfirmed(failure))
        failure.outcomeUnknown = true
        XCTAssertTrue(Feedback.isUnconfirmed(failure))
        failure.earlierAction = true
        XCTAssertFalse(Feedback.isUnconfirmed(failure))
        let active: [String: Any] = ["connected": true, "controls": ["flag": ["value": true, "active": true]]]
        let inactive: [String: Any] = ["connected": true, "controls": ["flag": ["value": true, "active": false]]]
        XCTAssertEqual(Feedback.confirm(active, controlID: "flag", expectedToggle: true), .enabled)
        XCTAssertEqual(Feedback.confirm(inactive, controlID: "flag", expectedToggle: true), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(inactive.merging(["shortcutFeedback": "deferred"]) { _, value in value },
                                        controlID: "flag", expectedToggle: true), .deferred)
        XCTAssertEqual(Feedback.confirm(active, controlID: "flag", expectedToggle: true, independent: true), .deferred)
        func toggle(_ value: Any, _ actual: Any?, _ tag: Any? = nil, expected: Bool = false,
                    connected: Any = true, dormant: Bool = false, retired: Bool = false) -> Feedback {
            var control: [String: Any] = ["value": value, "dormant": dormant]
            control["active"] = actual
            var report: [String: Any] = ["connected": connected, "controls": ["flag": control]]
            report["shortcutFeedback"] = tag
            return Feedback.confirm(report, controlID: "flag", expectedToggle: expected, awaitingRuntime: retired)
        }
        for tag in [nil, "completed", "disabled"] as [String?] {
            XCTAssertEqual(toggle(false, true, tag), .unconfirmed) // OFF was saved; the effect is still ON.
            XCTAssertEqual(toggle(true, false, tag), .unconfirmed)
            XCTAssertEqual(toggle(false, nil, tag), .unconfirmed)
        }
        XCTAssertEqual(toggle(false, false, "disabled"), .disabled)
        // A switch sounds different on and off, also for a pack that only says "completed".
        for tag in [nil, "completed"] as [String?] {
            XCTAssertEqual(toggle(false, false, tag), .disabled)
            XCTAssertEqual(toggle(true, true, tag, expected: true), .enabled)
        }
        XCTAssertEqual(toggle(true, true, "enabled", expected: true), .enabled)
        XCTAssertEqual(toggle(false, false, "enabled"), .unconfirmed)
        XCTAssertEqual(toggle(true, true, "disabled", expected: true), .unconfirmed)
        XCTAssertEqual(toggle(false, "false", "disabled"), .unconfirmed)
        XCTAssertEqual(toggle(false, 0, "disabled"), .unconfirmed)
        XCTAssertEqual(toggle(0, false, "disabled"), .unconfirmed)
        XCTAssertEqual(toggle(false, false, "disabled", connected: 1), .unconfirmed)
        XCTAssertEqual(toggle(false, false, 123), .unconfirmed)
        XCTAssertEqual(toggle(false, false, "disabled", retired: true), .deferred)
        XCTAssertEqual(toggle(true, true, "enabled", expected: true, dormant: true), .deferred)
        XCTAssertEqual(toggle(false, true, "disabled", connected: false), .disabled) // explicitly saved offline intent
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "completed"], awaitingRuntime: true), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(active), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(nil), .unconfirmed)
        let float = Double(Float(0.6))
        let actual: [String: Any] = ["controls": ["speed": ["value": float]]]
        XCTAssertNil(WorkbenchState.confirmedSpeed(actual, controlID: "speed", requested: 0.6, singlePrecision: false))
        XCTAssertEqual(WorkbenchState.confirmedSpeed(actual, controlID: "speed", requested: 0.6, singlePrecision: true), float)
        XCTAssertNil(WorkbenchState.confirmedSpeed(actual, controlID: "another", requested: 0.6, singlePrecision: true))
        XCTAssertNil(WorkbenchState.confirmedSpeed(actual, controlID: "speed", requested: 0.7, singlePrecision: true))
        XCTAssertNil(WorkbenchState.confirmedSpeed(nil, controlID: "speed", requested: 0.6, singlePrecision: true))
        XCTAssertNil(WorkbenchState.confirmedSpeed(["controls": ["speed": ["value": true]]], controlID: "speed", requested: 1, singlePrecision: false))
        func effective(_ readback: [String: Any]? = nil, connected: Bool = true, independent: Bool = false,
                       tag: String? = nil, requested: Double = 0.6) -> Bool {
            var control: [String: Any] = ["value":float]
            control["readback"] = readback
            var report: [String: Any] = ["connected":connected,"controls":["speed":control]]
            report["shortcutFeedback"] = tag
            return WorkbenchState.speedShortcutReceipt(report,controlID:"speed",requested:requested,singlePrecision:true,
                independent:independent,awaitingRuntime:false).effectiveSpeed != nil
        }
        XCTAssertTrue(effective())
        XCTAssertTrue(effective(["kind":"coefficient"]))
        XCTAssertTrue(effective(["kind":"coefficient","value":float]))
        XCTAssertFalse(effective(["kind":"coefficient","value":0.5]))
        XCTAssertTrue(effective(["kind":"configured","value":float]))
        XCTAssertFalse(effective(["kind":"configured","value":0.5]))
        XCTAssertFalse(effective(["kind":"configured"]))
        XCTAssertFalse(effective(["kind":"setting"]))
        XCTAssertFalse(effective(["kind":"previous"]))
        XCTAssertFalse(effective(["kind":"unavailable"]))
        XCTAssertFalse(effective(connected:false))
        XCTAssertFalse(effective(independent:true))
        XCTAssertFalse(effective(tag:"unconfirmed"))
        XCTAssertFalse(effective(requested:0.7))
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "enabled"]), .enabled)
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "completed"], independent: true), .completed)
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "enabled"], controlID: "flag", expectedToggle: true, independent: true), .unconfirmed)
        let disabled: [String: Any] = ["shortcutFeedback": "disabled", "controls": ["flag": ["value": false]]]
        XCTAssertEqual(Feedback.confirm(disabled, controlID: "flag", expectedToggle: false, independent: true), .disabled)
        XCTAssertEqual(Feedback.confirm(disabled, controlID: "flag", expectedToggle: true, independent: true), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "disabled"], controlID: "flag", expectedToggle: false, independent: true), .unconfirmed)
        let unconfirmedOff: [String: Any] = ["shortcutFeedback": "disabled", "controls": ["flag": ["value": true]]]
        XCTAssertEqual(Feedback.confirm(unconfirmedOff, controlID: "flag", expectedToggle: false, independent: true), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(["shortcutFeedback": "not_known"]), .unconfirmed)
        XCTAssertEqual(Feedback.confirm(["connected": false]), .deferred)
    }

    func testDisableAllFeedbackUsesConfirmedLiveReceipt() {
        let reset = WorkbenchState.ReceiptExpectation.disableAll
        func confirm(_ tag: String?, connected: Any? = true, independent: Bool = false,
                     awaiting: Bool = false) -> WorkbenchState.ShortcutFeedback {
            var report: [String: Any] = [:]
            report["connected"] = connected
            report["shortcutFeedback"] = tag
            return reset.confirm(report, independent: independent, awaitingRuntime: awaiting)
        }
        // The released Dead Cells and Dave Packs use completed for a live reset.
        for tag in ["completed", "disabled"] {
            XCTAssertEqual(confirm(tag), .disabled)
            XCTAssertEqual(confirm(tag, connected: false), .deferred)
            XCTAssertEqual(confirm(tag, independent: true), .deferred)
            XCTAssertEqual(confirm(tag, awaiting: true), .unconfirmed)
            XCTAssertEqual(confirm(tag, connected: nil), .unconfirmed)
            XCTAssertEqual(confirm(tag, connected: "true"), .unconfirmed)
        }
        XCTAssertEqual(confirm("deferred"), .deferred)
        XCTAssertEqual(confirm("unconfirmed", independent: true), .unconfirmed)
        XCTAssertEqual(confirm("enabled"), .unconfirmed)
        XCTAssertEqual(confirm(nil), .unconfirmed)
    }

    func testOperationFeedbackRequiresItsOwnEffectEvidence() {
        typealias Expectation = WorkbenchState.ReceiptExpectation
        let value = Expectation.value("factor", expected: .init(number: 1.5))
        func reading(_ readback: [String: Any]? = nil, connected: Bool = true,
                     tag: String? = nil, actual: Any = 1.5) -> [String: Any] {
            var control: [String: Any] = ["value": actual]
            control["readback"] = readback
            var report: [String: Any] = ["connected": connected, "controls": ["factor": control]]
            report["shortcutFeedback"] = tag
            return report
        }
        func confirm(_ report: [String: Any], independent: Bool = false, awaiting: Bool = false) -> WorkbenchState.ShortcutFeedback {
            value.confirm(report, independent: independent, awaitingRuntime: awaiting)
        }
        XCTAssertEqual(confirm(reading()), .completed)
        XCTAssertEqual(confirm(reading(tag: "completed", actual: 1.25)), .unconfirmed)
        XCTAssertEqual(confirm(reading(tag: "unconfirmed")), .unconfirmed)
        XCTAssertEqual(confirm(reading(["kind": "setting"], connected: false)), .deferred)
        XCTAssertEqual(confirm(reading(["kind": "setting"])), .deferred)
        XCTAssertEqual(confirm(reading(["kind": "configured"])), .deferred)
        XCTAssertEqual(confirm(reading(["kind": "configured", "value": 1.25])), .unconfirmed)
        XCTAssertEqual(confirm(reading(["kind": "configured", "value": 1.5])), .completed)
        XCTAssertEqual(confirm(reading(["kind": "coefficient", "value": 1.25])), .unconfirmed)
        XCTAssertEqual(confirm(reading(["kind": "coefficient", "value": 1.5])), .completed)
        let relative = Expectation.value("factor", expected: .init(number: 130), relative: true)
        let composite = reading(["kind":"configured","value":150], tag:"completed", actual:130)
        XCTAssertEqual(relative.confirm(composite, independent:false, awaitingRuntime:false), .completed)
        XCTAssertEqual(Expectation.value("factor", expected:.init(number:130)).confirm(composite, independent:false, awaitingRuntime:false), .unconfirmed)
        XCTAssertEqual(relative.confirm(reading(["kind":"configured","value":150], tag:"completed", actual:120), independent:false, awaitingRuntime:false), .unconfirmed)
        XCTAssertEqual(relative.confirm(reading(["kind":"configured","value":150], actual:130), independent:false, awaitingRuntime:false), .unconfirmed)
        XCTAssertEqual(confirm(reading(["kind": "previous"])), .unconfirmed)
        XCTAssertEqual(confirm(reading(["kind": "unavailable"])), .unconfirmed)
        XCTAssertEqual(confirm(reading(), independent: true), .deferred)
        XCTAssertEqual(confirm(reading(), awaiting: true), .deferred)
        XCTAssertEqual(confirm(reading(tag: "deferred")), .deferred)
        let reset = Expectation.value("factor", expected: .null)
        XCTAssertEqual(reset.confirm(reading(connected: false, actual: NSNull()), independent: true, awaitingRuntime: false), .deferred)
        XCTAssertEqual(reset.confirm(reading(actual: 0), independent: false, awaitingRuntime: false), .unconfirmed)
        let resource = Expectation.resource("resources", item: "gold", expected: .bool(true), lock: true)
        func lockReading(_ locked: Bool, active: Any?) -> [String: Any] {
            var item: [String: Any] = ["locked": locked]
            item["active"] = active
            return ["connected": true, "controls": ["resources": ["resource": ["items": ["gold": item]]]]]
        }
        let resources = lockReading(true, active: true)
        XCTAssertEqual(resource.confirm(resources, independent: false, awaitingRuntime: false), .completed)
        XCTAssertEqual(resource.confirm(lockReading(true, active: false), independent: false, awaitingRuntime: false), .deferred)
        XCTAssertEqual(resource.confirm(lockReading(true, active: nil), independent: false, awaitingRuntime: false), .deferred)
        let release = Expectation.resource("resources", item: "gold", expected: .bool(false), lock: true)
        XCTAssertEqual(release.confirm(lockReading(false, active: true), independent: false, awaitingRuntime: false), .unconfirmed)
        // A legacy selected-OFF receipt proves the durable clear, not the
        // separate native effect. Malformed or contradictory proof never does.
        XCTAssertEqual(release.confirm(lockReading(false, active: nil), independent: false, awaitingRuntime: false), .deferred)
        for invalid in [NSNull(), "false", 0] as [Any] {
            XCTAssertEqual(release.confirm(lockReading(false, active: invalid), independent: false, awaitingRuntime: false), .unconfirmed)
        }
        XCTAssertEqual(release.confirm(lockReading(false, active: false), independent: false, awaitingRuntime: false), .completed)
        XCTAssertEqual(resource.confirm(resources, independent: true, awaitingRuntime: false), .deferred)
        XCTAssertEqual(Expectation.resource("resources", item: "other", expected: .bool(true), lock: true)
            .confirm(resources, independent: false, awaitingRuntime: false), .unconfirmed)
        XCTAssertEqual(Expectation.action.confirm(["connected": true], independent: false, awaitingRuntime: false), .unconfirmed)
        XCTAssertEqual(Expectation.action.confirm(["connected": false], independent: true, awaitingRuntime: false), .unconfirmed)
        XCTAssertEqual(Expectation.action.confirm(["shortcutFeedback": "completed"], independent: true, awaitingRuntime: false), .completed)
        XCTAssertEqual(Expectation.action.confirm(["shortcutFeedback": "completed"], independent: false, awaitingRuntime: true), .unconfirmed)
        XCTAssertEqual(Expectation.action.confirm(["notice": ["tone": "information"]], independent: false, awaitingRuntime: false), .deferred)
        XCTAssertEqual(Expectation.action.confirm(["notice": ["tone": "warning"]], independent: false, awaitingRuntime: false), .unconfirmed)
        let profile = Expectation.profile("Selected")
        XCTAssertEqual(profile.confirm(["connected":false,"settings":["factor":2]], independent:true, awaitingRuntime:false), .deferred)
        XCTAssertEqual(profile.confirm(["connected":true], independent:false, awaitingRuntime:false, profileResult:["loadedProfile":"Selected"]), .completed)
        XCTAssertEqual(profile.confirm(["connected":true], independent:false, awaitingRuntime:false, profileResult:["loadedProfile":"Other"]), .unconfirmed)
        XCTAssertEqual(profile.confirm(["connected":true], independent:false, awaitingRuntime:false), .unconfirmed)
    }

    func testCountInputUsesExactBoundedNumericValues() {
        let en = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        let bounds: ClosedRange<Double> = 0...9999
        XCTAssertEqual(TrainerCountField.integer(" ５０ ", bounds: 0...9999), 50)
        XCTAssertEqual(TrainerCountField.integer("＋５", bounds: 0...9999), 5)
        for text in ["", "5.0", "1e2", "5.5", "5%", "10000", "-1", "NaN", "inf", "9 9", "9,999", "99999999999999999999999999"] {
            XCTAssertNil(TrainerCountField.integer(text, bounds: 0...9999), text)
        }
        XCTAssertEqual(TrainerCountField.number(" ５０ ", bounds: bounds, whole: true, locale: en), 50)
        XCTAssertNil(TrainerCountField.number("1e2", bounds: bounds, whole: true, locale: en))
        XCTAssertEqual(TrainerCountField.number("０", bounds: bounds, whole: true, locale: en), 0)
        XCTAssertEqual(TrainerCountField.number("9999", bounds: bounds, whole: true, locale: en), 9999)
        for text in ["", "1.0", "1.25", "50.00000000000000001", "0.9999999999999999999", "1e-4", "1e309", "NaN", "inf", "-inf", "-1", "10000", "50%", "1,5", "1 2", "0x1p2"] {
            XCTAssertNil(TrainerCountField.number(text, bounds: bounds, whole: true, locale: en), text)
        }
        XCTAssertEqual(TrainerCountField.number(" １２.５ ", bounds: bounds, whole: false, locale: en), 12.5)
        XCTAssertEqual(TrainerCountField.number("１２，５", bounds: bounds, whole: false, locale: de), 12.5)
        XCTAssertNil(TrainerCountField.number("１２，０", bounds: bounds, whole: true, locale: de))
        for text in ["1,2", "1e2", "1e-400", "1e309", "1.000000000000000001", "NaN", "inf", "-1", "10000", "50%"] {
            XCTAssertNil(TrainerCountField.number(text, bounds: bounds, whole: false, locale: en), text)
        }
        for text in ["1,2,3", "1.2,3", "1 2,3"] {
            XCTAssertNil(TrainerCountField.number(text, bounds: bounds, whole: false, locale: de), text)
        }
        XCTAssertEqual(TrainerCountField.integer("9007199254740993", bounds: 0...Int.max), 9007199254740993)
        XCTAssertNil(TrainerCountField.number("9007199254740993", bounds: 0...Double(Int.max), whole: true, locale: en))
        XCTAssertNil(TrainerCountField.number("9007199254740993", bounds: 0...Double(Int.max), whole: false, locale: en))
        XCTAssertEqual(TrainerCountField.rangeFeedback(0...9999), .init(key: "host.count.range", arguments: ["0", "9999"]))
        XCTAssertEqual(TrainerCountField.rangeFeedback(1.0...100.0, whole: true), .init(key: "host.count.range", arguments: ["1", "100"]))
        XCTAssertEqual(TrainerCountField.rangeFeedback(0.05...5.0, whole: false), .init(key: "host.number.range", arguments: ["0.05", "5"]))
        XCTAssertEqual(TrainerCountField.secondsFeedback(maximum: 999_999), .init(key: "host.clock.range", arguments: ["999999"]))
        XCTAssertEqual(TrainerCountField.seconds(" １０：０５ ", maximum: 999_999), 605)
        XCTAssertEqual(TrainerCountField.seconds("９９９９９９", maximum: 999_999), 999_999)
        XCTAssertEqual(TrainerCountField.seconds("16666:39", maximum: 999_999), 999_999)
        for text in ["1:60", "-1:00", "16666:40", "1:2:3", "1.0", "1e2", "", "inf"] {
            XCTAssertNil(TrainerCountField.seconds(text, maximum: 999_999), text)
        }
    }

    func testPercentEncodingAndValidation() throws {
        let de = Locale(identifier: "de_DE")
        let factor = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "sample",
                                         percent: 0...10000, reset: 100)
        let percent = TrainerPercentField(.relativeScale, encodedAs: .percentage, basis: "sample", percent: 0...1000)
        let probability = TrainerPercentField(.absoluteProbability, encodedAs: .percentage, basis: "roll", percent: 0...100)
        let wholeFactor = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "count", percent: 100...2000, step: 100)
        func reject(_ f: TrainerPercentField, _ s: String, _ expected: TrainerPercentField.InputError,
                    locale: Locale = Locale(identifier: "en_US")) {
            do { _ = try f.parse(s, locale: locale); XCTFail("accepted \(s)") }
            catch { XCTAssertTrue(error as? TrainerPercentField.InputError == expected, "\(s): \(error)") }
        }
        func expect(_ f: TrainerPercentField, _ input: String, _ number: Double, _ text: String, locale: Locale = Locale(identifier: "en_US")) throws {
            let result = try f.parse(input, locale: locale)
            XCTAssertTrue(result == number && f.display(result) == text, "\(input) -> \(result) -> \(f.display(result))")
        }
        try expect(factor, "150", 1.5, "150%")
        try expect(factor, " １５０％ ", 1.5, "150%")
        try expect(factor, "236%", 2.36, "236%")
        try expect(factor, "0.05%", 0.0005, "0.05%")
        try expect(factor, "125.55", 1.2555, "125.55%")
        try expect(factor, "125,55%", 1.2555, "125.55%", locale: de)
        try expect(factor, "  ", 1, "100%")
        try expect(factor, "10000%", 100, "10000%")
        try expect(percent, "80.1234%", 80.1234, "80.1234%")
        try expect(percent, "150", 150, "150%")
        try expect(probability, "0", 0, "0%")
        try expect(wholeFactor, "200%", 2, "200%")
        for (input, encoded, display) in [("25%", 0.25, "25%"), ("112.5%", 1.125, "112.5%"),
                                          ("236%", 2.36, "236%"), ("0%", 0, "0%"), ("800%", 8, "800%")] {
            try expect(.gameSpeed, input, encoded, display)
        }
        XCTAssertTrue(TrainerPercentField.gameSpeed.offset(1.125, by: 10) == 1.225)
        XCTAssertTrue(TrainerPercentField.gameSpeed.offset(1.2, by: -10) == 1.1)
        XCTAssertTrue(TrainerPercentField.gameSpeed.offset(8, by: 10) == 8.1)
        XCTAssertTrue(TrainerPercentField.gameSpeed.offset(0, by: -10) == 0)
        XCTAssertTrue(TrainerPercentField.wholeGameSpeed.offset(0.25, by: -10) == 0.25)
        try expect(.gameSpeed, "", 1, "100%")
        try expect(.wholeGameSpeed, "", 1, "100%")
        try expect(.wholeGameSpeed, "25%", 0.25, "25%")
        try expect(.wholeGameSpeed, "125%", 1.25, "125%")
        reject(.wholeGameSpeed,"112.5%",.invalidStep)
        reject(.wholeGameSpeed,"0%",.outsideRange)
        reject(factor,"1.000000000000000000001%",.invalid)
        XCTAssertTrue(TrainerPercentField.wholeGameSpeed.display(1.125)=="112.5%")
        XCTAssertTrue(TrainerPercentField.wholeGameSpeed.display(2.675)=="267.5%")

        reject(probability, "150", .outsideRange)
        reject(wholeFactor, "150%", .invalidStep)
        reject(wholeFactor, "99.9999999999999999%", .outsideRange)
        for text in ["", "%", "50%%", "infinity", "nan", "1e900", "1,234.5", "10,000", "1 000", "++4", "١٢٣", "40%5"] {
            reject(percent, text, .invalid)
        }
        for text in ["2×", "2x", "2X"] { reject(factor, text, .legacyFactor(percent: "200")) }
        for input in ["100","150","200"] {
            let first = try factor.parse(input) * 80, second = try percent.parse(input) * 80 / 100
            XCTAssertTrue(first == second)
        }
    }

    func testSpeedMappingAndDragCancellation() {
        for (range, step, mapping) in [(0.1...5.0, 0.1, TrainerSliderMapping.gameSpeed),
                                       (0.25...3.0, 0.05, .wholeGameSpeed)] {
            XCTAssertTrue(mapping.range == range && mapping.step == step)
            XCTAssertTrue(mapping.position(for: 0) == 0 && mapping.position(for: 8) == 1)
            let tick = mapping.value(at: mapping.position(for: 0.3))
            XCTAssertTrue(tick == 0.3 && TrainerPercentField.gameSpeed.display(tick) == "30%")
            for detent in [0.5, 1, 2] {
                let detentPosition = mapping.position(for: detent)
                XCTAssertTrue(mapping.value(at: mapping.settledPosition(detentPosition + 0.02)) == detent)
            }
            XCTAssertTrue(mapping.value(at: 0) == range.lowerBound && mapping.value(at: 1) == range.upperBound)
            let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
            var drag = TrainerSliderDrag()
            let start = mapping.position(for: 1)
            let pointer = geometry.x(at: start)
            let end = geometry.x(at: mapping.position(for: 2))
            XCTAssertTrue(drag.update(startX: pointer, pointerX: end, currentPosition: start, geometry: geometry) != nil)
            drag.cancel()
            XCTAssertTrue(drag.finish(pointerX: end, geometry: geometry) == nil)
            XCTAssertTrue(drag.update(startX: pointer, pointerX: end, currentPosition: start, geometry: geometry) != nil)
            let release = drag.finish(pointerX: end, geometry: geometry)
            XCTAssertTrue(release.map { mapping.value(at: mapping.settledPosition($0)) } == 2)
            XCTAssertTrue(drag.finish(pointerX: end, geometry: geometry) == nil)
        }
    }

    func testSliderInteractionAndPickerSizing() {
        func approx(_ a: Double, _ b: Double, _ eps: Double = 0.000001) -> Bool { abs(a - b) <= eps }

        let mapping = TrainerSliderMapping.anchoredLogarithmic(
            values: [0.1, 0.5, 1.0, 2.0, 5.0],
            step: 0.1,
            detents: [0.5, 1.0, 2.0],
            magnetDistance: 0.10,
            settleDistance: 0.04
        )

        let expectedAnchors: [(Double, Double)] = [
            (0.1, 0.0), (0.5, 0.25), (1.0, 0.5), (2.0, 0.75), (5.0, 1.0)
        ]
        for (value, position) in expectedAnchors {
            if !approx(mapping.position(for: value), position) { XCTFail("anchor \(value)"); return }
        }
        if mapping.marks != [0.1, 0.5, 1.0, 2.0, 5.0] { XCTFail("visible marks"); return }
        if !approx(mapping.position(for: 20.0), 1.0) { XCTFail("visual clamp"); return }

        for value in [0.1, 0.2, 0.5, 0.8, 1.0, 1.5, 2.0, 3.0, 4.4, 5.0] {
            if !approx(mapping.rawValue(at: mapping.position(for: value)), value, 0.00001) {
                XCTFail("roundtrip \(value)"); return
            }
        }

        let one = mapping.position(for: 1.0)
        let strong = one + 0.030
        let soft = one + 0.070
        let outside = one + 0.110

        let strongMagnet = mapping.magnetizedPosition(strong)
        if !(strongMagnet > one && strongMagnet < strong) { XCTFail("magnetic pull"); return }
        if strongMagnet - one > 0.015 { XCTFail("magnetic pull must be perceptible"); return }
        if strongMagnet - one < 0.003 { XCTFail("magnet must not pin pointer motion"); return }

        let softMagnet = mapping.magnetizedPosition(soft)
        if !(softMagnet > one && softMagnet < soft) { XCTFail("soft magnetic pull"); return }
        if !approx(mapping.magnetizedPosition(outside), outside) { XCTFail("magnet range"); return }

        if !approx(mapping.settledPosition(strong), one) { XCTFail("release snap core"); return }
        if !approx(mapping.settledPosition(soft), softMagnet) { XCTFail("release keeps continuous visual position"); return }
        if !approx(mapping.settledPosition(outside), outside) { XCTFail("release outside range"); return }

        var previous = mapping.magnetizedPosition(one - 0.10)
        for i in 1...200 {
            let p = one - 0.10 + Double(i) * 0.001
            let current = mapping.magnetizedPosition(p)
            if current + 0.0000001 < previous { XCTFail("magnetic curve monotonic"); return }
            previous = current
        }
        if abs(mapping.magnetizedPosition(one - 0.0001) - mapping.magnetizedPosition(one + 0.0001)) > 0.0001 {
            XCTFail("magnetic center continuity"); return
        }
        if abs(mapping.magnetizedPosition(one + 0.0999) - (one + 0.0999)) > 0.0001 {
            XCTFail("magnetic edge continuity"); return
        }

        let freePosition = 0.37
        let approximateValue = mapping.value(at: freePosition)
        if !approx(mapping.settledPosition(freePosition), mapping.magnetizedPosition(freePosition)) {
            XCTFail("non-detent position must remain continuous"); return
        }
        if approx(mapping.position(for: approximateValue), freePosition, 0.0005) {
            XCTFail("readout quantization must not define thumb position"); return
        }

        let a = mapping.rawValue(at: 0.61)
        let b = mapping.rawValue(at: 0.611)
        if approx(a, b, 0.000001) { XCTFail("continuous curve"); return }
        if !approx(mapping.value(at: mapping.position(for: 2.36)), 2.4) { XCTFail("effect step"); return }

        // Test the production gesture owner with physical points, including starts
        // away from the thumb, grab offsets, reversals, revocation and duplicate ends.
        let geometry = TrainerSliderGeometry(width: 220, thumbDiameter: 20)
        var drag = TrainerSliderDrag()
        for position in [0.0, 0.25, 0.5, 0.75, 1.0] {
            drag.reset()
            let x = geometry.x(at: position)
            let previous = position < 0.5 ? 1.0 : 0.0
            guard let preview = drag.update(startX: x, pointerX: x,
                currentPosition: previous, geometry: geometry) else { XCTFail("missing track preview"); return }
            if !approx(preview, position) { XCTFail("track click retained old thumb offset"); return }
            guard let release = drag.finish(pointerX: x, geometry: geometry) else { XCTFail("missing click commit"); return }
            if !approx(release, position) || drag.isActive { XCTFail("click completion"); return }
            if drag.finish(pointerX: x, geometry: geometry) != nil { XCTFail("duplicate end committed twice"); return }
        }

        let start = geometry.x(at: 0.5) + 7
        guard let initial = drag.update(startX: start, pointerX: start,
            currentPosition: 0.5, geometry: geometry) else { XCTFail("missing thumb press"); return }
        if !approx(initial, 0.5) { XCTFail("thumb grab jumped"); return }
        for offset in [1.0, 14.0, -8.0, -9.0, 32.0, 0.0] {
            guard let position = drag.update(startX: start, pointerX: start + offset,
                currentPosition: 0.1, geometry: geometry) else { XCTFail("missing drag update"); return }
            if !approx(geometry.x(at: position), geometry.x(at: 0.5) + offset) {
                XCTFail("pointer tracking lost offset, followed an observation or lagged on reversal"); return
            }
        }
        drag.cancel()
        if drag.isActive { XCTFail("cancel retained active drag"); return }
        if drag.update(startX: start, pointerX: start + 30,
            currentPosition: 0.1, geometry: geometry) != nil { XCTFail("cancelled gesture restarted before release"); return }
        if drag.finish(pointerX: start + 30, geometry: geometry) != nil { XCTFail("cancelled gesture committed"); return }
        if drag.update(startX: 10, pointerX: 10,
            currentPosition: 0.5, geometry: geometry) == nil { XCTFail("new gesture did not recover"); return }
        drag.reset()
        if drag.finish(pointerX: 100, geometry: geometry) != nil { XCTFail("system-reset gesture committed"); return }

        for width in [0.0, 12.0, 24.0, 80.0, 800.0] {
            let narrow = TrainerSliderGeometry(width: width, thumbDiameter: 20)
            for pointer in [-100.0, 0.0, 8.0, width, width + 100] {
                let position = narrow.position(at: pointer)
                if !position.isFinite || !(0...1).contains(position) { XCTFail("degenerate or narrow geometry"); return }
                let x = narrow.x(at: position)
                if !x.isFinite || x < 0 || x > max(width, 0) { XCTFail("thumb escaped control bounds"); return }
            }
        }

        // Magnetic preview affects the value, never the pointer geometry. The release
        // is then represented by the exact quantized value rather than a stale raw x.
        drag.reset()
        let raw = one + 0.03
        guard let precise = drag.update(startX: geometry.x(at: raw), pointerX: geometry.x(at: raw),
            currentPosition: 0, geometry: geometry) else { XCTFail("missing detent preview"); return }
        if !approx(precise, raw) { XCTFail("detent pinned pointer geometry"); return }
        let final = mapping.value(at: mapping.settledPosition(drag.finish(
            pointerX: geometry.x(at: raw), geometry: geometry)!))
        if !approx(final, 1.0) || !approx(mapping.position(for: final), one) { XCTFail("detent release"); return }


        func pickerWidth(_ row: CGFloat, _ trailing: [CGFloat], _ label: CGFloat = 200) -> CGFloat {
            TrainerPickerActionSizing.width(
                rowWidth: row,
                labelWidth: label,
                trailingWidths: trailing,
                minimumWidth: 216,
                maximumWidth: 420
            )
        }
        XCTAssertTrue(pickerWidth(716, [83.5, 88]) == 288.5, "minimum window width allocation")
        XCTAssertTrue(pickerWidth(1006, [83.5, 88]) == 420, "wide window fills capped picker lane")
        XCTAssertTrue(pickerWidth(716, [95.5, 88]) == 276.5, "localized shortcut changes allocation")
        XCTAssertTrue(pickerWidth(716, [88]) == 388, "missing shortcut does not create a phantom gap")
        XCTAssertTrue(pickerWidth(716, [0, 88]) == 388, "a measured zero-width shortcut must not add a gap")
        XCTAssertTrue(pickerWidth(716, []) == 420, "picker-only rows use their available lane")
        XCTAssertTrue(pickerWidth(716, [72, 88]) == 300, "numeric entry rows retain trailing controls")
        XCTAssertTrue(pickerWidth(716, [83.5, 88], 230) == 258.5, "label width is accounted for")
        XCTAssertTrue(pickerWidth(1, [83.5, 88]) == 216, "never allocate a negative width")
        XCTAssertTrue(pickerWidth(.nan, [83.5, 88]) == 216, "non-finite proposed width fallback")
        XCTAssertTrue(pickerWidth(716, [83.5, .nan]) == 216, "non-finite control fallback")
        let occupied = 200 + 8 + 3 * 16 + pickerWidth(716, [83.5, 88]) + 83.5 + 88
        XCTAssertTrue(occupied == 716, "narrow row should allocate exact remaining trailing space")
        let spare = 1006 - (200 + 8 + 3 * 16 + pickerWidth(1006, [83.5, 88]) + 83.5 + 88)
        XCTAssertTrue(spare >= 0, "wide layout overflowed instead of leaving leading gap")
    }

    func testNoticeTiming() {

        var timing = TrainerFeedbackTiming()
        let first = UUID()
        let second = UUID()
        XCTAssertTrue(timing.currentID == nil, "empty feedback should have no timer")
        timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 10)
        XCTAssertEqual(timing.currentID, first)
        timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 12)
        timing.advance(first, at: 15.99)
        XCTAssertTrue(!timing.isFading, "feedback must remain readable for six seconds")
        timing.advance(first, at: 16)
        XCTAssertTrue(timing.isFading, "readable interval should begin the fade")
        timing.advance(first, at: 16.24)
        XCTAssertTrue(timing.currentID == first, "fade should retain its identity until complete")
        timing.advance(first, at: 16.25)
        XCTAssertTrue(timing.currentID == nil, "feedback should disappear after the fade")

        timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 100)
        timing.show(second, duration: TrainerFeedbackTiming.ordinaryDuration, at: 102)
        timing.advance(first, at: 999)
        XCTAssertTrue(timing.currentID == second && !timing.isFading, "stale timer dismissed newer feedback")
        timing.advance(second, at: 107.99)
        XCTAssertTrue(!timing.isFading, "replacement did not receive a full readable interval")
        timing.advance(second, at: 108)
        XCTAssertTrue(timing.isFading, "replacement fade did not begin")
        timing.advance(second, at: 108.25)
        XCTAssertTrue(timing.currentID == nil, "replacement feedback was retained indefinitely")

        timing.show(first, duration: TrainerFeedbackTiming.errorDuration, at: 200)
        timing.advance(first, at: 207.99)
        XCTAssertTrue(!timing.isFading, "error needs eight readable seconds")
        timing.pause(first, at: 207.99)
        timing.advance(first, at: 1000)
        XCTAssertTrue(timing.currentID == first && !timing.isFading, "details interaction did not pause the error")
        timing.resume(first, at: 210.99)
        timing.advance(first, at: 210.99)
        XCTAssertTrue(!timing.isFading, "resume lost the remaining readable interval")
        timing.advance(first, at: 211.25)
        XCTAssertTrue(timing.currentID == nil, "resumed error did not expire")
        timing.show(first, duration: 8, at: 300)
        timing.pause(first, at: 302)
        timing.show(second, duration: 6, at: 303)
        timing.resume(first, at: 500)
        timing.advance(second, at: 309.25)
        XCTAssertTrue(timing.currentID == nil, "old details interaction paused a replacement")

        for index in 0..<1000 {
            timing.show(UUID(), duration: TrainerFeedbackTiming.ordinaryDuration, at: Double(index))
        }
        timing.clear()
        XCTAssertTrue(timing.currentID == nil && !timing.isFading, "clear must discard only presentation timing")

        timing.synchronize(noticeID: first, duration: 6, visible: true, paused: false, at: 1000)
        XCTAssertEqual(timing.currentID, first)
        timing.synchronize(noticeID: first, duration: 6, visible: false, paused: false, at: 1002)
        XCTAssertTrue(timing.currentID == first && timing.remainingReadableTime(at: 2000) == 4,
              "page switch lost the notice identity or remaining readable interval")
        timing.synchronize(noticeID: first, duration: 6, visible: true, paused: false, at: 2000)
        timing.advance(first, at: 2004.25)
        XCTAssertTrue(timing.currentID == nil, "returning page restarted the full notice lifetime")

        timing.synchronize(noticeID: first, duration: 6, visible: true, paused: true, at: 3000)
        timing.synchronize(noticeID: first, duration: 6, visible: false, paused: false, at: 3002)
        XCTAssertTrue(timing.remainingReadableTime(at: 4000) == 6, "hiding an already focused notice lost its pause")
        timing.synchronize(noticeID: second, duration: 8, visible: false, paused: false, at: 4000)
        XCTAssertEqual(timing.currentID, first, "hidden replacement must not start its readable interval")
        timing.synchronize(noticeID: second, duration: 8, visible: true, paused: true, at: 5000)
        XCTAssertTrue(timing.currentID == second && timing.remainingReadableTime(at: 6000) == 8,
              "replacement while focused lost its full readable interval")
        timing.synchronize(noticeID: nil, duration: 6, visible: false, paused: false, at: 6000)
        XCTAssertTrue(timing.currentID == nil, "notice removal on a hidden page retained stale timing")
    }

    func testOptionReconciliation() {
        let order = ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary", "Perfect"]
        typealias Adjustment = TrainerOrderedOptionResolution.Adjustment
        func check(_ previous: String?, _ supported: [String], expected: String?, change: Adjustment) {
            let result = TrainerOrderedOptionReconciler.resolve(
                previous: previous, supported: supported, preferredOrder: order
            )
            XCTAssertTrue(result.option == expected,
                "bad option fallback for \(String(describing: previous)) -> \(supported)")
            XCTAssertTrue(result.adjustment == change, "bad adjustment state")
        }
        check("Heroic", ["Common", "Rare", "Epic"], expected: "Epic", change: .constrainedToSupported)
        check("Heroic", ["Common", "Legendary"], expected: "Common", change: .constrainedToSupported)
        check("Rare", ["Common", "Legendary"], expected: "Common", change: .constrainedToSupported)
        check("Common", ["Legendary"], expected: "Legendary", change: .constrainedToSupported)
        check("Epic", ["Epic"], expected: "Epic", change: .none)
        check(nil, ["Perfect", "Epic"], expected: "Epic", change: .constrainedToSupported)
        check("Heroic", [], expected: nil, change: .externallyControlled)
        check(nil, [], expected: nil, change: .none)
        let unknown = TrainerOrderedOptionReconciler.resolve(
            previous: "Heroic", supported: ["NativeOnly"], preferredOrder: order
        )
        XCTAssertTrue(unknown.option == "NativeOnly")
        let repeated = TrainerOrderedOptionReconciler.resolve(
            previous: "Rare", supported: ["Common", "Rare", "Rare"], preferredOrder: order
        )
        XCTAssertTrue(repeated.option == "Rare" && repeated.adjustment == .none)
    }
}
