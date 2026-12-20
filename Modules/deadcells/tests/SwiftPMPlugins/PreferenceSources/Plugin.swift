import Foundation
import PackagePlugin

@main
struct DeadCellsPreferenceSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let script = root.appendingPathComponent("Modules/deadcells/tests/SwiftPMPlugins/PreferenceSources/prepare_sources.py")
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        return [.prebuildCommand(
            displayName: "Stage Dead Cells offline preference contract inputs",
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-B", script.path, root.path, output.path, target.name],
            outputFilesDirectory: output)]
    }
}
