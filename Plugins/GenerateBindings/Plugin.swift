import Foundation
import PackagePlugin

@main
struct GenerateBindings: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let script = context.package.directoryURL.appendingPathComponent("Tools/swiftpm_bindings.py")
        let games: [String] = target.dependencies.compactMap { dependency in
            guard case let .target(item) = dependency, item.name != "TrainerCore" else { return nil }
            return item.directoryURL.deletingLastPathComponent().lastPathComponent
        }
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        return [.prebuildCommand(
            displayName: "Generate \(target.name) bindings",
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-B", script.path, output.path, target.name, target.directoryURL.path] + games,
            outputFilesDirectory: output)]
    }
}
