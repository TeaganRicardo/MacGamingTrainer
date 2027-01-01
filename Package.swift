// swift-tools-version: 6.1
import PackageDescription

// The static macOS development graph: a Core-only App and independent Workers.
// Production packaging validates each pack declaration and does not modify this graph.
let games: [(id: String, name: String)] = [("hades2", "Hades2"), ("hades", "Hades"), ("deadcells", "DeadCells"), ("dave_the_diver", "DaveTheDiver"), ("lies_of_p", "LiesOfP"), ("demonic_mahjong", "DemonicMahjong"), ("vampire_survivors", "VampireSurvivors")]
let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
let bindings: [Target.PluginUsage] = [.plugin(name: "GenerateBindings")]
let native: [Target.Dependency] = ["MGTMailboxClient"]
let probeDependencies: [Target.Dependency] = []

let gameProducts: [Product] = games.map { .executable(name: $0.id + "-worker", targets: [$0.name + "Worker"]) }
let gameTargets: [Target] = games.map { game in
    .executableTarget(name: game.name + "Worker", dependencies: ["TrainerBackendCore"] + native,
                      path: "Modules/\(game.id)/worker", swiftSettings: strict, plugins: bindings)
}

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
    ] + gameProducts,
    dependencies: [.package(path: "Tools")],
    targets: commonTargets + gameTargets,
    swiftLanguageModes: [.v5]
)
