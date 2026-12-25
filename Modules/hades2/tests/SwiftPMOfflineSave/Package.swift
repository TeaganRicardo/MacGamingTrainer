// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Hades2OfflineSaveProviderFixture",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Hades2OfflineSaveProvider", targets: ["Hades2OfflineSaveProvider"]),
    ],
    dependencies: [
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .executableTarget(name: "Hades2OfflineSaveProvider",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "."),
    ],
    swiftLanguageModes: [.v5]
)
