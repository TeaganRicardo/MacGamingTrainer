import Darwin
import Foundation

/// Live Lua 5.2 fixture for Swift-vs-Python parity testing (#1503/#1504/#1505/#1506).
/// Drives `offline_resident.lua` (`serve-mailbox` mode) over stdin/stdout pipes so
/// the real shipped `hades.lua` executes every resident command without needing C Lua headers.
private final class LiveLuaSource: Hades2ResidentSource {
    let lifetime: ProcessLifetime
    var tainted = false
    let resultLimit: Int = 8192
    let pageTimeout: Duration = .seconds(2)

    private let process: Process
    private let stdinHandle: FileHandle
    private let stdoutHandle: FileHandle
    private var stdoutBuffer = Data()
    private let resourceRecovery: Hades2ResourceRecovery
    private let resident: Hades2ResidentProgram
    private let timeWarpStateURL: URL?
    private var generationBootstrapped = false
    private var pendingAck = false
    private var serial = 0

    var supportsTimeWarp: Bool { timeWarpStateURL != nil }

    init(
        luaBinary: URL,
        fixtureScript: URL,
        runtimeScript: URL,
        moduleDirectory: URL,
        lifetime: ProcessLifetime,
        journal: RuntimeRecoveryJournal,
        timeWarpStateURL: URL? = nil
    ) throws {
        self.lifetime = lifetime
        self.timeWarpStateURL = timeWarpStateURL
        resourceRecovery = Hades2ResourceRecovery(journal: journal, lifetime: lifetime)
        resident = try Hades2ResidentProgram(moduleDirectory: moduleDirectory)

        let inPipe = Pipe()
        let outPipe = Pipe()
        process = Process()
        process.executableURL = luaBinary
        process.arguments = [
            fixtureScript.path,
            runtimeScript.path,
            "1",
            ProcessInfo.processInfo.environment["MGT_PROFILE_TRAITS"] ?? "4",
            ProcessInfo.processInfo.environment["MGT_PROFILE_CATALOG"] ?? "6",
            ProcessInfo.processInfo.environment["MGT_PROFILE_RESOURCES"] ?? "4",
            "serve-mailbox",
        ]
        var env = ProcessInfo.processInfo.environment
        env["MGT_PROFILE_OPERATIONS"] = "0"
        process.environment = env
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdinHandle = inPipe.fileHandleForWriting
        stdoutHandle = outPipe.fileHandleForReading
    }

    private func readLine() throws -> String {
        while true {
            if let nl = stdoutBuffer.firstIndex(of: 0x0A) {
                let slice = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<nl)
                stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nl)
                return String(decoding: slice, as: UTF8.self)
            }
            let chunk = stdoutHandle.availableData
            if chunk.isEmpty {
                throw WorkerFailure("disconnected", "hades2.error.notAttached", diagnostic: "Live Lua fixture exited")
            }
            stdoutBuffer.append(chunk)
        }
    }

    private func eval(_ label: String, source: String) throws -> Data {
        serial += 1
        let line = "swift-\(serial)\t\(label)\t\(Hades2LuaCodec.literal(source))\n"
        try stdinHandle.write(contentsOf: Data(line.utf8))
        let rawLine = try readLine()
        guard let envelope = try JSONSerialization.jsonObject(with: Data(rawLine.utf8)) as? [String: Any],
              let ok = envelope["ok"] as? Bool,
              let text = envelope["text"] as? String
        else {
            throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: "Malformed Lua reply")
        }
        if !ok {
            if text.contains("MGT_OUTCOME_UNKNOWN:") {
                tainted = true
                throw WorkerFailure("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic: text)
            }
            if text.contains("MGT_RESIDENT_RESTART_REQUIRED:") {
                throw WorkerFailure("restart_required", "hades2.error.residentCleanupFailed", diagnostic: text)
            }
            if text == "Hades II generation changed"
                || (text.contains("__MacGamingTrainerV1") && text.contains("nil value"))
            {
                throw WorkerFailure("resident_generation_missing",
                                    "Lua runtime generation changed before command execution",
                                    diagnostic: text)
            }
            throw WorkerFailure("lua_error", text, diagnostic: text)
        }
        pendingAck = true
        return Data(text.utf8)
    }

    func requireUsable() throws {
        try resourceRecovery.requireUsable(tainted: tainted)
    }

    func invalidateGeneration() {
        generationBootstrapped = false
    }

    func status(acknowledgedRevision: Int?) throws -> Data {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let observe = "__MacGamingTrainerV1.observe(\"status\",{includeCatalogs=false},\(Hades2LuaCodec.literal(nonce)),\(acknowledgedRevision.map(String.init) ?? "nil"))"
        let dispatch = "return __MacGamingTrainerV1.encodeStatus(\(observe),\(resultLimit))"
        let includeBootstrap = !generationBootstrapped
        let code = includeBootstrap ? (resident.bootstrap + "\n" + dispatch) : dispatch
        do {
            let data = try eval("status", source: code)
            generationBootstrapped = true
            return data
        } catch let failure as WorkerFailure where failure.code == "resident_generation_missing" && !includeBootstrap {
            generationBootstrapped = false
            let retryObserve = "__MacGamingTrainerV1.observe(\"status\",{includeCatalogs=false},\(Hades2LuaCodec.literal(nonce)),nil)"
            let retryCode = resident.bootstrap + "\nreturn __MacGamingTrainerV1.encodeStatus(\(retryObserve),\(resultLimit))"
            let data = try eval("status", source: retryCode)
            generationBootstrapped = true
            return data
        }
    }

    func catalog(generation: String) throws -> Data {
        try eval("catalog", source: "return __MacGamingTrainerV1.encodeCatalogSnapshot(\(Hades2LuaCodec.literal(generation)),\(resultLimit))")
    }

    func page(offset: Int, catalogGeneration: String?) throws -> Data {
        let call = catalogGeneration.map { "readCatalogPage(\(Hades2LuaCodec.literal($0)),\(offset),\(resultLimit))" }
            ?? "readStatusPage(\(offset),\(resultLimit))"
        return try eval("page", source: "return __MacGamingTrainerV1." + call)
    }

    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data {
        try mutate(
            command: "set_resource",
            params: ["resource": change.resource, "amount": change.amount, "requestId": change.requestID],
            generation: change.generation,
            requestID: change.requestID,
            acknowledgedRevision: acknowledgedRevision,
            timeout: nil
        )
    }

    func mutate(
        command: String,
        params: [String: Any],
        generation: String,
        requestID: String?,
        acknowledgedRevision: Int?,
        timeout: TimeInterval?
    ) throws -> Data {
        let source = try Hades2LuaCodec.mutationSource(
            command: command,
            params: params,
            generation: generation,
            acknowledgedRevision: acknowledgedRevision
        )
        return try resourceRecovery.send(method: command, requestID: requestID, tainted: { self.tainted }) {
            try self.eval(command, source: source)
        }
    }

    func reconcile(
        calls: [(command: String, params: [String: Any])],
        generation: String,
        acknowledgedRevision: Int?,
        timeout: TimeInterval?
    ) throws -> Data {
        let source = try Hades2LuaCodec.batchSource(
            calls: calls,
            generation: generation,
            acknowledgedRevision: acknowledgedRevision
        )
        return try resourceRecovery.send(method: "replay_preferences", requestID: nil, tainted: { self.tainted }) {
            try self.eval("replay_preferences", source: source)
        }
    }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        try resourceRecovery.recordUnknown(receipt)
    }

    func acknowledge(_ receipt: [String: Any]?) throws {
        guard pendingAck else { return }
        pendingAck = false
        try resourceRecovery.acknowledge(receipt) {}
    }

    private func readTimeWarpState() -> [String: Any] {
        guard let url = timeWarpStateURL,
              let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return ["speed": 1.0, "calls": [String]()] }
        return dict
    }

    private func writeTimeWarpState(_ dict: [String: Any]) {
        guard let url = timeWarpStateURL,
              let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func maybeThrowTimeWarpError(_ state: inout [String: Any], key: String) throws {
        guard let spec = state.removeValue(forKey: key) as? [String: Any],
              let code = spec["code"] as? String,
              let presentation = spec["presentation"] as? String else { return }
        let args = (spec["arguments"] as? [Any])?.map { String(describing: $0) } ?? []
        let diagnostic = spec["diagnostic"] as? String
        writeTimeWarpState(state)
        if code == "outcome_unknown" { tainted = true }
        throw WorkerFailure(code, presentation, diagnostic: diagnostic, arguments: args)
    }

    func currentSpeed() throws -> Double {
        guard timeWarpStateURL != nil else {
            throw WorkerFailure("time_warp_helper_missing", "host.timeWarp.error.helperMissing",
                                arguments: ["libMGTTimeWarp.dylib"])
        }
        var state = readTimeWarpState()
        var calls = state["calls"] as? [String] ?? []
        calls.append("current")
        state["calls"] = calls
        try maybeThrowTimeWarpError(&state, key: "nextCurrentError")
        writeTimeWarpState(state)
        return (state["speed"] as? NSNumber)?.doubleValue ?? 1.0
    }

    func setSpeed(_ speed: Double, requestID: String?) throws -> Double {
        guard timeWarpStateURL != nil else {
            throw WorkerFailure("time_warp_helper_missing", "host.timeWarp.error.helperMissing",
                                arguments: ["libMGTTimeWarp.dylib"])
        }
        var state = readTimeWarpState()
        var calls = state["calls"] as? [String] ?? []
        calls.append("set:\(speed)")
        state["calls"] = calls
        try maybeThrowTimeWarpError(&state, key: "nextSetError")
        state["speed"] = speed
        writeTimeWarpState(state)
        return speed
    }

    func close(allowSpeedReset: Bool) throws {
        if let _ = timeWarpStateURL {
            var state = readTimeWarpState()
            var calls = state["calls"] as? [String] ?? []
            calls.append("close:\(allowSpeedReset ? "reset" : "no-reset")")
            if allowSpeedReset && !tainted {
                let current = (state["speed"] as? NSNumber)?.doubleValue ?? 1.0
                if abs(current - 1.0) > 1e-6 {
                    calls.append("reset-on-close:1.0")
                    state["speed"] = 1.0
                }
            }
            state["calls"] = calls
            writeTimeWarpState(state)
        }
        try? stdinHandle.close()
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let env = ProcessInfo.processInfo.environment
        let root = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let luaBinary = URL(fileURLWithPath: env["MGT_LIVE_LUA_BIN"]!)
        let fixtureScript = URL(fileURLWithPath: env["MGT_LIVE_LUA_FIXTURE"]!)
        let runtimeScript = URL(fileURLWithPath: env["MGT_LIVE_LUA_RUNTIME"]!)
        let moduleDirectory = URL(fileURLWithPath: env["MGT_LIVE_MODULE_DIR"]!)
        let home = URL(fileURLWithPath: env["HOME"]!)
        let pid = Int32(env["MGT_LIVE_PID"] ?? "4242") ?? 4242
        let lifetime = ProcessLifetime(pid: pid, identity: "live-lua-A")
        let gameBundle = root.appendingPathComponent("Fixture.app")

        let probe = try BackendTargetProbe(
            targetApplication: ["executablePathSuffix": "Fixture.app/Contents/MacOS/Hades II"],
            candidates: { [.init(pid: pid, command: "Hades II")] },
            path: { _ in gameBundle.appendingPathComponent("Contents/MacOS/Hades II").path },
            identify: { _ in lifetime }
        )
        let presence = Hades2Presence(directory: dataDirectory, probe: probe)
        let profiles = try Hades2Profiles(directory: dataDirectory, home: home, manifest: manifest, recovery: presence.recovery())
        let timeWarpStateURL = env["MGT_LIVE_TIME_WARP_STATE"].map { URL(fileURLWithPath: $0) }
        let source = try LiveLuaSource(
            luaBinary: luaBinary,
            fixtureScript: fixtureScript,
            runtimeScript: runtimeScript,
            moduleDirectory: moduleDirectory,
            lifetime: lifetime,
            journal: presence.journal,
            timeWarpStateURL: timeWarpStateURL
        )
        let text = Hades2InstalledText(game: gameBundle)
        let reader = Hades2SnapshotReader(source: source, text: text, journal: presence.journal)
        self.init(reader: reader, presence: presence, saves: nil, profiles: profiles)
    }
}
