import Foundation
import PackagePlugin

@main
struct GenerateBindings: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let games: [String] = target.dependencies.compactMap { dependency in
            guard case let .target(item) = dependency, item.name != "TrainerCore" else { return nil }
            return item.directoryURL.deletingLastPathComponent().lastPathComponent
        }
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        let fm = FileManager.default
        let inputs: [URL]
        if fm.fileExists(atPath: root.appendingPathComponent(".git").path) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path, "ls-files", "-z", "--", "Sources/Backend"]
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw BindingError.index }
            inputs = String(decoding: data, as: UTF8.self).split(separator: "\0").map { root.appendingPathComponent(String($0)) }
        } else {
            inputs = fm.enumerator(at: root.appendingPathComponent("Sources/Backend"), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        }
        var sources: [URL] = [], filenames: [String]
        if target.name == "TrainerBackendCore" {
            sources = [root.appendingPathComponent("Sources/Core/Runtime/TrainerJSON.swift")]
            filenames = ["TrainerJSON.swift"]
        } else if target.name == "TrainerApp" {
            sources = games.map { root.appendingPathComponent("Modules/\($0)/module.json") }
            filenames = ["TrainerGameCatalog.generated.swift"]
        } else {
            let module = target.directoryURL.deletingLastPathComponent()
            sources = [module.appendingPathComponent("module.json")]
            if target.directoryURL.lastPathComponent == "worker" {
                sources += [module.appendingPathComponent("commands.json"), root.appendingPathComponent("Info.plist")]
                let declaration = try JSONSerialization.jsonObject(with: Data(contentsOf: module.appendingPathComponent("module.json"))) as? [String: Any]
                let resources = declaration?["appResources"] as? [[String: String]] ?? []
                let id = declaration?["id"] as? String ?? ""
                sources += resources.filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
                    .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
                let shared = ["Sources/Core/Runtime/BackendWire.swift", "Sources/Core/Runtime/TrainerTargetExecutable.swift", "Sources/Core/Save/TrainerSaveRequest.swift"].map { root.appendingPathComponent($0) }
                    + inputs.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "BackendFiles.swift" }.sorted { $0.path < $1.path }
                sources += shared
                filenames = ["WorkerBinding.swift"] + shared.map(\.lastPathComponent)
            } else { filenames = ["GameBinding.generated.swift"] }
        }
        return [.buildCommand(
            displayName: "Generate \(target.name) bindings",
            executable: try context.tool(named: "BindingGenerator").url,
            arguments: [root.path, output.path, target.name, target.directoryURL.path] + games,
            inputFiles: sources,
            outputFiles: filenames.map { output.appendingPathComponent($0) })]
    }
}
enum BindingError: Error { case index }
