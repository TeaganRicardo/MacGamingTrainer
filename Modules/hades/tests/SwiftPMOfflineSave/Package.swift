// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "HadesOfflineSaveProviderFixture",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "HadesOfflineSaveProvider", targets: ["HadesOfflineSaveProvider"]),
    ],
    dependencies: [
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .executableTarget(name: "HadesOfflineSaveProvider",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "."),
    ],
    swiftLanguageModes: [.v5]
)
