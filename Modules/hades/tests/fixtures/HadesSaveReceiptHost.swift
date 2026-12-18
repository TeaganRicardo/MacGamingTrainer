import Foundation

@main
struct HadesSaveReceiptHost {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        let requests = try JSONSerialization.jsonObject(with: Data(contentsOf:
            URL(fileURLWithPath: args[3]))) as! [[String: Any]]
        let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
        var replies = [[String: Any]]()
        var ended = false
        try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades",
                          onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
                          onStderr: { fputs($0, stderr) }, onTermination: { _ in ended = true })
        let deadline = Date().addingTimeInterval(25)
        func wait(for predicate: () -> Bool) {
            while !predicate() && !ended && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(predicate(), "Missing Hades Save fixture receipt")
        }
        for var request in requests {
            var params = request["params"] as! [String: Any]
            for field in ["workspaceId", "baselineGeneration", "parentId", "entryId", "confirmationId"] {
                guard let raw = params[field] as? String, raw.hasPrefix("$") || raw.hasPrefix("p:$") else { continue }
                let marker = raw.hasPrefix("$") ? raw : String(raw.split(separator: ":")[1])
                let label = String(marker.dropFirst())
                func receipt() -> [String: Any]? {
                    replies.first { $0["id"] as? String == label }?["result"] as? [String: Any]
                }
                wait { receipt() != nil }
                let key = field == "parentId" || field == "entryId" ? "baselineGeneration" : field
                params[field] = raw.replacingOccurrences(of: marker, with: receipt()![key] as! String)
            }
            request["params"] = params
            process.send(request) { error in precondition(error == nil) }
        }
        wait { replies.count == requests.count }
        process.stop()
        while !ended && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        precondition(ended)
        try JSONSerialization.data(withJSONObject: replies).write(to: URL(fileURLWithPath: args[4]))
    }
}
