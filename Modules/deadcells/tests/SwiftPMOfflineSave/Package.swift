// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DeadCellsOfflineSaveProviderFixture",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "DeadCellsOfflineSaveProvider", targets: ["DeadCellsOfflineSaveProvider"]),
    ],
    dependencies: [
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .executableTarget(name: "DeadCellsOfflineSaveProvider",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "."),
    ],
    swiftLanguageModes: [.v5]
)
