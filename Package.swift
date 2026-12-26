// swift-tools-version: 6.1
import PackageDescription

// The default macOS development project. Packaging selects installed modules from
// their manifests in build.sh; it does not modify or evaluate this graph.
let games: [(id: String, name: String)] = [("hades2", "Hades2"), ("hades", "Hades"), ("deadcells", "DeadCells"), ("dave_the_diver", "DaveTheDiver")]
let strict: [SwiftSetting] = [.unsafeFlags(["-strict-concurrency=targeted", "-warnings-as-errors"])]
let bindings: [Target.PluginUsage] = [.plugin(name: "GenerateBindings")]
let native: [Target.Dependency] = ["MGTMailboxClient"]
let probeDependencies: [Target.Dependency] = []

let appDependencies: [Target.Dependency] = ["TrainerCore"] + games.map { .target(name: $0.name) }
let gameProducts: [Product] = games.map { .executable(name: $0.id + "-worker", targets: [$0.name + "Worker"]) }
let gameTargets: [Target] = games.flatMap { game -> [Target] in
        [
            .target(name: game.name, dependencies: ["TrainerCore"], path: "Modules/\(game.id)/frontend",
                    exclude: ["Presentation/Localization", "Presentation/SidebarIcon.icns"],
                    swiftSettings: strict, plugins: bindings),
            .executableTarget(name: game.name + "Worker", dependencies: ["TrainerBackendCore"] + native,
                              path: "Modules/\(game.id)/worker", swiftSettings: strict, plugins: bindings),
        ]
    }

let commonTargets: [Target] = [
    .systemLibrary(name: "MGTMailboxClient", path: "Native/CommandMailbox/SwiftClient"),
    .target(name: "TrainerCore", path: "Sources/Core", swiftSettings: strict),
    .executableTarget(name: "TrainerApp", dependencies: appDependencies,
                      path: "Sources", exclude: ["Core", "Backend"], sources: ["App.swift", "ProductMigrations.swift"],
                      swiftSettings: strict, linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI"), .linkedFramework("Carbon")],
                      plugins: bindings),
    .plugin(name: "GenerateBindings", capability: .buildTool(), dependencies: [.product(name: "BindingGenerator", package: "tools")]),
    .target(name: "TrainerBackendCore", path: "Sources/Backend/State", sources: ["BackendFiles.swift"],
            swiftSettings: strict, plugins: bindings),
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
