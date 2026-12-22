// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "FixtureWorkerCLI",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CFixtureDigest"),
        .executableTarget(name: "FixtureWorkerCLI", dependencies: [.target(name: "CFixtureDigest", condition: .when(platforms: [.linux]))]),
    ],
    swiftLanguageModes: [.v5]
)
