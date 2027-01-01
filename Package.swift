// swift-tools-version: 6.1
import PackageDescription

// The static macOS development graph owns the Core App and its tests.
// Game Workers are built only by the independent Pack build graph.
let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
let bindings: [Target.PluginUsage] = [.plugin(name: "GenerateBindings")]
let native: [Target.Dependency] = ["MGTMailboxClient"]
let probeDependencies: [Target.Dependency] = []

let commonTargets: [Target] = [
    .systemLibrary(name: "MGTMailboxClient", path: "Native/CommandMailbox/SwiftClient"),
    .target(name: "TrainerCore", path: "Sources/Core", swiftSettings: strict),
    .executableTarget(name: "TrainerApp", dependencies: ["TrainerCore"],
                      path: "Sources", exclude: ["Core", "Backend"], sources: ["App.swift"],
                      swiftSettings: strict, linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI"), .linkedFramework("Carbon")]),
    .plugin(name: "GenerateBindings", capability: .buildTool(), dependencies: [.product(name: "BindingGenerator", package: "tools")]),
    // The two links keep this private storage module separate from the
    // Worker-specific state sources and compile the originals directly.
    .target(name: "TrainerBackendCore", path: "Plugins/TrainerBackendCore",
            sources: ["BackendFiles.swift", "TrainerJSON.swift"], swiftSettings: strict),
    .executableTarget(name: "ReferenceFixtureWorker", dependencies: ["TrainerBackendCore"] + native,
                      path: "ContractFixtures/reference_module/worker", swiftSettings: strict, plugins: bindings),
    .plugin(name: "SaveProbeSources", capability: .buildTool(), path: "tests/SwiftPMPlugins/SaveProbeSources"),
    .executableTarget(name: "SaveProbe", dependencies: probeDependencies,
                      path: "tests/fixtures/reference_fixture/save_probe",
                      swiftSettings: [.swiftLanguageMode(.v6)], plugins: [.plugin(name: "SaveProbeSources")]),
    .testTarget(name: "ReferenceTests", dependencies: ["TrainerCore", "TrainerBackendCore", "ReferenceFixtureWorker", "SaveProbe"],
                path: "tests/SwiftPM", resources: [.copy("Fixtures")]),
]

let package = Package(
    name: "MacGamingTrainer", platforms: [.macOS("26.0")],
    products: [
        .executable(name: "TrainerApp", targets: ["TrainerApp"]),
        .library(name: "TrainerCore", targets: ["TrainerCore"]),
        .executable(name: "reference_fixture-worker", targets: ["ReferenceFixtureWorker"]),
    ],
    dependencies: [.package(path: "Tools")],
    targets: commonTargets,
    swiftLanguageModes: [.v5]
)
