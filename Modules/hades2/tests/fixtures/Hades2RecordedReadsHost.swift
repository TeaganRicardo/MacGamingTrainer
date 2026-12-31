
let args = CommandLine.arguments
let base = URL(fileURLWithPath: args[3])
let input = try Data(contentsOf: base.appendingPathComponent("requests.json"))
let requests = try JSONSerialization.jsonObject(with: input) as! [[String: Any]]
let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
var replies = [[String: Any]]()
var exited = false
try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades2",
    onReceipt: { replies.append(try! TrainerJSON.request(with: $0.payload) as! [String: Any]) }, onProtocolError: { fatalError($0) },
    onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
let deadline = Date().addingTimeInterval(20)
for (index, var request) in requests.enumerated() {
    let text = request.removeValue(forKey: "fixtureText") as? String
    let saveRoot = request.removeValue(forKey: "fixtureSaveRoot") as? String
    if text != nil || saveRoot != nil {
        // Change fixture files only after the previous report has arrived.
        while replies.count < index && !exited && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(replies.count == index)
    }
    if let text {
        let resident = request.removeValue(forKey: "fixtureResident") as? Bool == true
        let source = base.appendingPathComponent(resident
            ? "Fixture.app/Contents/Resources/Content/Game/Text/zh-CN/HelpText.sjson"
            : "Selected.app/Contents/Resources/Content/Game/Text/zh-CN/AltText.sjson")
        try Data(text.utf8).write(to: source)
    }
    if let saveRoot {
        let saves = base.appendingPathComponent("FixtureSaves")
        let files = FileManager.default
        switch saveRoot {
        case "file":
            try files.removeItem(at: saves)
            try Data().write(to: saves)
        case "missing":
            try files.removeItem(at: saves)
        case "directory":
            try files.createDirectory(at: saves, withIntermediateDirectories: false)
        default:
            preconditionFailure("Unknown fixture Save root")
        }
    }
    process.send(request) { error in precondition(error == nil) }
}
while replies.count < requests.count && !exited && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.005))
}
precondition(replies.count == requests.count, "Missing reply: \(replies.count) of \(requests.count)")
process.stop()
while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
precondition(exited)
try JSONSerialization.data(withJSONObject: replies).write(to: base.appendingPathComponent(args[4] + ".json"))
