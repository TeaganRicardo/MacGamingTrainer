import Foundation
import PackagePlugin

@main
struct Hades2PreferenceSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let script = root.appendingPathComponent("Modules/hades2/tests/SwiftPMPlugins/PreferenceSources/prepare_sources.py")
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("Generated")
        return [.prebuildCommand(
            displayName: "Stage Hades II offline preference contract inputs",
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-B", script.path, root.path, output.path],
            outputFilesDirectory: output)]
    }
}
