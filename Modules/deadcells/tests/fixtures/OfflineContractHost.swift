import Foundation

@main struct Main {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2])
        let input = try Data(contentsOf: root.appendingPathComponent("requests.json"))
        let requests = try TrainerJSON.request(with: input) as! [[String: Any]]
        let worker = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [],
                                    maxStdoutBufferBytes: 4096)
        var replies = [[String: Any]]()
        var stopped = false
        try worker.start(scriptURL: root.appendingPathComponent("module.json"), gameID: "deadcells",
            onReceipt: { replies.append(try! TrainerJSON.request(with: $0.payload) as! [String: Any]) }, onProtocolError: { fatalError($0) },
            onStderr: { fputs($0, stderr) }, onTermination: { _ in stopped = true })
        let deadline = Date().addingTimeInterval(20)
        var document = [String: Any]()
        for (index, input) in requests.enumerated() {
            var request = input
            let command = request["command"] as! String
            if ["save_editor_stage", "save_editor_apply", "save_editor_target"].contains(command) {
                var params = request["params"] as! [String: Any]
                params["workspaceId"] = document["workspaceId"]!
                params["baselineGeneration"] = document["baselineGeneration"]!
                request["params"] = params
            }
            worker.send(request) { error in precondition(error == nil) }
            while replies.count <= index && !stopped && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(replies.count == index + 1)
            if command == "save_editor_open" { document = replies[index]["result"] as? [String: Any] ?? [:] }
        }
        worker.stop()
        while !stopped && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        precondition(stopped)
        try JSONSerialization.data(withJSONObject: replies).write(to: root.appendingPathComponent("replies.json"))
    }
}
