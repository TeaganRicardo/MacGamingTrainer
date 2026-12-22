// swift-tools-version: 6.1
import Foundation
import PackageDescription

// Read the same selection and target names as the packaging tools. A diagnostic
// build has no dependency on a sibling game's Swift target.
struct ProductConfig: Decodable {
    let modules: [String]
    let minimumMacOS: String
}
struct Game: Decodable {
    struct Frontend: Decodable {
        let swiftModule: String
        let sourceDirectory: String
        let minimumMacOS: String
    }
    struct Resource: Decodable { let source: String }
    let id: String
    let frontend: Frontend
    let appResources: [Resource]

    var stagedResources: [String] {
        let prefix = frontend.sourceDirectory + "/"
        return appResources.map(\.source).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
}
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
func read<T: Decodable>(_ path: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appendingPathComponent(path)))
}
let config: ProductConfig = try read("app.json")
let environment = ProcessInfo.processInfo.environment
let selection = environment["MGT_SWIFTPM_MODULES"]?.components(separatedBy: ",")
// An indexed packaging selection names an installed module. The same ID without
// packaging inputs still selects the built-in portable Reference test slice.
let portableReference = selection == ["reference_fixture"] && environment["MGT_SWIFTPM_SOURCES"] == nil
let includeReference = (selection == nil && !config.modules.contains("reference_fixture")) || portableReference
// Dedicated offline contract selection; the colon cannot name a product module.
let includeHades2PreferenceTests = selection == [":test-hades2-preferences"]
let includeHadesPreferenceTests = selection == [":test-hades-preferences"]
let includeDeadCellsPreferenceTests = selection == [":test-deadcells-preferences"]
let includeDaveOfflineSaveTests = selection == [":test-dave-offline-saves"]
let includeOfflineSaveProviders = selection == [":test-offline-save-providers"]
let includeMountedCoreSaveFixtures = selection == [":test-mounted-core-save"]
let offlineModuleTests = includeHadesPreferenceTests || includeHades2PreferenceTests
    || includeDeadCellsPreferenceTests || includeDaveOfflineSaveTests || includeOfflineSaveProviders
    || includeMountedCoreSaveFixtures
let ids = portableReference || offlineModuleTests ? [] : (selection ?? config.modules)
let games: [Game] = try ids.map { id in
    // The packaging wrapper can build any valid standalone module, not only the unified selection.
    precondition(id.range(of: #"\A[a-z][a-z0-9_]{0,63}\z"#, options: .regularExpression) != nil,
                 "Invalid module identifier \(id)")
    let game: Game = try read("Modules/\(id)/module.json")
    precondition(game.id == id)
    return game
}
// The packaging wrapper supplies indexed source paths. Xcode and standalone
// development builds use SwiftPM's normal source discovery.
let inputs = try environment["MGT_SWIFTPM_SOURCES"].map {
    try JSONDecoder().decode([String: [String]].self, from: Data($0.utf8))
}
// The wrapper owns deployment selection, including a unified App with only one module.
let deployment = environment["MGT_SWIFTPM_MINIMUM_MACOS"]
    ?? (selection?.count == 1 && games.count == 1 ? games[0].frontend.minimumMacOS : config.minimumMacOS)
let minimum = games.map(\.frontend.minimumMacOS).reduce(deployment) {
    $0.compare($1, options: .numeric) == .orderedAscending ? $1 : $0
}
let bindings: [Target.PluginUsage] = [.plugin(name: "GenerateBindings")]
var targets: [Target] = offlineModuleTests ? [] : [
    .executableTarget(name: "BindingGenerator", path: "Tools",
                      exclude: try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Tools").path)
                        .filter { !["BindingGenerator", "BuildSupport"].contains($0) }
                        + FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Tools/BuildSupport").path)
                            .filter { !["Manifest.swift", "MetadataJSON.swift", "SupportedBuild.swift", "BuildManifest.swift"].contains($0) }.map { "BuildSupport/" + $0 },
                      sources: ["BindingGenerator", "BuildSupport/Manifest.swift", "BuildSupport/MetadataJSON.swift",
                                "BuildSupport/SupportedBuild.swift", "BuildSupport/BuildManifest.swift"]),
    .plugin(name: "GenerateBindings", capability: .buildTool(), dependencies: ["BindingGenerator"]),
]
var products: [Product] = []

#if os(macOS)
let native = "MGTMailboxClient"
if !offlineModuleTests {
    targets.append(.systemLibrary(name: native, path: "Native/CommandMailbox/SwiftClient"))
}
#else
let native = "MGTLinuxWorker"
targets.append(.systemLibrary(name: native, path: "Native/LinuxWorker"))
#endif

// Only the frontend needs AppKit. The portable build exercises the production
// Host process and the same JSON/file-channel implementation on both platforms.
#if os(macOS)
let buildApp = !games.isEmpty
#else
let buildApp = false
#endif
// SwiftPM otherwise warns about unselected UI beside a portable source slice.
func exclusions(for directory: String, keeping sources: [String], in subpath: String = "") throws -> [String] {
    let folder = subpath.isEmpty ? directory : directory + "/" + subpath
    let entries = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)
    return try entries.sorted().flatMap { item -> [String] in
        let relative = subpath.isEmpty ? item : subpath + "/" + item
        if sources.contains(relative) { return [] }
        if sources.contains(where: { $0.hasPrefix(relative + "/") }) {
            return try exclusions(for: directory, keeping: sources, in: relative)
        }
        return [relative]
    }
}
let hostFlags: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
if buildApp {
    targets.append(.target(name: "TrainerCore", path: "Sources/Core", sources: inputs?["Sources/Core"], swiftSettings: hostFlags))
    for game in games {
        let directory = "Modules/\(game.id)/\(game.frontend.sourceDirectory)"
        targets.append(.target(name: game.frontend.swiftModule, dependencies: ["TrainerCore"],
                               path: directory, exclude: game.stagedResources, sources: inputs?[directory],
                               swiftSettings: hostFlags, plugins: bindings))
    }
    let frontends: [Target.Dependency] = games.map { .target(name: $0.frontend.swiftModule) }
    targets.append(.executableTarget(
        name: "TrainerApp", dependencies: ["TrainerCore"] + frontends,
        path: "Sources", exclude: ["Core", "Backend"], sources: ["App.swift"],
        swiftSettings: hostFlags,
        linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI"), .linkedFramework("Carbon")],
        plugins: bindings))
    products.append(.executable(name: "TrainerApp", targets: ["TrainerApp"]))
} else if !offlineModuleTests {
    let core = "Sources/Core"
    let portable = ["Runtime/TrainerJSON.swift", "Runtime/BackendWire.swift",
                    "Runtime/BackendProcess.swift", "Runtime/TrainerTargetExecutable.swift",
                    "Runtime/TrainerDeferredReadinessGate.swift", "Runtime/TrainerDesiredIntents.swift",
                    "Input/TrainerJSONNumericInput.swift", "Host/TrainerModuleResources.swift",
                    "Host/TrainerPresentationLanguage.swift", "Cheats/TrainerCheatDefinition.swift",
                    "Input/HotkeyChord.swift", "Input/TrainerShortcutStore.swift", "UI/TrainerSemanticIcon.swift",
                    "Runtime/BackendClient.swift", "Save/TrainerSaveRequest.swift", "Save/TrainerSaveTypes.swift",
                    "Input/TrainerPercentField.swift", "UI/Primitives/TrainerSliderMapping.swift",
                    "UI/TrainerPickerActionSizing.swift", "UI/TrainerFeedbackTiming.swift",
                    "UI/TrainerOrderedOptionReconciler.swift"]
    targets.append(.target(name: "TrainerCore", path: core,
                           exclude: try exclusions(for: core, keeping: portable), sources: portable))
}

if !offlineModuleTests {
    let state = "Sources/Backend/State"
    let stateFiles = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(state).path)
    targets.append(.target(name: "TrainerBackendCore", path: state, exclude: stateFiles.filter { $0 != "BackendFiles.swift" },
                           sources: ["BackendFiles.swift"], plugins: bindings))
}
// Each worker has exactly one concrete adapter and one WorkerConfiguration.
// Shared adapter-dependent sources are supplied by the build tool.
@MainActor
func worker(_ game: Game, path: String) -> (Product, Target) {
    let name = game.frontend.swiftModule + "Worker"
    return (.executable(name: game.id + "-worker", targets: [name]),
            .executableTarget(name: name, dependencies: ["TrainerBackendCore", .target(name: native)],
                              path: path + "/worker", sources: inputs?[path + "/worker"], plugins: bindings))
}
for game in games {
    let (product, target) = worker(game, path: "Modules/" + game.id)
    products.append(product)
    targets.append(target)
}
if includeReference {
    let fixture = "ContractFixtures/reference_module"
    let (product, target) = try worker(read(fixture + "/module.json"), path: fixture)
    products.append(product)
    targets.append(target)
    #if os(macOS)
    let saveProbeDependencies: [Target.Dependency] = []
    #else
    let saveProbeDependencies: [Target.Dependency] = [.target(name: native)]
    #endif
    targets.append(.plugin(name: "SaveProbeSources", capability: .buildTool(), path: "tests/SwiftPMPlugins/SaveProbeSources"))
    targets.append(.executableTarget(name: "SaveProbe", dependencies: saveProbeDependencies,
                                     path: "tests/fixtures/reference_fixture/save_probe",
                                     swiftSettings: [.swiftLanguageMode(.v6)],
                                     plugins: [.plugin(name: "SaveProbeSources")]))
    targets.append(.testTarget(name: "ReferenceTests",
                               dependencies: ["TrainerCore", "TrainerBackendCore", .target(name: target.name), "SaveProbe"],
                               path: "tests/SwiftPM", resources: [.copy("Fixtures")]))
}

if includeHades2PreferenceTests {
    #if os(macOS)
    let dependencies: [Target.Dependency] = []
    #else
    let dependencies: [Target.Dependency] = [.target(name: native)]
    #endif
    targets.append(.plugin(name: "Hades2PreferenceSources", capability: .buildTool(),
                           path: "Modules/hades2/tests/SwiftPMPlugins/PreferenceSources", exclude: ["prepare_sources.py"]))
    targets.append(.testTarget(name: "Hades2PreferenceTests", dependencies: dependencies,
                               path: "Modules/hades2/tests/SwiftPM", plugins: [.plugin(name: "Hades2PreferenceSources")]))
}

if includeHadesPreferenceTests {
    let core = "Sources/Core"
    let coreSources = ["Input/TrainerPercentField.swift", "Cheats/TrainerCheatDefinition.swift", "UI/TrainerSemanticIcon.swift"]
    targets.append(.target(name: "TrainerCore", path: core,
                           exclude: try exclusions(for: core, keeping: coreSources), sources: coreSources))
    let frontend = "Modules/hades/frontend"
    let sources = ["Sections/HadesWorkbenchPercent.swift", "HadesCheats.swift"]
    targets.append(.target(name: "HadesPercentFixture", dependencies: ["TrainerCore"],
                           path: frontend, exclude: try exclusions(for: frontend, keeping: sources), sources: sources))
    var dependencies: [Target.Dependency] = ["TrainerCore", "HadesPercentFixture"]
    #if !os(macOS)
    dependencies.append(.target(name: native))
    #endif
    targets.append(.plugin(name: "HadesPreferenceSources", capability: .buildTool(),
                           path: "Modules/hades/tests/SwiftPMPlugins/PreferenceSources", exclude: ["prepare_sources.py"]))
    targets.append(.testTarget(name: "HadesPreferenceTests", dependencies: dependencies,
                               path: "Modules/hades/tests/SwiftPM", plugins: [.plugin(name: "HadesPreferenceSources")]))
}

if includeDeadCellsPreferenceTests {
    let core = "Sources/Core"
    let coreSources = [
        "Input/TrainerPercentField.swift", "Save/TrainerSaveRequest.swift", "Runtime/TrainerJSON.swift",
        "Runtime/BackendWire.swift", "Runtime/BackendProcess.swift", "Runtime/BackendClient.swift",
        "Runtime/TrainerBackendSession.swift", "Host/TrainerTargetOwnership.swift",
        "Cheats/TrainerCheatDefinition.swift", "UI/TrainerSemanticIcon.swift",
    ]
    targets.append(.target(name: "TrainerCore", path: core,
                           exclude: try exclusions(for: core, keeping: coreSources), sources: coreSources,
                           plugins: [.plugin(name: "DeadCellsPreferenceSources")]))
    let frontend = "Modules/deadcells/frontend"
    let sources = ["Generated/DeadCellsCommand.generated.swift", "DeadCellsCheats.swift", "Sections/DeadCellsWorkbenchPercent.swift"]
    targets.append(.target(name: "DeadCellsPercentFixture", dependencies: ["TrainerCore"],
                           path: frontend, exclude: try exclusions(for: frontend, keeping: sources), sources: sources))
    targets.append(.plugin(name: "DeadCellsPreferenceSources", capability: .buildTool(),
                           path: "Modules/deadcells/tests/SwiftPMPlugins/PreferenceSources", exclude: ["prepare_sources.py"]))
    targets.append(.testTarget(name: "DeadCellsPreferenceTests", dependencies: ["TrainerCore", "DeadCellsPercentFixture"],
                               path: "Modules/deadcells/tests/SwiftPM", plugins: [.plugin(name: "DeadCellsPreferenceSources")]))
}

if includeDaveOfflineSaveTests {
    #if os(macOS)
    let dependencies: [Target.Dependency] = []
    #else
    let dependencies: [Target.Dependency] = [.target(name: native)]
    #endif
    targets.append(.plugin(name: "DaveOfflineSaveSources", capability: .buildTool(),
                           path: "Modules/dave_the_diver/tests/SwiftPMPlugins/OfflineSaveSources"))
    targets.append(.testTarget(name: "DaveOfflineSaveTests", dependencies: dependencies,
                               path: "Modules/dave_the_diver/tests/SwiftPM", plugins: [.plugin(name: "DaveOfflineSaveSources")]))
}

if includeOfflineSaveProviders {
    #if os(macOS)
    let dependencies: [Target.Dependency] = []
    #else
    let dependencies: [Target.Dependency] = [.target(name: native)]
    #endif
    let plugin = "OfflineSaveProviderSources"
    targets.append(.plugin(name: plugin, capability: .buildTool(),
                           path: "tests/SwiftPMPlugins/OfflineSaveProviderSources"))
    for (product, module) in [("HadesOfflineSaveProvider", "hades"),
                              ("Hades2OfflineSaveProvider", "hades2"),
                              ("DeadCellsOfflineSaveProvider", "deadcells")] {
        products.append(.executable(name: product, targets: [product]))
        targets.append(.executableTarget(name: product, dependencies: dependencies,
                                         path: "Modules/\(module)/tests/SwiftPMOfflineSave",
                                         plugins: [.plugin(name: plugin)]))
    }
}

#if os(macOS)
if includeMountedCoreSaveFixtures {
    guard let sources = inputs?["Sources/Core"] else {
        preconditionFailure("Mounted Core Save fixtures require the indexed TrainerCore source list")
    }
    targets.append(.target(name: "TrainerCore", path: "Sources/Core", sources: sources,
                           swiftSettings: [.unsafeFlags(["-enable-testing"])]))
    let plugin = "MountedCoreSaveSources"
    targets.append(.plugin(name: plugin, capability: .buildTool(),
                           path: "tests/SwiftPMPlugins/MountedCoreSaveSources"))
    for (product, fixture) in [("MountedGenericSaveEditor", "generic"),
                              ("MountedOfflineSaveEditor", "offline"),
                              ("MountedSaveManager", "manager")] {
        products.append(.executable(name: product, targets: [product]))
        targets.append(.executableTarget(name: product, dependencies: ["TrainerCore"],
                                         path: "tests/fixtures/swift_mounted_save/\(fixture)",
                                         plugins: [.plugin(name: plugin)]))
    }
}
#endif

let package = Package(name: "MacGamingTrainer", platforms: [.macOS(minimum)],
                      products: products, targets: targets, swiftLanguageModes: [.v5])
