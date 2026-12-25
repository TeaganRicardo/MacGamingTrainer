// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MountedCoreSave",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "MountedGenericSaveEditor", targets: ["MountedGenericSaveEditor"]),
        .executable(name: "MountedOfflineSaveEditor", targets: ["MountedOfflineSaveEditor"]),
        .executable(name: "MountedSaveManager", targets: ["MountedSaveManager"]),
    ],
    dependencies: [
        .package(name: "MacGamingTrainer", path: "../../.."),
        .package(name: "FixturePlugins", path: "../../SwiftPMPlugins"),
    ],
    targets: [
        .executableTarget(name: "MountedGenericSaveEditor", dependencies: [.product(name: "TrainerCore", package: "MacGamingTrainer")],
                          path: "generic", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
        .executableTarget(name: "MountedOfflineSaveEditor", dependencies: [.product(name: "TrainerCore", package: "MacGamingTrainer")],
                          path: "offline", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
        .executableTarget(name: "MountedSaveManager", dependencies: [.product(name: "TrainerCore", package: "MacGamingTrainer")],
                          path: "manager", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
