import Foundation

enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("module.json")
    static let identity = BackendProtocolExpectation(gameID: "hades", hostProtocolVersion: 1, moduleProtocolVersion: 1)
}

switch CommandLine.arguments[2] {
case "codec": try saveDocument()
case "deep": try saveDeep()
case "progress": try saveProgress()
case "reward": try saveReward()
case "readonly-scope": try saveReadonlyScope()
case "workspace": try saveWorkspace(); try saveWorkspaceConflicts()
default: fatalError("Unknown Hades Save case")
}
