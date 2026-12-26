#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
@testable import TrainerCore

/// The signed Preview executable is also the isolated native peer. It reads
/// the actual verified declaration and returns typed receipts over the real
/// Host file channel. No game process or native injection is involved.
struct SpeedPreviewSeed: Decodable {
    let id: String
    let module: String
    let start: Double
    let away: Double
    let readback: WorkbenchState.Readback.Kind
    var binding: BackendFields?

    static func load(_ directory: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("preview-seed.json")))
    }
}

enum PackSpeedPreviewWorker {
    static func run(_ arguments: [String]) throws {
        let directory = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent()
        let pack = try GamePackValidator.identifyPack(at: directory)
        let manifest = pack.manifest, workbench = pack.workbench!
        let seed = try SpeedPreviewSeed.load(directory)
        precondition(arguments[3] == manifest.id && seed.module == manifest.id)
        let speedRows = workbench.rows.filter { $0.kind == .speed }
        precondition(speedRows.count == 1)
        let speed = speedRows[0]
        let environment = ProcessInfo.processInfo.environment
        let session = URL(fileURLWithPath: environment["MGT_JSONL_SESSION_V1"]!)
        let config = try JSONDecoder().decode(BackendSessionConfiguration.self,
            from: Data(contentsOf: session.appendingPathComponent("session.json")))
        precondition(config.matches(parentPID: getppid()))
        let range = BackendHostProtocolRange(minimum: manifest.hostProtocolRange.minimum, maximum: manifest.hostProtocolRange.maximum)
        let version = config.negotiatedHostProtocolVersion(workerRange: range)!
        let identity = BackendProtocolExpectation(gameID: manifest.id, hostProtocolVersion: version,
            moduleProtocolVersion: manifest.moduleProtocolVersion, hostProtocolRange: range)
        let channel = try BackendFileChannel(directory: session, inlineBytes: config.inlineBytes)
        let ledgerURL = URL(fileURLWithPath: environment["MGT_PREVIEW_LEDGER"]!)
        try Data().write(to: ledgerURL, options: .withoutOverwriting)
        let ledger = try FileHandle(forWritingTo: ledgerURL)
        defer { try? ledger.close() }

        let actions = [speed.action.live, speed.action.offline].compactMap { $0 }
        func names(_ action: GamePackWorkbench.Action?) -> Set<String> {
            guard let action else { return [] }
            return Set([action.live, action.offline].compactMap { $0 }.map(\.command))
        }
        let reads = names(workbench.session.refresh)
        let connects = names(workbench.session.connect)
        let exits = names(workbench.session.disconnect).union(names(workbench.session.quit))
        var connected = true
        var value = seed.start

        func emit<Body: Codable>(_ body: Body, id: String, scope: BackendTargetScope) throws {
            let response = BackendResult<Body>(id: id, identity: identity, targetScope: scope, outcome: .success(body))
            try FileHandle.standardOutput.write(contentsOf: channel.frame(JSONEncoder().encode(response), id: id))
        }
        func observe() -> WorkbenchReport {
            let readback = WorkbenchState.Readback(kind: connected ? seed.readback : .setting,
                                                   value: connected && seed.readback == .configured ? BackendValue(number: value) : nil)
            let control = WorkbenchState.Control(value: .init(number: value), binding: connected ? seed.binding : nil, readback: readback)
            return WorkbenchReport(workbench: .init(connected: connected, waiting: false,
                controls: [speed.id: control], connectionMode: workbench.session.observedReadiness ? .attachable : nil))
        }

        while let line = readLine() {
            let bytes = Data(line.utf8)
            let request: BackendInboundRequest
            if let pointer = try channel.inspectControl(bytes, request: true) {
                request = try channel.readControl(pointer, parse: BackendInboundRequest.parse, id: { $0.id })
            } else {
                request = try BackendInboundRequest.parse(bytes)!
            }
            let id = request.id!, command = request.command!, params = request.parameters!
            if command != "hello" {
                if let action = actions.first(where: { $0.command == command }) {
                    let constants: BackendFields = action.params.mapValues {
                        switch $0 {
                        case .bool(let value): return .bool(value)
                        case .integer(let value): return .integer(Int64(value))
                        case .string(let value): return .string(value)
                        }
                    }
                    precondition(constants.allSatisfy { params[$0.key] == $0.value }, "Speed action parameters changed")
                    if connected, let binding = seed.binding {
                        precondition(binding.allSatisfy { params[$0.key] == $0.value }, "Wrong fixture run owner")
                    }
                    let supplied = params[action.valueParam!]!.number!
                    precondition(speed.speedField.encodedBounds.contains(supplied))
                    value = supplied
                } else if reads.contains(command) {
                    // An offline quit may reuse this read-only route.
                } else if connects.contains(command) { connected = true }
                else if exits.contains(command) { connected = false }
                else { preconditionFailure("Unexpected preview Worker command \(command)") }
            }
            let record: BackendFields = ["command": .string(command), "params": .object(params), "confirmedSpeed": .init(number: value)]
            try ledger.write(contentsOf: JSONEncoder().encode(record) + Data([10]))
            if command == "hello" {
                let hello = BackendHello(backendVersion: manifest.packVersion, hostProtocolVersion: version,
                    game: ["id": .string(manifest.id)], hostProtocolRange: range, capabilities: [BackendProtocolCapability.fileChannelV1])
                try emit(hello, id: id, scope: .independent)
            } else {
                try emit(observe(), id: id, scope: connected ? .process(42) : .observation)
            }
        }
    }
}
