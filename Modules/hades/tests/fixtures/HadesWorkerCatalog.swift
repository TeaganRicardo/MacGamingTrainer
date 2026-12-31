import Foundation

@main struct Main {
    @MainActor static func main() throws {
            let args = CommandLine.arguments
            if args.count == 1 {
                _ = FileHandle.standardInput.readDataToEndOfFile()
                return
            }
            let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [[String: Any]]
            let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
            var replies = [[String: Any]]()
            var exited = false
            try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades",
                              onReceipt: { replies.append(try! TrainerJSON.request(with: $0.payload) as! [String: Any]) }, onProtocolError: { fatalError($0) },
                              onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
            let deadline = Date().addingTimeInterval(15)
            for (index, original) in requests.enumerated() {
                var request = original
                let step = request["id"] as? String
                if step == "refresh-diagnose" || step == "changed-receipt" {
                    while replies.count < index && !exited && Date() < deadline {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
                    }
                    precondition(replies.count == index)
                    if step == "changed-receipt" {
                        let path = URL(fileURLWithPath: args[5])
                        try Data(contentsOf: path.appendingPathExtension("next")).write(to: path, options: .atomic)
                    } else {
                        let contents = URL(fileURLWithPath: args[0]).deletingLastPathComponent().deletingLastPathComponent()
                        try Data("changed-build".utf8).write(to: contents.appendingPathComponent("Resources/Content/buildinfo.txt"))
                    }
                }
                if var params = request["params"] as? [String: Any] {
                    for field in ["workspaceId", "baselineGeneration", "parentId", "entryId", "confirmationId"] {
                        guard let raw = params[field] as? String, raw.hasPrefix("$") || raw.hasPrefix("p:$") else { continue }
                        let marker = raw.hasPrefix("$") ? raw : String(raw.split(separator: ":")[1])
                        let label = String(marker.dropFirst())
                        func receipt() -> [String: Any]? {
                            replies.first { $0["id"] as? String == label }?["result"] as? [String: Any]
                        }
                        while receipt() == nil && !exited && Date() < deadline {
                            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
                        }
                        let key = field == "parentId" || field == "entryId" ? "baselineGeneration" : field
                        guard let value = receipt()?[key] as? String else { fatalError("Missing receipt: \(label)") }
                        params[field] = raw.replacingOccurrences(of: marker, with: value)
                    }
                    request["params"] = params
                }
                process.send(request) { error in precondition(error == nil) }
            }
            while replies.count < requests.count && !exited && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(replies.count == requests.count, "Missing worker reply")
            process.stop()
            while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
            precondition(exited)
            let result: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "replies": replies]
            try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: args[4]))

    }
}
