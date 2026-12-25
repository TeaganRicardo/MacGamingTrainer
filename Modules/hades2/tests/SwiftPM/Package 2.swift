// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Hades2PreferenceFixture",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(name: "FixturePlugins", path: "../../../../tests/SwiftPMPlugins"),
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .testTarget(name: "Hades2PreferenceTests",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: ".",
            plugins: [.plugin(name: "PreferenceSources", package: "FixturePlugins")]),
    ],
    swiftLanguageModes: [.v5]
)
