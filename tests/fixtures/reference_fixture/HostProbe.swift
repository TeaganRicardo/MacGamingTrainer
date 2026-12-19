    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        let response = try fixtureDispatch(command, params: params, requestID: requestID)
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
        let files = FileManager.default
        func path(_ name: String) -> URL { home.appendingPathComponent(name) }
        func append(_ line: String, to path: URL) throws {
            if !files.fileExists(atPath: path.path) { try Data().write(to: path) }
            let stream = try FileHandle(forWritingTo: path)
            defer { try? stream.close() }
            _ = try stream.seekToEnd()
            try stream.write(contentsOf: Data((line + "\n").utf8))
        }
        func wait(_ gate: URL, seconds: Double) {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            while files.fileExists(atPath: gate.path) && ProcessInfo.processInfo.systemUptime < end {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }

        if command == "set_sample_scale" || command == "set_sample_chance" {
            try append(command, to: path("percent-writes"))
        }
        if command == "status" || command == "set_gold" {
            let gate = path(command == "status" ? "hold-gold-refresh" : "hold-gold-write")
            if command == "set_gold" {
                try append(String(describing: params["value"]!), to: path("gold-writes"))
            } else if files.fileExists(atPath: gate.path) {
                try Data().write(to: path("gold-refresh-started"))
            }
            wait(gate, seconds: 5)
            precondition(!files.fileExists(atPath: gate.path), "Host did not release the Gold receipt")
        }
        if command == "load_profile" {
            let gate = path("hold-reference-profile")
            if files.fileExists(atPath: gate.path) {
                try Data("ready".utf8).write(to: path("reference-profile-ready"))
                wait(gate, seconds: 3)
                let stale = response.payload.merging(["connected": false, "enabled": false]) { _, replacement in replacement }
                return WorkerReply(stale, target: response.target)
            }
        }
        if command == "diagnostics" {
            let gate = path("hold-reference-diagnostics")
            if files.fileExists(atPath: gate.path) {
                try Data("ready".utf8).write(to: path("reference-diagnostics-ready"))
                wait(gate, seconds: 3)
            }
        }
        let trace = path("unknown-gold-commands")
        if files.fileExists(atPath: trace.path) {
            try append(command, to: trace)
            if command == "set_gold" {
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
            }
        }
        return response
    }
