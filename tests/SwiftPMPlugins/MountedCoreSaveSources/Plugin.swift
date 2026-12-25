import Foundation
import PackagePlugin

@main
struct MountedCoreSaveSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let fixtures = context.package.directoryURL.deletingLastPathComponent().appendingPathComponent("swift")
        // Keep the same import the old compiler prepended to every fixture.
        let stage = #"printf '%s\n' '@testable import TrainerCore' > "$2" && /bin/cat "$1" >> "$2""#
        return ["InMemoryDefaults.swift", "NativeAccessibility.swift"].map { file in
            let input = fixtures.appendingPathComponent(file)
            let output = context.pluginWorkDirectoryURL.appendingPathComponent(file)
            return .buildCommand(
                displayName: "Stage mounted Save fixture input \(file)",
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", stage, "fixture", input.path, output.path],
                inputFiles: [input], outputFiles: [output])
        }
    }
}
