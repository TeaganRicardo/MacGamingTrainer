// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DaveOfflineSaveFixture",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(name: "LinuxWorker", path: "../../../../Native"),
    ],
    targets: [
        .testTarget(name: "DaveOfflineSaveTests",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "."),
    ],
    swiftLanguageModes: [.v5]
)
