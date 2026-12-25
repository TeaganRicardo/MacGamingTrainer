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
        .package(name: "FixturePlugins", path: "../../SwiftPMPlugins"),
    ],
    targets: [
        // The fixture models implement package-scoped Core protocols. Compile
        // the real Core once in this same test package so those protocols use
        // their production default witnesses, not test-only implementations.
        .target(name: "TrainerCore", path: "TrainerCore",
                swiftSettings: [.unsafeFlags(["-enable-testing", "-strict-concurrency=targeted", "-warnings-as-errors"])]),
        .executableTarget(name: "MountedGenericSaveEditor", dependencies: ["TrainerCore"],
                          path: "generic", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
        .executableTarget(name: "MountedOfflineSaveEditor", dependencies: ["TrainerCore"],
                          path: "offline", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
        .executableTarget(name: "MountedSaveManager", dependencies: ["TrainerCore"],
                          path: "manager", plugins: [.plugin(name: "MountedCoreSaveSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
