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

    private typealias Request = (id: String, command: String, params: [String: Any]?)

    private let invalidSaveRequests: [(String, [String: Any])] = [
        ("list", ["extra": NSNull()]), ("backup", ["name": false]),
        ("rename", ["snapshotId": "id", "name": "bad/name"]),
        ("set_retention", ["maxCount": 1.0, "maxBytes": 4000]),
        ("set_retention", ["maxCount": true, "maxBytes": 4000]),
        ("set_retention", ["maxCount": 1, "maxBytes": UInt64.max]),
        ("protect", ["snapshotId": "id", "protected": 1]),
        ("delete", ["snapshotId": ""]), ("open_folder", ["snapshotId": 1]),
        ("restore", ["snapshotId": "id", "preserveCurrent": NSNull()]),
        ("cancel_staged", ["snapshotId": NSNull()]), ("apply_staged", ["snapshotId": NSNull()]),
    ]

    private var saveWireRequests: [Request] {
        invalidSaveRequests.enumerated().map {
            ("save-bad-\($0.offset)", "core.save." + $0.element.0, $0.element.1)
        } + [
            ("save-root", "core.save.open_folder", ["snapshotId": NSNull()]),
            ("save-absent", "core.save.open_folder", nil),
            ("save-policy", "core.save.set_retention", ["maxCount": 3, "maxBytes": 9_007_199_254_740_991, "ignored": NSNull()]),
            ("save-list", "core.save.list", nil),
        ]
    }

    private func verifySaveWire(_ messages: [[String: Any]]) throws {
        let invalid = invalidSaveRequests.count
        for (index, message) in messages.prefix(invalid).enumerated() {
            XCTAssertEqual(message["ok"] as? Bool, false, invalidSaveRequests[index].0)
            XCTAssertEqual((message["error"] as? [String: Any])?["code"] as? String,
                           "invalid_request", invalidSaveRequests[index].0)
        }

        let successful = messages.dropFirst(invalid).map { $0["result"] as? [String: Any] }
        let root = try XCTUnwrap(successful[0]?["folder"] as? String)
        XCTAssertEqual(root, successful[1]?["folder"] as? String)
        let operation = try XCTUnwrap(successful[2]?["operation"] as? [String: Any])
        let retention = try XCTUnwrap(successful[3]?["retention"] as? [String: Any])
        XCTAssertEqual(BackendFiles.integer(operation["maxBytes"]), 9_007_199_254_740_991)
        XCTAssertEqual(BackendFiles.integer(retention["maxBytes"]), 9_007_199_254_740_991)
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
        let baseline: [Request] = [
            ("hello", "hello", [:]),
            ("1", "connect", [:]),
            ("2", "set_gold", ["value": 123]),
            ("3", "set_gold", ["value": 456]),
            ("2", "set_gold", ["value": 123]),
            ("2", "set_gold", ["value": 321]),
            ("4", "status", ["note": String(repeating: "合法\n", count: 27_000)]),
        ]
        // Preserve the initial hello and exercise offline Save before connecting,
        // reusing this Worker and its disposable home for both sets of checks.
        let save = saveWireRequests
        let requests = Array(baseline.prefix(1)) + save + Array(baseline.dropFirst())
        replies.expectedFulfillmentCount = requests.count
        var messages: [[String: Any]] = []
        try host.start(scriptURL: manifest, gameID: "reference_fixture",
                       onMessage: { messages.append($0); replies.fulfill() },
                       onProtocolError: { XCTFail($0) }, onStderr: { XCTFail($0) },
                       onTermination: { XCTAssertEqual($0, 0); ended.fulfill() })
        for (id, command, params) in requests {
            var message: [String: Any] = ["id": id, "command": command]
            if let params { message["params"] = params }
            host.send(message) { XCTAssertNil($0) }
        }
        await fulfillment(of: [replies], timeout: 10)
        host.stop()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(messages.compactMap { $0["id"] as? String }, requests.map(\.id))
        guard messages.count == requests.count else { return }
        XCTAssertEqual(messages[0]["gameID"] as? String, "reference_fixture")
        try verifySaveWire(Array(messages[1..<(1 + save.count)]))
        let observation = Array(messages.suffix(baseline.count - 1))
        XCTAssertEqual(observation[1] as NSDictionary, observation[3] as NSDictionary)
        XCTAssertEqual((observation[4]["error"] as? [String: Any])?["code"] as? String, "duplicate_conflict")
        XCTAssertEqual((observation[5]["result"] as? [String: Any])?["gold"] as? Int, 456)
    }
}
