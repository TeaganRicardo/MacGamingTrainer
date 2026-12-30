import Foundation
import PackagePlugin

@main
struct GenerateBindings: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        let module = target.directoryURL.deletingLastPathComponent()
        let manifest = module.appendingPathComponent("module.json")
        // SwiftPM plans plugins for unselected Workers, even for the Core App.
        // Read only dependency hints here. The selected generator must read and
        // validate the declaration and confirm these dependencies before writing.
        let declaration = (try? MGTMetadataJSON.decode(Data(contentsOf: manifest))) as? [String: Any]
        let translations = MGTProductInputPaths.swiftPMWorkerLocalizations(declaration ?? [:])
        let shared = try MGTProductInputPaths.swiftPMWorkerSources(root)
        let sources = [manifest, module.appendingPathComponent("commands.json")]
            + translations.map { module.appendingPathComponent($0) } + shared
        let filenames = ["WorkerBinding.swift"] + shared.map(\.lastPathComponent)
        return [.buildCommand(
            displayName: "Generate \(target.name) bindings",
            executable: try context.tool(named: "BindingGenerator").url,
            arguments: [root.path, output.path, target.name, target.directoryURL.path, "--localization-inputs"] + translations,
            inputFiles: sources,
            outputFiles: filenames.map { output.appendingPathComponent($0) })]
    }
}
