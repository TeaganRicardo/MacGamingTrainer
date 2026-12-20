import Foundation
import PackagePlugin

@main
struct DaveOfflineSaveSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let engine = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("Sources/Backend/Save"), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        var inputs = [
            "Sources/Core/Runtime/TrainerJSON.swift",
            "Sources/Core/Runtime/BackendWire.swift",
            "Sources/Backend/State/BackendFiles.swift",
            "Sources/Core/Save/TrainerSaveRequest.swift",
            "Sources/Core/Save/TrainerSaveTypes.swift",
        ].map { root.appendingPathComponent($0) } + engine
        #if os(Linux)
        inputs.append(root.appendingPathComponent("Sources/Backend/State/LinuxSHA256.swift"))
        #endif
        inputs.append(root.appendingPathComponent("Modules/dave_the_diver/worker/Save/DaveTheDiverSaves.swift"))
        return inputs.map { source in
            let output = context.pluginWorkDirectoryURL.appendingPathComponent(source.lastPathComponent)
            return .buildCommand(
                displayName: "Stage Dave offline Save input \(source.lastPathComponent)",
                executable: URL(fileURLWithPath: "/bin/cp"),
                arguments: [source.path, output.path],
                inputFiles: [source],
                outputFiles: [output])
        }
    }
}
