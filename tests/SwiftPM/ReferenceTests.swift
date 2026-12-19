import Foundation
import XCTest
@testable import TrainerCore
import TrainerBackendCore

final class ReferenceTests: XCTestCase {
    func testPortableWireAndStorageNumbers() throws {
        let data = Data(#"{"wide":9007199254740993,"limit":9223372036854775807,"real":1.0,"flag":true}"#.utf8)
        let host = try XCTUnwrap(TrainerCore.TrainerJSON.object(with: data) as? [String: Any])
        let worker = try BackendFiles.json(data)
        for document in [host, worker] {
            XCTAssertEqual(BackendFiles.integer(document["wide"]), 9_007_199_254_740_993)
            XCTAssertEqual(BackendFiles.integer(document["limit"]), Int.max)
            XCTAssertNil(BackendFiles.integer(document["real"]))
            XCTAssertNil(BackendFiles.integer(document["flag"]))
        }
    }

    @MainActor
    func testReferenceWorkerThroughHost() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = root.appendingPathComponent("ContractFixtures/reference_module/module.json")
        #if os(macOS)
        let binaries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let binaries = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let worker = binaries.appendingPathComponent("reference_fixture-worker")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let host = BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                                  argumentsPrefix: ["HOME=\(home.path)", "CFFIXED_USER_HOME=\(home.path)", worker.path])
        let replies = expectation(description: "Ordered Reference replies")
        let ended = expectation(description: "Worker exited")
        let requests: [(String, String, [String: Any])] = [
            ("hello", "hello", [:]),
            ("1", "connect", [:]),
            ("2", "set_gold", ["value": 123]),
            ("3", "set_gold", ["value": 456]),
            ("2", "set_gold", ["value": 123]),
            ("2", "set_gold", ["value": 321]),
            ("4", "status", ["note": String(repeating: "合法\n", count: 27_000)]),
        ]
        replies.expectedFulfillmentCount = requests.count
        var messages: [[String: Any]] = []
        try host.start(scriptURL: manifest, gameID: "reference_fixture",
                       onMessage: { messages.append($0); replies.fulfill() },
                       onProtocolError: { XCTFail($0) }, onStderr: { XCTFail($0) },
                       onTermination: { XCTAssertEqual($0, 0); ended.fulfill() })
        for (id, command, params) in requests {
            host.send(["id": id, "command": command, "params": params]) { XCTAssertNil($0) }
        }
        await fulfillment(of: [replies], timeout: 10)
        host.stop()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(messages.compactMap { $0["id"] as? String }, requests.map { $0.0 })
        guard messages.count == requests.count else { return }
        XCTAssertEqual(messages[0]["gameID"] as? String, "reference_fixture")
        XCTAssertEqual(messages[2] as NSDictionary, messages[4] as NSDictionary)
        XCTAssertEqual((messages[5]["error"] as? [String: Any])?["code"] as? String, "duplicate_conflict")
        XCTAssertEqual((messages[6]["result"] as? [String: Any])?["gold"] as? Int, 456)
    }
}
