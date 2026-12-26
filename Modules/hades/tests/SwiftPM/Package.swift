// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "HadesPreferenceFixture",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(name: "FixturePlugins", path: "../../../../tests/SwiftPMPlugins"),
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .target(name: "TrainerCore",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "Support/TrainerCore"),
        .testTarget(name: "HadesPreferenceTests",
            dependencies: ["TrainerCore", .product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: ".",
            exclude: ["Support"],
            plugins: [.plugin(name: "PreferenceSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
