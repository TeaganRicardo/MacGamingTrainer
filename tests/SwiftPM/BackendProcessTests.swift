import Foundation
import XCTest
@testable import TrainerCore

final class BackendProcessTests: XCTestCase {
    func testReceiptBodyRetainsWireKindsAndProjection() throws {
        let line = #"""
        {"id":"r\u00e9ponse","type":"result","result":{"signed":-9223372036854775808,
        "unsigned":18446744073709551615,"negativeZero":-0,"array":[true,false,null,1.25,"0",{},[]]},
        "state":{"missingIsNotNull":null},"scalar":null,}
        """#
        let receipt = try XCTUnwrap(TrainerJSON.receipt(with: Data(line.utf8)))
        XCTAssertEqual(receipt.id, "réponse")
        XCTAssertEqual(receipt.type, "result")
        let result = try XCTUnwrap(receipt.object("result"))
        XCTAssertEqual((result["signed"] as? NSNumber)?.stringValue, String(Int64.min))
        XCTAssertEqual((result["unsigned"] as? NSNumber)?.stringValue, String(UInt64.max))
        XCTAssertEqual((result["negativeZero"] as? NSNumber)?.doubleValue.bitPattern, (-0.0 as Double).bitPattern)
        let array = try XCTUnwrap(result["array"] as? [Any])
        XCTAssertEqual(array[0] as? Bool, true)
        XCTAssertEqual(array[1] as? Bool, false)
        XCTAssertTrue(array[2] is NSNull)
        XCTAssertEqual(array[3] as? Double, 1.25)
        XCTAssertEqual(array[4] as? String, "0")
        XCTAssertEqual((array[5] as? [String: Any])?.count, 0)
        XCTAssertEqual((array[6] as? [Any])?.count, 0)
        struct ExactResult: Decodable {
            let signed: BackendValue
            let unsigned: BackendValue
            let negativeZero: BackendValue
            let array: [BackendValue]
        }
        let exact = try TrainerJSON.decode(ExactResult.self, exact: result)
        XCTAssertEqual(exact.signed, .integer(Int64.min))
        XCTAssertEqual(exact.unsigned, .unsigned(UInt64.max))
        XCTAssertTrue(exact.negativeZero.sameWireIdentity(as: .real(-0.0)))
        XCTAssertEqual(exact.array, [.bool(true), .bool(false), .null, .real(1.25), .string("0"), .object([:]), .array([])])
        // Dictionary keys which happen to be numeric are still object keys;
        // only an unkeyed container may interpret coding keys as indices.
        let savedRaw: Any = ["1": [["value": result["negativeZero"]!], result["unsigned"]!, NSNull()]]
        let saved = try TrainerJSON.decode(TrainerSaveEditorJSONValue.self, exact: savedRaw)
        XCTAssertEqual(saved, TrainerSaveEditorJSONValue(any: savedRaw))
        XCTAssertTrue(saved.jsonText.contains("18446744073709551615"))
        XCTAssertTrue(saved.jsonText.contains("-0.0"))
        XCTAssertNil(TrainerSaveEditorJSONValue.parseJSON(saved.jsonText)) // unrepresentable authored integer
        XCTAssertNil(TrainerSaveEditorJSONValue(any: [Double.infinity]))
        // Each of these is a choice of its own in a picker, also where text or numbers compare equal.
        let wires: [BackendValue] = [.null, .bool(true), .integer(1), .unsigned(1), .real(1), .decimal(1), .real(0), .real(-0.0), .unsigned(.max), .wide("18446744073709551616"),
                                     .wide("18446744073709551617"), .string("1"), .string("é"), .string("e\u{301}"), .string(""),
                                     .array([.string("a"), .string("b")]), .array([.string("as1;b")]), .array([.array([]), .null]), .array([.array([.null])]),
                                     .object(["é": .null]), .object(["e\u{301}": .null]), .object([:])]
        // Wide tokens cannot be round-tripped through Foundation JSON before checking identity.
        let keys = wires.map { Data(TrainerSaveEditorJSONValue.wireKey($0).utf8) }
        XCTAssertEqual(Set(keys).count, wires.count)
        let sameBytes = try TrainerJSON.decode(TrainerSaveEditorJSONValue.self, exact: "e\u{301}")
        XCTAssertEqual(Data(sameBytes.exactKey.utf8), Data(TrainerSaveEditorJSONValue.wireKey(.string("e\u{301}")).utf8))
        let action = try TrainerJSON.decode(TrainerSaveEditorRow.RowAction.self, exact: ["title": "Set", "operation": "set", "value": NSNull()])
        XCTAssertEqual(action.value, .null)
        let omitted = try TrainerJSON.decode(TrainerSaveEditorRow.RowAction.self, exact: ["title": "Set", "operation": "set"])
        XCTAssertNil(omitted.value)
        let navigation = try TrainerJSON.decode(TrainerSaveEditorNavigation.self, exact: savedRaw)
        XCTAssertEqual(navigation, try TrainerJSON.decode(TrainerSaveEditorNavigation.self, exact: savedRaw))
        let state = try XCTUnwrap(receipt.object("state"))
        XCTAssertTrue(state["missingIsNotNull"] is NSNull)
        XCTAssertNil(state["missing"])
        XCTAssertNil(receipt.object("scalar"))
        XCTAssertNil(receipt.object("absent"))
        XCTAssertEqual(receipt.id, "réponse")
        XCTAssertNil(try TrainerJSON.receipt(with: Data("[null, 0]".utf8)))
        // The indexed decoder shares the request parser's iterative traversal.
        // A receipt's opaque deep Save Editor data must still materialize scalars.
        let nested = String(repeating: #"{"entries":["#, count: 250)
            + #"{"leaf":[null,true,"0",18446744073709551615,-0]}"#
            + String(repeating: "]}", count: 250)
        let deep = try XCTUnwrap(TrainerJSON.receipt(with: Data(("{\"result\":" + nested + "}").utf8)))
        var body = try XCTUnwrap(deep.object("result"))
        for _ in 0..<250 { body = try XCTUnwrap((body["entries"] as? [[String: Any]])?.first) }
        let leaf = try XCTUnwrap(body["leaf"] as? [Any])
        XCTAssertTrue(leaf[0] is NSNull)
        XCTAssertEqual(leaf[1] as? Bool, true)
        XCTAssertEqual(leaf[2] as? String, "0")
        XCTAssertEqual((leaf[3] as? NSNumber)?.stringValue, String(UInt64.max))
        XCTAssertEqual((leaf[4] as? NSNumber)?.doubleValue.bitPattern, (-0.0 as Double).bitPattern)
        let duplicate = Data(#"{"state":{"private-key/path":0,"\u0070rivate-key/path":1}}"#.utf8)
        XCTAssertThrowsError(try TrainerJSON.receipt(with: duplicate)) { error in
            // Worker-supplied keys are not diagnostics: BackendProcess reports
            // the fixed message, not the repeated free-text member name.
            XCTAssertEqual(BackendDiagnostic.detail(for: error), "Duplicate key in backend receipt.")
        }
        XCTAssertThrowsError(try TrainerJSON.indexEncodedNumbers(duplicate, uniqueKeys: true)) { error in
            XCTAssertEqual(BackendDiagnostic.detail(for: error), "Duplicate JSON key 'private-key/path'.")
        }
    }

    #if os(macOS)
    func testPipeDisarmsOnlyAfterDeliveringTailAndReadingEOF() throws {
        let delivered = expectation(description: "Tail delivered")
        let closed = expectation(description: "Reader disarmed at EOF")
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let tail = Data("last bytes".utf8)
        reader.readabilityHandler = { handle in
            if let data = handle.readBackendPipeIfReady() {
                XCTAssertEqual(data, tail)
                XCTAssertNotNil(handle.readabilityHandler)
                delivered.fulfill()
            } else {
                XCTAssertNil(handle.readabilityHandler)
                handle.readabilityHandler = nil
                closed.fulfill()
            }
        }
        defer { reader.readabilityHandler = nil }
        // A stale notification after a synchronous flush must not retire an open pipe.
        XCTAssertNil(reader.readBackendPipeIfReady())
        XCTAssertNotNil(reader.readabilityHandler)
        try pipe.fileHandleForWriting.write(contentsOf: tail)
        try pipe.fileHandleForWriting.close()
        wait(for: [delivered, closed], timeout: 4, enforceOrder: true)
    }
    #endif

    func testPipeLifetime() throws {
        try runChecks("test_pipe_lifetime")
    }

    func testStdoutOrderingAndProfiling() throws {
        try runChecks("test_stdout_ordering")
    }

    func testLargeMessageLifecycle() throws {
        try runChecks("test_large_message_lifecycle")
    }

    private func runChecks(_ method: String) throws {
        let script = try XCTUnwrap(Bundle.module.url(forResource: "backend_process_checks", withExtension: "py", subdirectory: "Fixtures"))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let selector = "ReferenceTests.BackendProcessProbe/testProbe"
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).path
        #if os(macOS)
        let runner = [executable, "-XCTest", selector, Bundle(for: Self.self).bundlePath]
        #else
        let runner = [executable, selector]
        #endif
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        command.arguments = ["python3", script.path, method, root.path] + runner
        let output = Pipe()
        command.standardOutput = output
        command.standardError = output
        try command.run()
        let transcript = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        command.waitUntilExit()
        XCTAssertEqual(command.terminationStatus, 0, transcript)
    }
}

/// An isolated invocation of this same built test bundle, watched by the
/// Python driver. No extra compilation or inherited process-global settings.
final class BackendProcessProbe: XCTestCase {
    func testProbe() throws {
        guard let encoded = ProcessInfo.processInfo.environment["MGT_HOST_PROCESS_PROBE_ARGS"] else {
            throw XCTSkip("Subprocess entry point; driven by BackendProcessTests")
        }
        // The standalone XCTest driver calls this synchronous test on the main
        // thread. Preserve the original main run-loop pumping and callback order.
        try MainActor.assumeIsolated { try runProbe(encoded) }
    }

    @MainActor
    private func runProbe(_ encoded: String) throws {
        let arguments = try JSONDecoder().decode([String].self, from: Data(encoded.utf8))
        XCTAssertEqual(arguments.count, 3)
        guard arguments.count == 3 else { return }
        switch arguments[0] {
        case "pipe":
            try checkPipeLifetime(python: arguments[1], worker: arguments[2])
        case "stdout":
            try checkStdoutOrdering(python: arguments[1], worker: arguments[2])
        case "large":
            try checkLargeMessageLifecycle(args: arguments)
        default:
            XCTFail("Unknown Host process probe: \(arguments[0])")
        }
    }
}
