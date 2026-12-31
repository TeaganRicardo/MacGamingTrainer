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
                          onReceipt: { replies.append(try! TrainerJSON.request(with: $0.payload) as! [String: Any]) }, onProtocolError: { fatalError($0) },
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
            func resolve(_ raw: String, field: String) -> String {
                guard raw.hasPrefix("$") || raw.hasPrefix("p:$") else { return raw }
                let marker = raw.hasPrefix("$") ? raw : String(raw.split(separator: ":")[1])
                let label = String(marker.dropFirst())
                func receipt() -> [String: Any]? {
                    replies.first { $0["id"] as? String == label }?["result"] as? [String: Any]
                }
                wait { receipt() != nil }
                let key = ["parentId", "navigation", "entryId"].contains(field) ? "baselineGeneration" : field
                return raw.replacingOccurrences(of: marker, with: receipt()![key] as! String)
            }
            for field in ["workspaceId", "baselineGeneration", "parentId", "navigation", "entryId", "confirmationId"] {
                if let raw = params[field] as? String { params[field] = resolve(raw, field: field) }
            }
            if let drafts = params["draftEntryIds"] as? [String] {
                params["draftEntryIds"] = drafts.map { resolve($0, field: "entryId") }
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
