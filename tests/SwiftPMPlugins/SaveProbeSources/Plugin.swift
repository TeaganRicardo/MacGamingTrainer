import Foundation
import PackagePlugin

@main
struct SaveProbeSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let save = root.appendingPathComponent("Sources/Backend/Save")
        let engine = try FileManager.default.contentsOfDirectory(at: save, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        let inputs = [
            "Sources/Core/Runtime/TrainerJSON.swift",
            "Sources/Core/Runtime/BackendWire.swift",
            "Sources/Backend/State/BackendFiles.swift",
            "Sources/Backend/State/AtomicFilePublication.swift",
            "Sources/Backend/State/VersionedDocumentStore.swift",
            "Sources/Backend/State/LinuxSHA256.swift",
            "Sources/Core/Save/TrainerSaveRequest.swift",
            "ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift",
        ].map { root.appendingPathComponent($0) } + engine

        // SaveProbe exercises the same implementation in one isolated Swift
        // executable. Its injected exits are never included in a product worker.
        return inputs.map { source in
            let output = context.pluginWorkDirectoryURL.appendingPathComponent(source.lastPathComponent)
            return .buildCommand(
                displayName: "Stage SaveProbe input \(source.lastPathComponent)",
                executable: URL(fileURLWithPath: "/bin/cp"),
                arguments: [source.path, output.path],
                inputFiles: [source],
                outputFiles: [output])
        }
    }
}
