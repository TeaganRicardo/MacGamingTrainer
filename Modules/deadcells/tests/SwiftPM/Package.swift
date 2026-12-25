// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DeadCellsPreferenceFixture",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(name: "FixturePlugins", path: "../../../../tests/SwiftPMPlugins"),
    ],
    targets: [
        .target(name: "TrainerCore",
            path: "Support/TrainerCore"),
        .target(name: "DeadCellsPercentFixture",
            dependencies: ["TrainerCore"],
            path: "Support/DeadCellsPercentFixture"),
        .testTarget(name: "DeadCellsPreferenceTests",
            dependencies: ["TrainerCore", "DeadCellsPercentFixture"],
            path: ".",
            exclude: ["Support"],
            plugins: [.plugin(name: "PreferenceSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
