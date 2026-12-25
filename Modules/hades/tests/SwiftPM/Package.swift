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
            path: "Support/TrainerCore"),
        .target(name: "HadesPercentFixture",
            dependencies: ["TrainerCore"],
            path: "Support/HadesPercentFixture"),
        .testTarget(name: "HadesPreferenceTests",
            dependencies: ["TrainerCore", "HadesPercentFixture", .product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: ".",
            exclude: ["Support"],
            plugins: [.plugin(name: "PreferenceSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
