import Foundation
import XCTest
@testable import TrainerCore
import TrainerBackendCore

final class ReferenceTests: XCTestCase {
    func testPackRuntimeIdentityIsBoundedVersionMetadata() throws {
        let data = Data(#"{"connected":true,"gameVersion":"1.0.6.790","runtimeRevision":"rev:42","controls":{}}"#.utf8)
        let report = try JSONDecoder().decode(WorkbenchState.self, from: data)
        XCTAssertEqual(WorkbenchState.identityToken(report.gameVersion), "1.0.6.790")
        XCTAssertEqual(WorkbenchState.identityToken(report.runtimeRevision), "rev:42")
        for invalid in ["", "two words", "/home/player", "rev\nnext", String(repeating: "a", count: 129)] {
            XCTAssertNil(WorkbenchState.identityToken(invalid))
        }
        XCTAssertNil(WorkbenchState.identityToken(nil))
    }

    func testActionLatchAndFrozenInputWireCompatibility() throws {
        let encoded = Data(#"{"connected":false,"controls":{"row":{"binding":{"epoch":1},"button":{"key":"sample.cancel"},"latched":true},"target":{"selected":"a","inputEnabled":false,"choices":[{"id":"a","latched":true,"group":"one","selected":true,"inputEnabled":false},{"id":"b","enabled":false}]},"amount":{"selected":7,"inputEnabled":false},"legacy":{"value":1}}}"#.utf8)
        let report = try JSONDecoder().decode(WorkbenchState.self, from: encoded)
        XCTAssertEqual(report.controls["row"]?.binding?["epoch"], .integer(1))
        XCTAssertEqual(report.controls["row"]?.button, .init("sample.cancel"))
        XCTAssertEqual(report.controls["row"]?.latched, true)
        XCTAssertEqual(report.controls["target"]?.inputEnabled, false)
        XCTAssertEqual(report.controls["target"]?.selected, .string("a"))
        XCTAssertEqual(report.controls["amount"]?.selected, .integer(7))
        XCTAssertEqual(report.choices("target").first?.latched, true)
        XCTAssertNil(report.choices("target").last?.latched)
        XCTAssertEqual(report.choices("target").first?.selected, true)
        XCTAssertEqual(report.choices("target").first?.inputEnabled, false)
        XCTAssertNil(report.choices("target").last?.selected)
        XCTAssertNil(report.choices("target").last?.inputEnabled)
        XCTAssertEqual(report.frozenChoices("target"), [.init(group: "one", id: "a")])
        XCTAssertNil(report.controls["legacy"]?.inputEnabled)
        XCTAssertNil(report.controls["legacy"]?.button)
        XCTAssertEqual(try JSONDecoder().decode(WorkbenchState.self, from: JSONEncoder().encode(report)), report)
        var changed = report
        changed.controls["row"]?.button = .init("sample.apply")
        XCTAssertNotEqual(changed, report)
        changed = report
        changed.controls["row"]?.latched = false
        XCTAssertNotEqual(changed, report)
        changed = report
        changed.controls["target"]?.inputEnabled = true
        XCTAssertNotEqual(changed, report)
        changed = report
        changed.controls["target"]?.choices?[0].latched = false
        XCTAssertNotEqual(changed, report)
        changed = report
        changed.controls["target"]?.choices?[0].selected = false
        XCTAssertNotEqual(changed, report)
        changed = report
        changed.controls["target"]?.choices?[0].inputEnabled = true
        XCTAssertNotEqual(changed, report)
        XCTAssertTrue(changed.frozenChoices("target").isEmpty)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkbenchState.self, from: Data(
            #"{"connected":false,"controls":{"target":{"inputEnabled":"false"}}}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(WorkbenchState.self, from: Data(
            #"{"connected":false,"controls":{"row":{"button":"not-localized-text"}}}"#.utf8)))
    }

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

    func testDeclaredSupportedBuildUUIDUsesVerifiedManifestReader() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let export = directory.appendingPathComponent("exported.json")
        let pack = directory.appendingPathComponent("pack.json")
        let build = #""supportedBuild":{"uuid":"01234567-89ab-cdef-0123-456789abcdef"}"#
        let expected = try XCTUnwrap(UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF"))
        let legacy = Data(("{"+build+",}").utf8)
        let validPack = Data((#"{"packSchemaVersion":1,"moduleProtocolVersion":1,"resources":[],"# + build + "}").utf8)
        try legacy.write(to: export)
        XCTAssertEqual(try BackendFiles.supportedBuildUUID(at: export), expected)
        try validPack.write(to: pack)
        XCTAssertEqual(try BackendFiles.supportedBuildUUID(at: pack), expected)
        try legacy.write(to: pack)
        XCTAssertThrowsError(try BackendFiles.supportedBuildUUID(at: pack))
        for invalid in [#"{}"#, #"{"supportedBuild":{"uuid":null}}"#, #"{"supportedBuild":{"uuid":7}}"#,
                        #"{"supportedBuild":{"uuid":"not-a-uuid"}}"#,
                        #"{"packSchemaVersion":null,"# + build + "}"] {
            try Data(invalid.utf8).write(to: export)
            XCTAssertThrowsError(try BackendFiles.supportedBuildUUID(at: export))
        }
    }

    func testManifestDataReaderUsesPackMarkerBeforeTypedProjection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let exported = directory.appendingPathComponent("exported-module.json")
        let legacy = Data(#"{"protocolVersion":1,"nested":{"packSchemaVersion":2},}"#.utf8)
        try legacy.write(to: exported)
        // Marker-free legacy data is returned unchanged, even for a typed
        // reader whose decoder accepts a trailing comma in that dialect.
        XCTAssertEqual(try BackendFiles.moduleManifestData(at: exported), legacy)
        let valid = Data(#"{"\u0070ackSchemaVersion":1,"moduleProtocolVersion":1,"resources":["labels.en.json"]}"#.utf8)
        try valid.write(to: exported)
        XCTAssertEqual(try BackendFiles.moduleManifestData(at: exported), valid)
        XCTAssertEqual(try BackendFiles.moduleManifest(at: exported)["resources"] as? [String], ["labels.en.json"])
        var withBOM = Data([0xEF, 0xBB, 0xBF])
        withBOM.append(valid)
        let malformed = [
            #"{"packSchemaVersion":null,"moduleProtocolVersion":1}"#,
            #"{"\u0070ackSchemaVersion":1.0,"moduleProtocolVersion":1}"#,
            #"{"packSchemaVersion":1,"moduleProtocolVersion":1.0}"#,
            #"{"packSchemaVersion":1,"resources":[],"resourc\u0065s":["labels.en.json"]}"#,
            #"{"packSchemaVersion":1,"resources":[],}"#,
            #"{"packSchemaVersion":2,"future":1e999}"#,
        ].map { Data($0.utf8) }
        for bad in malformed + [withBOM] {
            try bad.write(to: exported)
            XCTAssertThrowsError(try BackendFiles.moduleManifestData(at: exported))
            XCTAssertThrowsError(try BackendFiles.moduleManifest(at: exported))
        }
        let canonical = directory.appendingPathComponent("pack.json")
        try legacy.write(to: canonical)
        XCTAssertThrowsError(try BackendFiles.moduleManifestData(at: canonical))
    }

    func testWorkerLocalizationSchema() throws {
        for encoded in [#"{"entries":{"key":"value"}}"#, #"{"schemaVersion":1,"entries":{"key":"value"}}"#,
                        #"{"entries":{"key":"value","schemaVersion":"1"},"schemaVersion":1}"#] {
            XCTAssertEqual(try BackendFiles.localizedEntries(Data(encoded.utf8))["key"], "value")
        }
        for version in ["null", "true", "\"1\"", "2", "1.0", "1e0", "1.0000000000000001"] {
            let encoded = "{\"schemaVersion\":\(version),\"entries\":{\"key\":\"value\"}}"
            XCTAssertThrowsError(try BackendFiles.localizedEntries(Data(encoded.utf8)), encoded)
        }
        for duplicate in [#"{"schemaVersion":1,"schemaVersion":1,"entries":{"key":"value"}}"#,
                          #"{"entries":{"key":"a","k\u0065y":"b"}}"#,
                          #"{"schemaVersion":1,"entries":{},"entr\u0069es":{}}"#] {
            XCTAssertThrowsError(try BackendFiles.localizedEntries(Data(duplicate.utf8)), duplicate)
        }
    }

    func testHistoricalHostProtocolFixture() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("ContractFixtures/host_protocol_v6.json")))
        XCTAssertEqual(BackendFiles.integer(fixture["fixtureSchemaVersion"]), 1)
        let host = try XCTUnwrap(BackendFiles.integer(fixture["hostProtocolVersion"]))
        let game = try XCTUnwrap(fixture["game"] as? [String: Any])
        let module = try XCTUnwrap(BackendFiles.integer(game["moduleProtocolVersion"]))
        let steps = try XCTUnwrap(fixture["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, 6)
        var requests: [String: BackendFields] = [:]
        var replies: [String: Data] = [:]
        for step in steps {
            let name = try XCTUnwrap(step["name"] as? String)
            let requestBytes = try JSONSerialization.data(withJSONObject: XCTUnwrap(step["request"]))
            let request = try XCTUnwrap(BackendInboundRequest.parse(requestBytes), name)
            let id = try XCTUnwrap(request.id, name)
            XCTAssertNotNil(request.command, name)
            XCTAssertEqual(request.parameters == nil, name == "invalid-params", name)
            requests[name] = request.fields

            let reply = try JSONSerialization.data(withJSONObject: XCTUnwrap(step["reply"]), options: [.sortedKeys])
            let decoded = try JSONDecoder().decode(BackendResult<BackendFields>.self, from: reply)
            XCTAssertEqual(decoded.id, id, name)
            XCTAssertEqual(decoded.identity.hostProtocolVersion, host, name)
            XCTAssertEqual(decoded.identity.moduleProtocolVersion, module, name)
            XCTAssertEqual(decoded.identity.gameID, game["id"] as? String, name)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            XCTAssertEqual(try encoder.encode(decoded), reply, name)
            replies[name] = reply
        }
        // The recorded duplicate has identical request and reply; changing the
        // payload while retaining its ID is deliberately a different request.
        XCTAssertEqual(requests["success"], requests["duplicate-replay"])
        XCTAssertEqual(replies["success"], replies["duplicate-replay"])
        XCTAssertNotEqual(requests["success"], requests["duplicate-conflict"])
    }

    func testEncodedRequestNumberPositionsKeepOpaqueKeysAndNumericKinds() throws {
        let spelling = #"{"n":"0","bytes":1}"#
        let positionKey = "s:n/\"1"
        let params: BackendFields = [
            "n": .integer(Int64.min), positionKey: .unsigned(UInt64.max),
            "entries": .array([.real(1), .integer(1), .real(-0.0), .real(1.25), .real(1e100),
                .object([positionKey: .real(7), "s:n": .string(spelling), "☕️123": .null]), .bool(true)]),
        ]
        let bytes = try BackendRequest(id: "session-1", command: "fixture", params: params).encoded()
        let request = try XCTUnwrap(BackendInboundRequest.parse(bytes))
        XCTAssertEqual(request.id, "session-1")
        XCTAssertEqual(request.command, "fixture")
        XCTAssertEqual(request.parameters, params)
        guard case .array(let values) = request.parameters?["entries"], case .real(let zero) = values[2] else {
            return XCTFail("Missing typed negative zero.")
        }
        XCTAssertEqual(zero.bitPattern, (-0.0 as Double).bitPattern)
        let encoded = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(encoded.contains("18446744073709551615"))
        XCTAssertTrue(encoded.contains("-9223372036854775808"))
        XCTAssertTrue(encoded.contains("-0.0"))

        // A legal saved table can nest 250 arrays/objects in pairs. Building
        // the typed index must not add a numeric witness object at the limit.
        var deep: BackendValue = .real(37)
        for _ in 0..<250 { deep = .object(["entries": .array([deep])]) }
        let deepBytes = try BackendRequest(id: "deep", command: "fixture", params: ["value": deep]).encoded()
        XCTAssertTrue(String(decoding: deepBytes, as: UTF8.self).contains("37.0"))
    }

    func testTypedWorkerRequestsMatchLegacyAdmission() throws {
        let legacyCompatible = [
            #"{"id":"first","\u0069d":"late","command":"old","command":"status","params":{"a":true,"x":0,"\u0078":9007199254740993,"ñ":"\u0301","\u0301key":{"n":"0","s:n":"{\"n\":\"0\"}","0:name":[false,null,1.0,-0,-0.0,1e0]},"length":18446744073709551615}}"#,
            #"{"id":"e\u0301","command":"status","params":{"n":1,"2:name":"☕️","space":" , } ","":"empty"}}"#,
            "\u{FEFF}" + #"{"id":"bom","command":"status","params":{"v":-9223372036854775808}}"#,
            #"{"id":0,"command":"status","params":false,"extra":"retained"}"#,
            #"{"id":"x","command":"status","params":null}"#,
            #"{"id":"x","command":"status"}"#,
            #"[{"id":"no-envelope","command":"status"}]"#, "true", "null", #""string""#,
        ]
        for raw in legacyCompatible {
            let data = Data(raw.utf8)
            let old = try (TrainerCore.TrainerJSON.request(with: data) as? [String: Any])?.mapValues(BackendValue.init)
            let typed = try BackendInboundRequest.parse(data)
            XCTAssertEqual(typed?.fields, old, raw)
        }
        let retained = try XCTUnwrap(BackendInboundRequest.parse(Data(legacyCompatible[0].utf8)))
        #if canImport(Darwin)
        XCTAssertEqual(retained.id, "first")
        XCTAssertEqual(retained.command, "old")
        XCTAssertEqual(retained.parameters?["x"], .integer(0))
        #else
        XCTAssertEqual(retained.id, "late")
        XCTAssertEqual(retained.command, "status")
        XCTAssertEqual(retained.parameters?["x"], .integer(9_007_199_254_740_993))
        #endif
        XCTAssertEqual(retained.parameters?["length"], .unsigned(UInt64.max))

        // Swift treats these distinct UTF-8 keys as one String. Darwin's old
        // NSDictionary bridge did not choose a stable winner for this case.
        let aliased = [
            #"{"id":"alias","command":"status","params":{"é":1,"é":2}}"#,
            #"{"id":"alias","command":"status","params":{"é":2,"é":1}}"#,
        ]
        #if canImport(Darwin)
        let expected: [Int64] = [1, 2]
        #else
        let expected: [Int64] = [2, 1]
        #endif
        for (raw, value) in zip(aliased, expected) {
            let alias = try XCTUnwrap(BackendInboundRequest.parse(Data(raw.utf8))?.parameters)
            XCTAssertEqual(alias.count, 1)
            XCTAssertEqual(alias["é"], .integer(value))
        }

        let invalid: [Data] = [#"{"id":"x","params":{"discarded":"\uZZZZ","discarded":null}}"#,
            #"{"id":"x","params":{"v":00}}"#, #"{"id":"x","params":[1, ]}"#,
            #"{"id":"x","params":{},"junk":1e309}"#, #"{"id":"x","params":{}}true"#,
            #"{"id":"x","params":{"a":2 "b":3}}"#, #"{"id":"x","params":{"bad":"\uD800"}}"#
        ].map { Data($0.utf8) } + [Data([123, 34, 107, 34, 58, 34, 0xff, 34, 125])]
        for data in invalid {
            switch (Result { try BackendInboundRequest.parse(data) },
                    Result { try TrainerCore.TrainerJSON.request(with: data) }) {
            case let (.failure(current), .failure(legacy)):
                XCTAssertEqual(TrainerCore.BackendDiagnostic.detail(for: current),
                               TrainerCore.BackendDiagnostic.detail(for: legacy))
            default: XCTFail("Admission changed for: " + String(decoding: data, as: UTF8.self))
            }
        }

        let body = String(repeating: #"{"entries":["#, count: 250) + "1.0" + String(repeating: "]}", count: 250)
        let deepest = try XCTUnwrap(BackendInboundRequest.parse(Data(("{\"id\":\"depth\",\"command\":\"status\",\"params\":{\"value\":" + body + "}}").utf8)))
        var leaf = deepest.parameters?["value"]
        for _ in 0..<250 {
            guard case .object(let fields) = leaf, case .array(let values) = fields["entries"] else {
                return XCTFail("Worker lost a nested table")
            }
            leaf = values.first
        }
        XCTAssertEqual(leaf, .real(1))
    }

    func testRequestIntegersKeepEveryDigit() throws {
        func value(_ token: String, _ command: String = "save_editor_stage") throws -> BackendValue {
            let json = #"{"id":"r","command":"\#(command)","params":{"value":\#(token)}}"#
            return try XCTUnwrap(BackendInboundRequest.parse(Data(json.utf8))?.parameters?["value"])
        }
        XCTAssertEqual(try value("-9223372036854775808"), .integer(Int64.min))
        XCTAssertEqual(try value("18446744073709551615"), .unsigned(UInt64.max))
        XCTAssertEqual(try value("1"), .integer(1))
        XCTAssertEqual(try value("1.0"), .real(1))
        XCTAssertEqual(try value("1.8446744073709552e19"), .real(18_446_744_073_709_551_616))

        // Beyond 64 bits the digits stay, in any command and at any depth.
        let exact = "18446744073709551616", inexact = "-18446744073709551617"
        XCTAssertEqual(try value(exact), .wide(exact))
        XCTAssertEqual(try value(inexact, "status"), .wide(inexact))
        let nested = try value(#"{"entries":[{"key":\#(exact),"value":\#(inexact)}]}"#)
        XCTAssertEqual(nested, .object(["entries": .array([.object(["key": .wide(exact), "value": .wide(inexact)])])]))

        // A codec that needs exact integers never sees the rounded one as a number.
        func entry(_ field: Any) throws -> [String: Any] {
            try XCTUnwrap(((field as? [String: Any])?["entries"] as? [[String: Any]])?.first)
        }
        let strict = try entry(nested.foundation(exactIntegers: true)), rounded = try entry(nested.foundation)
        XCTAssertEqual(strict["key"] as? Double, 18_446_744_073_709_551_616)
        XCTAssertFalse(strict["value"] is NSNumber || strict["value"] is String)
        XCTAssertEqual(rounded["key"] as? Double, 18_446_744_073_709_551_616)
        XCTAssertEqual(rounded["value"] as? Double, -18_446_744_073_709_551_616)
    }

    func testSaveObservationReadsTypedRows() throws {
        let payload = Data(#"""
        {"result":{
          "snapshots":[
            {"id":"wide","name":"English","automaticName":true,"protected":0,"fileCount":1.0,
             "storageBytes":9007199254740993,"nameDetails":["Original"],"valid":true,
             "localizedPresentation":{"fr":{"name":"Français","details":["Détail"],"opaque":[18446744073709551615,null]},
                "es":null,"de":{"name":"Deutsch","details":["valid",false]},"it":{"details":["missing name"]}}},
            {"id":"legacy","name":"Missing values","fileCount":"3","storageBytes":null,"hot":false},
            {"id":"unsigned","name":"Oversized","storageBytes":18446744073709551615,"nameDetails":[null]},
            {"id":"later","name":"Later","valid":false,"newerSchemaVersion":"2"},
            {"id":"invalid","name":false}],
          "retention":{"maxCount":1,"maxBytes":9007199254740993,"warning":"policy_invalid","policyValid":false},
          "storageUsage":{"snapshotCount":3,"snapshotBytes":9007199254740993,"automaticBytes":18446744073709551615,
             "unknownSnapshotSizes":1,"unknownRecoverySizes":2,
             "interruptedCount":1,"interruptedBytes":4096,"unknownInterruptedSizes":1},
          "leftovers":[{"name":".preparing-a","kind":"interruptedCapture","path":"/tmp/.preparing-a","storageBytes":4096},
             {"name":"staged-restore.json.corrupt-a","kind":"setAsideRestore","storageBytes":null},{"kind":"unnamed"}],
          "pendingRestore":{"snapshotId":"wide","preserveCurrent":false,"canRetryWhileRunning":true,"stagedAt":"now"},
          "operation":{"future":[18446744073709551615,null]}}}
        """#.utf8)
        let reply = try JSONDecoder().decode(BackendSaveReply.Read.self, from: payload).result
        let rows = try XCTUnwrap(reply.snapshots)
        let typedRows = rows.compactMap { TrainerSaveSnapshot(wire: $0) }
        XCTAssertEqual(typedRows.map(\.id), ["wide", "legacy", "unsigned", "later"])
        XCTAssertEqual(typedRows.map(\.newerSchemaVersion), [nil, nil, nil, "2"])
        XCTAssertEqual(typedRows[0].storageBytes, 9_007_199_254_740_993)
        XCTAssertEqual(typedRows[0].displayName(for: "fr"), "Français")
        XCTAssertEqual(typedRows[0].displayDetails(for: "de"), [])
        XCTAssertEqual(typedRows[0].displayName(for: "it"), "English")
        // Number-style flags and whole-number counts from older Workers keep their meaning.
        XCTAssertFalse(typedRows[0].protected)
        XCTAssertEqual(typedRows[0].fileCount, 1)
        XCTAssertTrue(typedRows[0].automaticName && typedRows[0].valid)
        // JSON decoding may turn 1.0 into an integer, so read the other number kinds directly.
        for count: BackendValue in [.real(1), .decimal(1)] {
            let row = TrainerSaveSnapshot(wire: ["id": .string("older"), "name": .string("Older"), "fileCount": count, "protected": .real(0), "valid": .real(1)])
            XCTAssertEqual(row?.fileCount, 1)
            XCTAssertEqual(row?.protected, false)
            XCTAssertEqual(row?.valid, true)
        }
        XCTAssertEqual(TrainerSaveSnapshot(wire: ["id": .string("part"), "name": .string("Part"), "fileCount": .real(1.5)])?.fileCount, 0)
        XCTAssertEqual(typedRows[0].nameDetails, ["Original"])
        XCTAssertEqual(typedRows[1].fileCount, 0)
        XCTAssertNil(typedRows[2].storageBytes)
        XCTAssertEqual(typedRows[2].nameDetails, [])

        let retention = try XCTUnwrap(reply.retention)
        XCTAssertEqual(TrainerSaveRetention(wire: retention)?.maxBytes, 9_007_199_254_740_993)
        XCTAssertEqual(TrainerSaveRetention(wire: retention)?.warning, "policy_invalid")
        XCTAssertEqual(TrainerSaveRetention(wire: retention)?.policyValid, false)
        XCTAssertNil(TrainerSaveRetention(wire: ["maxCount": .integer(0), "maxBytes": .integer(4096)]))

        let usage = try XCTUnwrap(reply.storageUsage)
        XCTAssertEqual(TrainerSaveStorageUsage(wire: usage).snapshotCount, 3)
        XCTAssertEqual(TrainerSaveStorageUsage(wire: usage).automaticBytes, 0)
        XCTAssertEqual(TrainerSaveStorageUsage(wire: usage).unknownSizes, 4)
        XCTAssertEqual(TrainerSaveStorageUsage(wire: usage).interruptedBytes, 4096)

        let leftovers = try XCTUnwrap(reply.leftovers).compactMap { TrainerSaveLeftover(wire: $0) }
        XCTAssertEqual(leftovers.map(\.kind), ["interruptedCapture", "setAsideRestore"])
        XCTAssertEqual(leftovers.map(\.storageBytes), [4096, nil])

        guard case .object(let pending) = reply.pendingRestore else { return XCTFail("Missing staged observation") }
        XCTAssertEqual(TrainerPendingRestore(wire: pending)?.preserveCurrent, false)
        XCTAssertEqual(TrainerPendingRestore(wire: pending)?.canRetryWhileRunning, true)
        XCTAssertEqual(TrainerPendingRestore(wire: pending)?.stagedAt, "now")
        XCTAssertEqual(TrainerPendingRestore(wire: pending)?.blocksRestore, false)
        var unavailable = pending
        unavailable["unavailable"] = .bool(true)
        XCTAssertEqual(TrainerPendingRestore(wire: unavailable)?.needsAttention, true)
        XCTAssertEqual(TrainerPendingRestore(wire: unavailable)?.blocksRestore, false)
        let uncertain: BackendFields = ["indeterminate": .bool(true), "canRetryWhileRunning": .bool(true)]
        XCTAssertEqual(TrainerPendingRestore(wire: uncertain)?.canRetryWhileRunning, false)
        XCTAssertEqual(TrainerPendingRestore(wire: uncertain)?.blocksRestore, true)
        XCTAssertNil(TrainerPendingRestore(wire: [:]))
        // Neither names a backup, and both must still reach the player.
        XCTAssertEqual(TrainerPendingRestore(wire: ["newerSchemaVersion": .string("2")])?.newerSchemaVersion, "2")
        XCTAssertEqual(TrainerPendingRestore(wire: ["unreadable": .bool(true)])?.unreadable, true)
        XCTAssertEqual(TrainerPendingRestore(wire: ["newerSchemaVersion": .string("2")])?.blocksRestore, true)
        XCTAssertEqual(TrainerPendingRestore(wire: ["unreadable": .bool(true)])?.blocksRestore, true)

        let absent = try JSONDecoder().decode(BackendSaveReply.Read.self, from: Data(#"{"result":{}}"#.utf8)).result
        let cleared = try JSONDecoder().decode(BackendSaveReply.Read.self, from: Data(#"{"result":{"pendingRestore":null}}"#.utf8)).result
        XCTAssertNil(absent.pendingRestore)
        XCTAssertEqual(cleared.pendingRestore, .null)
        XCTAssertEqual(reply.operation?["future"], .array([.unsigned(UInt64.max), .null]))
    }

    private typealias Request = (id: String, command: String, params: [String: Any]?)

    private let invalidSaveRequests: [(String, [String: Any])] = [
        ("list", ["extra": NSNull()]), ("backup", ["name": false]),
        ("rename", ["snapshotId": "id", "name": "bad/name"]),
        ("set_retention", ["maxCount": 1.0, "maxBytes": 4000]),
        ("set_retention", ["maxCount": true, "maxBytes": 4000]),
        ("set_retention", ["maxCount": 1, "maxBytes": UInt64.max]),
        ("protect", ["snapshotId": "id", "protected": 1]),
        ("delete", ["snapshotId": ""]), ("delete_leftover", ["name": ""]), ("open_folder", ["snapshotId": 1]),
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
                       onReceipt: { messages.append(try! TrainerCore.TrainerJSON.object(with: $0.payload) as! [String: Any]); replies.fulfill() },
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
