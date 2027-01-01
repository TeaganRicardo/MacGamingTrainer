import Foundation
import XCTest
@testable import TrainerCore

final class JSONNumericInputTests: XCTestCase {
    func testScalarPrecisionAndBounds() throws {
        let largestFiniteInteger = "179769313486231570814527423731704356798070567525844996598917476803157260780028538760589558632766878171540458953514382464234321326889464182768467546703537516986049910576551282076245490090389328944075868508455133942304583236903222948165808559332123348274797826204144723168738177180919299881250404026184124858368"
        for text in ["9007199254740993", "9007199254740993.0", "9.007199254740993e15",
                     "-9007199254740993", "1267650600228229401496703205375", "1267650600228229401496703205377",
                     "1e-10000", "1e10000"] {
            XCTAssertTrue(TrainerJSONNumericInput.number(text) == nil, "rounded integer/underflow/overflow accepted: \(text)")
        }
        for text in ["9007199254740992", "9007199254740994", "1267650600228229401496703205376", "-1267650600228229401496703205376", largestFiniteInteger, "89884656743115795386465259539451236680898848947115328636715040578866337902750481566354238661203768010560056939935696678829394884407208311246423715319737062188883946712432742638151109800623047059726541476042502884419075341171231440736956555270413618581675255342293149119973622969239858152417678164812112068608"] {
            XCTAssertTrue(TrainerJSONNumericInput.number(text) == Double(text), "exact IEEE integer refused: \(text)")
            let object = TrainerJSONNumericInput.jsonObject(from: "{\"nested\":[\(text)]}") as? [String: Any]
            let nested = object?["nested"] as? [NSNumber]
            XCTAssertTrue(nested?.first?.doubleValue == Double(text), "JSON restoration changed exact integer: \(text)")
        }
        XCTAssertTrue(TrainerJSONNumericInput.number(largestFiniteInteger) == Double.greatestFiniteMagnitude,
              "largest finite IEEE integer refused")
        XCTAssertTrue(TrainerJSONNumericInput.number("0.1") == 0.1, "ordinary fractional rounding refused")
        XCTAssertTrue(TrainerJSONNumericInput.number("4.9406564584124654e-324") == Double.leastNonzeroMagnitude,
              "nonzero subnormal refused")
        XCTAssertTrue(TrainerJSONNumericInput.number("-0.0")?.bitPattern == (-0.0 as Double).bitPattern, "negative zero input lost")
        XCTAssertTrue(TrainerJSONNumericInput.number("inf") == nil, "scalar infinity accepted")
        XCTAssertTrue(TrainerJSONNumericInput.number("-inf", allowsInfinity: true) == -.infinity, "explicit key infinity refused")
    }

    func testInvalidStructureAndNumericKinds() throws {
        XCTAssertTrue(TrainerJSONNumericInput.jsonObject(from: "{\"entries\":[{\"key\":{\"value\":9007199254740993}}]}") == nil,
              "nested rounded typed key accepted")
        XCTAssertTrue(TrainerJSONNumericInput.jsonObject(from: "[9.007199254740993e15]") == nil,
              "nested rounded exponent accepted")
        XCTAssertTrue(TrainerJSONNumericInput.jsonObject(from: "[01]") == nil, "invalid JSON number grammar accepted")
        for text in ["{1:2}", "{-0:2}", "{1.0:2}", "{1e0:2}", "{\"valid\":{1:2}}"] {
            XCTAssertTrue(TrainerJSONNumericInput.jsonObject(from: text) == nil, "numeric JSON object key accepted: \(text)")
        }
        let zero = try XCTUnwrap(TrainerJSONNumericInput.jsonObject(from: "{\"value\":-0.0}") as? [String: Any])
        XCTAssertTrue((try XCTUnwrap(zero["value"] as? NSNumber)).doubleValue.bitPattern == (-0.0 as Double).bitPattern,
              "Foundation typed JSON decode lost negative zero")
        let kinds = try XCTUnwrap(TrainerJSONNumericInput.jsonObject(from: #"[0,6,6.0,6e0,-0,9223372036854775808]"#) as? [NSNumber])
        guard kinds.count == 6 else { return XCTFail("Missing decoded numbers") }
        let decimals = kinds.map { ["f", "d"].contains(String(cString: $0.objCType)) }
        XCTAssertTrue(decimals == [false, false, true, true, true, false],
              "JSON restoration conflated structural integers and explicit IEEE values")
        XCTAssertTrue(kinds[4].doubleValue.bitPattern == (-0.0 as Double).bitPattern && kinds[5].uint64Value == 1 << 63,
              "JSON restoration lost bare signed zero or an exact unsigned integer")
        XCTAssertTrue(TrainerJSONNumericInput.jsonObject(from: #"{"text":"9007199254740993 \" 1e99999"}"#) != nil,
              "numeric text inside escaped JSON string was parsed as a number")
    }

    func testNumberGrammarPreservesExactTokensAndWideSpans() throws {
        let wide = String(repeating: "9", count: 4096)
        let tokens = ["0", "-0", "0.5", "-30.00", "1e0", "1.25E+20", "-0.02e-8",
                      "9223372036854775808", "-9223372036854775809", wide]
        let data = Data(("[" + tokens.joined(separator: ",") + "]").utf8)
        let (_, ranges) = try TrainerJSON.indexEncodedNumbers(data, uniqueKeys: true)
        XCTAssertEqual(ranges.map { String(decoding: data[$0], as: UTF8.self) }, tokens)
        let scalars = try LosslessJSONScalars(data, requireUniqueFields: true)
        XCTAssertEqual(scalars.encoded(), data)
        for index in tokens.indices {
            XCTAssertEqual(scalars.wideInteger(index), index >= 7 ? tokens[index] : nil)
        }
        for invalid in ["-", "+1", "--1", "00", "-01", "01.5", ".2", "1.", "1.e3", "1e", "1e+", "0E-",
                        "1E+-2", "1e2e3", "1.2.3", "1-2", "１", "0" + wide, wide + "."] {
            let malformed = Data(("[0,1.25," + invalid + "]").utf8)
            XCTAssertThrowsError(try TrainerJSON.indexEncodedNumbers(malformed, uniqueKeys: true))
            XCTAssertThrowsError(try LosslessJSONScalars(malformed, requireUniqueFields: true))
        }
    }

    func testUserStringsAndKeys() throws {
        let collisionText = #"{"n":"0","s:n":{"n":"1"},"s:":"s:","empty":"","escaped\"key":"s:n","\u006eested":{"n":"2"},"\u0301key":"\u0301value","array":[{"n":"0"},"s:","{\"n\":\"0\"}",0.1,true,false,null]}"#
        let collision = TrainerJSONNumericInput.jsonObject(from: collisionText) as? [String: Any]
        XCTAssertTrue(collision?["n"] as? String == "0", "user key n collided with a numeric witness")
        XCTAssertTrue((collision?["s:n"] as? [String: String])?["n"] == "1", "prefixed user key was not restored")
        XCTAssertTrue(collision?["s:"] as? String == "s:", "string marker collided with user content")
        XCTAssertTrue(collision?["empty"] as? String == "", "empty string was not restored")
        XCTAssertTrue(collision?["escaped\"key"] as? String == "s:n", "escaped string/key was not restored")
        XCTAssertTrue((collision?["nested"] as? [String: String])?["n"] == "2", "Unicode-escaped user key collided")
        XCTAssertTrue(collision?["\u{0301}key"] as? String == "\u{0301}value",
              "leading combining marks in a string/key were lost")
        let collisionArray = collision?["array"] as? [Any]
        XCTAssertTrue((collisionArray?[0] as? [String: String])?["n"] == "0", "nested user witness-shaped object collided")
        XCTAssertTrue(collisionArray?[1] as? String == "s:", "nested string marker changed")
        XCTAssertTrue(collisionArray?[2] as? String == #"{"n":"0"}"#, "witness-shaped string changed")
        XCTAssertTrue((collisionArray?[3] as? NSNumber)?.doubleValue == 0.1, "nested fraction changed")
        XCTAssertTrue(collisionArray?[4] as? Bool == true && collisionArray?[5] as? Bool == false,
              "JSON Boolean values changed")
        XCTAssertTrue(collisionArray?[6] as? NSNull != nil, "JSON null changed")
    }

    func testPlainDeclaredCountPrefillRoundTrips() {
        for (value, text) in [(0.00001, "0.00001"), (0.000001, "0.000001"),
                              (-0.00001, "-0.00001"), (1.125, "1.125"), (-0.0, "-0")] {
            XCTAssertEqual(TrainerJSONNumericInput.plainNumberText(value), text)
            XCTAssertEqual(TrainerCountField.number(text, bounds: -10...10, whole: false)?.bitPattern,
                           value.bitPattern)
        }
        let smallest = Double.leastNonzeroMagnitude
        XCTAssertEqual(TrainerJSONNumericInput.number(TrainerJSONNumericInput.plainNumberText(smallest))?.bitPattern,
                       smallest.bitPattern)
    }

    func testReadingsShowEveryWholeDigitAndAtMostSixSignificantOnes() {
        for (exact, shown) in [
            ("184.99997", "185"), ("110.00000238418579", "110"), ("99.99999", "100"), ("0.99999994", "1"),
            ("93.75", "93.75"), ("1.125", "1.125"), ("33.333333", "33.3333"), ("-0.1000000015", "-0.1"),
            ("2147483647", "2147483647"), ("9007199254740993", "9007199254740993"), ("123456789.75", "123456790"),
            ("999999.5", "1000000"), ("0.000012345678", "0.0000123457"), ("0", "0"), ("-0", "-0"), ("invalid", "invalid"),
        ] { XCTAssertEqual(TrainerJSONNumericInput.readingText(exact), shown, exact) }
    }

    func testWorkbenchWireStateAndBindingDistinguishSignedZero() {
        let plus = WorkbenchState.Control(value: .real(0.0), binding: ["owner": .object(["id": .array([.real(0.0)])])])
        let minusValue = WorkbenchState.Control(value: .real(-0.0), binding: plus.binding)
        let minusBinding = WorkbenchState.Control(value: plus.value, binding: ["owner": .object(["id": .array([.real(-0.0)])])])
        XCTAssertNotEqual(plus, minusValue)
        XCTAssertNotEqual(plus, minusBinding)
        XCTAssertFalse(WorkbenchState.Control.sameBinding(plus.binding, minusBinding.binding))
        XCTAssertTrue(WorkbenchState.Control.sameBinding(plus.binding, minusValue.binding))
        let nfc = "\u{e9}", nfd = "e\u{301}"
        XCTAssertEqual(nfc, nfd) // Ordinary String equality is intentionally different.
        let owner: BackendFields = ["scope": .array([.object([nfc: .string(nfc)])])]
        XCTAssertTrue(WorkbenchState.Control.sameBinding(owner, owner))
        XCTAssertFalse(WorkbenchState.Control.sameBinding(owner, ["scope": .array([.object([nfd: .string(nfc)])])]))
        XCTAssertFalse(WorkbenchState.Control.sameBinding(owner, ["scope": .array([.object([nfc: .string(nfd)])])]))
        XCTAssertFalse(BackendValue.integer(1).sameWireIdentity(as: .real(1)))
        XCTAssertTrue(WorkbenchState.Control.sameBinding(nil, [:]))
        XCTAssertEqual(WorkbenchState(connected: false, controls: ["field": plus]),
                       WorkbenchState(connected: false, controls: ["field": plus]))
        XCTAssertNotEqual(WorkbenchState(connected: false, controls: ["field": plus]),
                          WorkbenchState(connected: false, controls: ["field": minusValue]))
    }

    func testTypedWorkbenchWireFieldsPreserveMissingNullAndSignedZero() throws {
        let state = WorkbenchState(connected: false, controls: [
            "empty": .init(), "explicit": .init(value: .null),
            "zero": .init(binding: ["ids": .array([.real(-0.0), .integer(0)])])
        ])
        let fields = try state.wireFields()
        guard case .object(let controls)? = fields["controls"],
              case .object(let empty)? = controls["empty"], case .object(let explicit)? = controls["explicit"],
              case .object(let row)? = controls["zero"], case .object(let binding)? = row["binding"],
              case .array(let ids)? = binding["ids"], ids.count == 2, case .real(let zero) = ids[0] else {
            return XCTFail("typed wire shape or signed-zero identity was lost")
        }
        XCTAssertNil(empty["value"])
        XCTAssertEqual(explicit["value"], .null)
        XCTAssertEqual(zero.bitPattern, (-0.0 as Double).bitPattern)
        XCTAssertEqual(ids[1], .integer(0))
    }

    func testOwnerRetainedSelectionRequiresCurrentExactOwnerAndChoice() throws {
        typealias State = WorkbenchState
        let action = State.Control(binding: ["native": .integer(1)])
        let owner: BackendFields = ["generation": .string("G1"), "room": .string("R1"), "witness": .real(0)]
        let choices = [State.Choice(id: "first"), State.Choice(id: "second")]
        func report(_ scope: BackendFields? = owner, options: [State.Choice] = choices,
                    connected: Bool = true, frozen: Bool = false) -> State {
            State(connected: connected, controls: [
                "subject": .init(choices: options, inputEnabled: !frozen, selectionOwner: scope),
                "operation": action
            ])
        }
        let previous = report()
        var next = report()
        next.controls["operation"]?.binding = ["native": .integer(2)]
        XCTAssertTrue(next.retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(nil).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report([:]).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(owner.merging(["room": .string("R2")]) { _, new in new })
            .retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(owner.merging(["witness": .real(-0.0)]) { _, new in new })
            .retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(options: [.init(id: "first")]).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(options: [.init(id: "second", enabled: false)]).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(options: [.init(id: "second", latched: true)]).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(connected: false).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(report(frozen: true).retainsSelection("second", inputID: "subject", from: previous))
        XCTAssertFalse(next.retainsSelection("second", inputID: "subject", from: report(nil)))
        XCTAssertFalse(next.retainsSelection("second", inputID: "subject", from: report(options: [.init(id: "first")])))
        // Only a confirmed operation may replace a retired exact choice.
        var replacement = report(options: [.init(id: "first"), .init(id: "successor")])
        replacement.controls["subject"]?.selected = .string("first")
        replacement.controls["subject"]?.selectionReplacement = .init(previous: "second", successor: "successor")
        XCTAssertEqual(replacement.replacementSelection(of: "second", inputID: "subject", from: previous), "successor")
        XCTAssertNil(replacement.replacementSelection(of: "first", inputID: "subject", from: previous))
        XCTAssertNil(replacement.replacementSelection(of: "second", inputID: "subject", from: report(nil)))
        var wrongOwner = replacement
        wrongOwner.controls["subject"]?.selectionOwner?["room"] = .string("R2")
        XCTAssertNil(wrongOwner.replacementSelection(of: "second", inputID: "subject", from: previous))
        var oldStillExists = replacement
        oldStillExists.controls["subject"]?.choices?.append(.init(id: "second"))
        XCTAssertNil(oldStillExists.replacementSelection(of: "second", inputID: "subject", from: previous))
        var disabled = replacement
        disabled.controls["subject"]?.choices = [.init(id: "first"), .init(id: "successor", enabled: false)]
        XCTAssertNil(disabled.replacementSelection(of: "second", inputID: "subject", from: previous))
        var ordinary = replacement
        ordinary.controls["subject"]?.selectionReplacement = nil
        ordinary.controls["subject"]?.selected = .string("first")
        XCTAssertNil(ordinary.replacementSelection(of: "second", inputID: "subject", from: previous))
        XCTAssertTrue(ordinary.retainsSelection("successor", inputID: "subject", from: replacement))
        XCTAssertNil(replacement.replacementSelection(of: "successor", inputID: "subject", from: ordinary))
        // Foundation may re-spell numeric zero; the Host separately adopts
        // exact raw wire kinds on receipt. A stable text/integer owner round-trips.
        let wireState = report(["generation": .string("G1"), "room": .integer(2)])
        let wire = try JSONEncoder().encode(wireState)
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: wire), wireState)
    }

    func testExplicitMetricPreEntryWire() throws {
        let grant = MetricPreEntry(token: UUID(), phase: .awaitingOwner)
        let control = WorkbenchState.Control(preEntry: grant)
        let serialized = try JSONEncoder().encode(control)
        XCTAssertEqual(try JSONDecoder().decode(WorkbenchState.Control.self, from: serialized), control)
        XCTAssertNotEqual(control, .init(preEntry: .init(token: grant.token, phase: .eligibleOwner)))
        XCTAssertNotEqual(control, .init(preEntry: .init(token: UUID(), phase: .awaitingOwner)))
        XCTAssertNil(try JSONDecoder().decode(WorkbenchState.Control.self, from: Data("{}".utf8)).preEntry)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkbenchState.Control.self, from:
            Data(#"{"preEntry":{"token":"not-a-uuid","phase":"awaitingOwner"}}"#.utf8)))
        XCTAssertEqual(grant.reportValue, .object(["token": .string(grant.token.uuidString), "phase": .string("awaitingOwner")]))
    }

    func testDisconnectedBootResetKeepsOnlyUnclaimedMetricDraft() {
        // Initial Hades II boot reports a runtimeReset before runtimeReady;
        // a disconnected draft has not yet acquired a native generation.
        XCTAssertTrue(TrainerLaunchReadinessGate.retainsUnclaimedMetricDraft(on: .runtimeReset,
            connected: false, runtimeReadinessPending: false, readyScene: false))
        XCTAssertFalse(TrainerLaunchReadinessGate.retainsUnclaimedMetricDraft(on: .runtimeReset,
            connected: true, runtimeReadinessPending: false, readyScene: false))
        XCTAssertFalse(TrainerLaunchReadinessGate.retainsUnclaimedMetricDraft(on: .runtimeReset,
            connected: false, runtimeReadinessPending: true, readyScene: false))
        XCTAssertFalse(TrainerLaunchReadinessGate.retainsUnclaimedMetricDraft(on: .runtimeReset,
            connected: false, runtimeReadinessPending: false, readyScene: true))
    }

    func testNumericPrefillRoundTrip() throws {
        for text in ["0", "-0.0", "4.9406564584124654e-324", "0.1"] {
            let restored = TrainerJSONNumericInput.jsonObject(from: text) as? NSNumber
            XCTAssertTrue(restored?.doubleValue.bitPattern == Double(text)?.bitPattern,
                  "JSON fragment changed numeric bits: \(text)")
        }
        for value in [0, -0.0, 25, 0.1, 1.0000000000000002, Double(sign: .plus, exponent: 100, significand: 1),
                      Double.leastNonzeroMagnitude, Double.greatestFiniteMagnitude] {
            let text = TrainerJSONNumericInput.numberText(value)
            XCTAssertTrue(TrainerJSONNumericInput.number(text)?.bitPattern == value.bitPattern,
                  "generated numeric prefill could not be submitted unchanged: \(text)")
            let payload: [String: Any] = ["escaped\"key": [value, true, NSNull(), "\u{0301}\\text"] as [Any]]
            let json = TrainerJSONNumericInput.jsonText(from: payload)
            let object = TrainerJSONNumericInput.jsonObject(from: json) as? [String: Any]
            let items = object?["escaped\"key"] as? [Any]
            XCTAssertTrue((items?[0] as? NSNumber)?.doubleValue.bitPattern == value.bitPattern,
                  "generated JSON prefill changed numeric bits: \(json)")
            XCTAssertTrue(items?[1] as? Bool == true && items?[2] is NSNull && items?[3] as? String == "\u{0301}\\text",
                  "JSON writer changed Boolean, null or escaped string content")
        }
        let integerJSON = TrainerJSONNumericInput.jsonText(from: ["signed": Int64.max, "unsigned": UInt64.max] as [String: Any])
        XCTAssertTrue(integerJSON.contains("9223372036854775807") && integerJSON.contains("18446744073709551615"),
              "JSON writer rounded native integer metadata through Double")
    }

    func testDiagnosticStability() throws {
        // The system diagnostic is stable even when the OS or a caller localizes
        // its error message. A first-party parser explanation is still actionable.
        for localized in ["English diagnostic from the system", "系统错误详情"] {
            let systemError = NSError(domain: NSCocoaErrorDomain, code: 3840,
                                      userInfo: [NSLocalizedDescriptionKey: localized])
            XCTAssertTrue(BackendDiagnostic.detail(for: systemError) == "NSCocoaErrorDomain (code 3840)",
                  "localized system text leaked into an operator diagnostic")
        }
        do {
            _ = try TrainerJSON.request(with: Data("[1,]".utf8))
            XCTFail("trailing comma accepted")
        } catch {
            XCTAssertTrue(BackendDiagnostic.detail(for: error) == "Trailing comma in JSON request.",
                  "first-party parser diagnostic was discarded")
        }
    }
}
