import Foundation
import PackagePlugin

@main
struct OfflineSaveProviderSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let fixture = try FixtureInputs.load(target)
        let inputs = try FixtureInputs.sources(fixture.target, root: context.package.directoryURL)
        // Each probe compiles its module-declared production source slice into
        // a separate test executable, never a shipping Host or Worker.
        return inputs.map { FixtureInputs.copy($0, target: target.name, work: context.pluginWorkDirectoryURL,
                                               declaration: fixture.declaration) }
    }
}
