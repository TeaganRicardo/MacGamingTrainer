import Foundation
import PackagePlugin

@main
struct OfflineSaveProviderSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        func source(_ path: String) -> URL { root.appendingPathComponent(path) }
        func swiftFiles(_ directory: String) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: source(directory), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        }

        let engine = "Sources/Backend/Save"
        let shared = ["Sources/Core/Runtime/TrainerJSON.swift",
                      "Sources/Backend/State/BackendFiles.swift",
                      "Sources/Core/Save/TrainerSaveRequest.swift"].map(source)
        #if os(Linux)
        let linuxDigest = [source("Sources/Backend/State/LinuxSHA256.swift")]
        #else
        let linuxDigest: [URL] = []
        #endif
        let inputs: [URL]
        switch target.name {
        case "HadesOfflineSaveProvider":
            inputs = try shared + swiftFiles(engine) + linuxDigest
                + [source("Modules/hades/worker/HadesSaveProvider.swift")]
        case "Hades2OfflineSaveProvider":
            let worker = "Modules/hades2/worker/"
            inputs = [source(engine + "/SaveFiles.swift")] + [
                "Hades2SaveHeader.swift", "Hades2SaveProvider.swift", "Hades2SaveEntityPage.swift",
                "Hades2SaveRelationshipLabels.swift", "Hades2SaveRelationships.generated.swift",
                "Hades2TextIndex.swift", "Hades2TextRendering.swift",
            ].map { source(worker + $0) } + [source("Modules/hades2/tests/fixtures/SaveProviderProbe.swift")] + linuxDigest
        case "DeadCellsOfflineSaveProvider":
            let worker = "Modules/deadcells/worker/"
            inputs = try shared + linuxDigest + swiftFiles(engine) + swiftFiles(worker + "Save")
                + [source(worker + "DeadCellsJSON.swift"), source(worker + "DeadCellsSaveProvider.swift")]
        default:
            throw UnsupportedTarget(name: target.name)
        }

        // Each probe compiles exactly its previous production source slice
        // into a separate executable, never a shipping Host or Worker.
        return inputs.map { input in
            let output = context.pluginWorkDirectoryURL.appendingPathComponent(input.lastPathComponent)
            return .buildCommand(
                displayName: "Stage \(target.name) input \(input.lastPathComponent)",
                executable: URL(fileURLWithPath: "/bin/cp"), arguments: [input.path, output.path],
                inputFiles: [input], outputFiles: [output])
        }
    }
}

private struct UnsupportedTarget: Error {
    let name: String
}
