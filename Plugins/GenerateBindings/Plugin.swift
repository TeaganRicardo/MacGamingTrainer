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
        var sources: [URL] = [], filenames: [String]
        if target.name == "TrainerApp" {
            sources = games.map { root.appendingPathComponent("Modules/\($0)/module.json") }
            filenames = ["TrainerGameCatalog.generated.swift"]
        } else {
            let module = target.directoryURL.deletingLastPathComponent()
            sources = [module.appendingPathComponent("module.json")]
            if target.directoryURL.lastPathComponent == "worker" {
                sources.append(module.appendingPathComponent("commands.json"))
                let declaration = try MGTMetadataJSON.decode(Data(contentsOf: module.appendingPathComponent("module.json"))) as? [String: Any]
                let resources = declaration?["appResources"] as? [[String: String]] ?? []
                let id = declaration?["id"] as? String ?? ""
                sources += resources.filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
                    .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
                let shared = try MGTProductInputPaths.swiftPMWorkerSources(root)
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
