import Foundation
import PackagePlugin

@main
struct GenerateBindings: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        let module = target.directoryURL.deletingLastPathComponent()
        let manifest = module.appendingPathComponent("module.json")
        let declaration = try MGTMetadataJSON.decode(Data(contentsOf: manifest)) as? [String: Any]
        let resources = declaration?["appResources"] as? [[String: String]] ?? []
        let id = declaration?["id"] as? String ?? ""
        let translations = resources.filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
            .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
        let shared = try MGTProductInputPaths.swiftPMWorkerSources(root)
        let sources = [manifest, module.appendingPathComponent("commands.json")] + translations + shared
        let filenames = ["WorkerBinding.swift"] + shared.map(\.lastPathComponent)
        return [.buildCommand(
            displayName: "Generate \(target.name) bindings",
            executable: try context.tool(named: "BindingGenerator").url,
            arguments: [root.path, output.path, target.name, target.directoryURL.path],
            inputFiles: sources,
            outputFiles: filenames.map { output.appendingPathComponent($0) })]
    }
}
