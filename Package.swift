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
// The packaging wrapper deliberately serializes the explicit --core-only
// selection as the empty string. An absent variable is different: it selects
// the configured product, which must not silently become a Core-only build.
let selection = environment["MGT_SWIFTPM_MODULES"].map { $0.isEmpty ? [] : $0.components(separatedBy: ",") }
precondition(selection != nil || !config.modules.isEmpty,
             "The configured product requires at least one module; use an explicit Core-only selection.")
// An indexed packaging selection names an installed module. The same ID without
// packaging inputs still selects the built-in portable Reference test slice.
let portableReference = selection == ["reference_fixture"] && environment["MGT_SWIFTPM_SOURCES"] == nil
let includeReference = (selection == nil && !config.modules.contains("reference_fixture")) || portableReference
// A module owns its offline test graph as well as its test sources. Read
// these fragments only for a dedicated test selection; product/pack builds
// never depend on test declarations in another module.
struct ModuleTestContracts: Decodable {
    struct Graph: Decodable {
        struct Plugin: Decodable { let name: String; let path: String }
        struct Target: Decodable {
            enum Kind: String, Decodable { case library, test, executable }
            let name: String
            let kind: Kind
            let path: String
            let dependencies: [String]
            let sources: [String]?
            let linuxNative: Bool?
            let plugin: String?
        }
        let name: String
        let targets: [Target]
        let plugins: [Plugin]?
    }
    let selections: [Graph]
}
let includeMountedCoreSaveFixtures = selection == [":test-mounted-core-save"]
let moduleTestGraph: ModuleTestContracts.Graph?
if let selection, selection.count == 1, selection[0].hasPrefix(":test:") {
    let fields = selection[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    precondition(fields.count == 4, "Expected :test:<module-id>:<graph>")
    let id = fields[2], name = fields[3]
    precondition(id.range(of: #"\A[a-z][a-z0-9_]{0,63}\z"#, options: .regularExpression) != nil,
                 "Invalid test module identifier \(id)")
    let testModule: Game = try read("Modules/\(id)/module.json")
    precondition(testModule.id == id)
    let contracts: ModuleTestContracts = try read("Modules/\(id)/tests/swiftpm-test-contracts.json")
    let matches = contracts.selections.filter { $0.name == name }
    precondition(matches.count == 1, "Expected one offline test graph \(id)/\(name)")
    moduleTestGraph = matches[0]
} else {
    moduleTestGraph = nil
}
let moduleTestTargets = moduleTestGraph?.targets ?? []
let preferenceTests = moduleTestTargets.contains { $0.plugin == "PreferenceSources" }
let offlineModuleTests = moduleTestGraph != nil || includeMountedCoreSaveFixtures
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
var targets: [Target] = !offlineModuleTests || preferenceTests ? [
    .executableTarget(name: "BindingGenerator", path: "Tools",
                      exclude: try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Tools").path)
                        .filter { !["BindingGenerator", "BuildSupport"].contains($0) }
                        + FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Tools/BuildSupport").path)
                            .filter { !["Manifest.swift", "ModuleManifestContract.swift", "MetadataJSON.swift", "SupportedBuild.swift", "BuildManifest.swift"].contains($0) }.map { "BuildSupport/" + $0 },
                      sources: ["BindingGenerator", "BuildSupport/Manifest.swift", "BuildSupport/ModuleManifestContract.swift", "BuildSupport/MetadataJSON.swift",
                                "BuildSupport/SupportedBuild.swift", "BuildSupport/BuildManifest.swift"]),
] : []
if !offlineModuleTests {
    targets.append(.plugin(name: "GenerateBindings", capability: .buildTool(), dependencies: ["BindingGenerator"]))
}
if preferenceTests {
    targets.append(.plugin(name: "PreferenceSources", capability: .buildTool(), dependencies: ["BindingGenerator"],
                           path: "tests/SwiftPMPlugins/PreferenceSources"))
}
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
let buildApp = !portableReference && !offlineModuleTests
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
let compilerGateFlags: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
if buildApp {
    targets.append(.target(name: "TrainerCore", path: "Sources/Core", sources: inputs?["Sources/Core"], swiftSettings: compilerGateFlags))
    for game in games {
        let directory = "Modules/\(game.id)/\(game.frontend.sourceDirectory)"
        targets.append(.target(name: game.frontend.swiftModule, dependencies: ["TrainerCore"],
                               path: directory, exclude: game.stagedResources, sources: inputs?[directory],
                               swiftSettings: compilerGateFlags, plugins: bindings))
    }
    let frontends: [Target.Dependency] = games.map { .target(name: $0.frontend.swiftModule) }
    targets.append(.executableTarget(
        name: "TrainerApp", dependencies: ["TrainerCore"] + frontends,
        path: "Sources", exclude: ["Core", "Backend"], sources: ["App.swift"],
        swiftSettings: compilerGateFlags,
        linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI"), .linkedFramework("Carbon")],
        plugins: bindings))
    products.append(.executable(name: "TrainerApp", targets: ["TrainerApp"]))
} else if !offlineModuleTests {
    let core = "Sources/Core"
    let portable = ["Runtime/TrainerJSON.swift", "Runtime/BackendWire.swift", "Runtime/ModuleManifestContract.swift",
                    "Runtime/TrainerCommandAdmission.swift", "Runtime/GamePackManifest.swift",
                    "Runtime/GamePackProjection.swift", "Runtime/GamePackLocation.swift",
                    "Runtime/GameModuleDescriptor.swift", "Runtime/BackendProcess.swift", "Runtime/TrainerTargetExecutable.swift",
                    "Runtime/TrainerDeferredReadinessGate.swift", "Runtime/TrainerDesiredIntents.swift",
                    "Input/TrainerJSONNumericInput.swift", "Host/TrainerModuleResources.swift",
                    "Host/TrainerPresentationLanguage.swift", "Host/TrainerConnectionStatus.swift", "Host/TrainerGameLaunch.swift",
                    "Cheats/TrainerCheatDefinition.swift",
                    "Input/HotkeyChord.swift", "Input/TrainerShortcutStore.swift", "UI/TrainerSemanticIcon.swift",
                    "Runtime/BackendClient.swift", "Save/TrainerSaveRequest.swift", "Save/TrainerSaveTypes.swift",
                    "Input/TrainerPercentField.swift", "UI/Primitives/TrainerSliderMapping.swift",
                    "UI/TrainerPickerActionSizing.swift", "UI/TrainerFeedbackTiming.swift",
                    "UI/TrainerOrderedOptionReconciler.swift"]
    #if os(macOS)
    targets.append(.target(name: "TrainerCore", path: core,
                           exclude: try exclusions(for: core, keeping: portable), sources: portable))
    #else
    targets.append(.target(name: "TrainerCore", dependencies: [.target(name: native)], path: core,
                           exclude: try exclusions(for: core, keeping: portable), sources: portable))
    #endif
}

if !offlineModuleTests {
    let state = "Sources/Backend/State"
    let stateFiles = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(state).path)
    targets.append(.target(name: "TrainerBackendCore", path: state, exclude: stateFiles.filter { $0 != "BackendFiles.swift" },
                           sources: ["BackendFiles.swift"], swiftSettings: compilerGateFlags, plugins: bindings))
}
// Each worker has exactly one concrete adapter and one WorkerConfiguration.
// Shared adapter-dependent sources are supplied by the build tool.
@MainActor
func worker(_ game: Game, path: String) -> (Product, Target) {
    let name = game.frontend.swiftModule + "Worker"
    return (.executable(name: game.id + "-worker", targets: [name]),
            .executableTarget(name: name, dependencies: ["TrainerBackendCore", .target(name: native)],
                              path: path + "/worker", sources: inputs?[path + "/worker"],
                              swiftSettings: compilerGateFlags, plugins: bindings))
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

// Shared source-staging plugins are generic; module-specific plugins and all
// game test target identities come from their owning fragment.
if moduleTestTargets.contains(where: { $0.plugin == "OfflineSaveProviderSources" }) {
    targets.append(.plugin(name: "OfflineSaveProviderSources", capability: .buildTool(),
                           path: "tests/SwiftPMPlugins/OfflineSaveProviderSources"))
}
for plugin in moduleTestGraph?.plugins ?? [] {
    targets.append(.plugin(name: plugin.name, capability: .buildTool(), path: plugin.path))
}
for fixture in moduleTestTargets {
    var dependencies: [Target.Dependency] = fixture.dependencies.map { .byName(name: $0) }
    #if !os(macOS)
    if fixture.linuxNative == true { dependencies.append(.target(name: native)) }
    #endif
    let plugins: [Target.PluginUsage]? = fixture.plugin.map { [.plugin(name: $0)] }
    switch fixture.kind {
    case .library:
        let excluded = try fixture.sources.map { try exclusions(for: fixture.path, keeping: $0) } ?? []
        targets.append(.target(name: fixture.name, dependencies: dependencies, path: fixture.path,
                               exclude: excluded, sources: fixture.sources, plugins: plugins))
    case .test:
        targets.append(.testTarget(name: fixture.name, dependencies: dependencies,
                                   path: fixture.path, plugins: plugins))
    case .executable:
        products.append(.executable(name: fixture.name, targets: [fixture.name]))
        targets.append(.executableTarget(name: fixture.name, dependencies: dependencies,
                                         path: fixture.path, plugins: plugins))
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
