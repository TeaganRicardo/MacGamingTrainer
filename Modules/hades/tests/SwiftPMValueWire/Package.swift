// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "HadesPackSaveValueFixture",
    platforms: [.macOS("26.0")],
    dependencies: [.package(name: "LinuxWorker", path: "../../../../Native")],
    targets: [
        .testTarget(name: "HadesPackSaveValueTests",
            dependencies: [.product(name: "MGTLinuxWorker", package: "LinuxWorker", condition: .when(platforms: [.linux]))],
            path: "Inputs"),
    ],
    swiftLanguageModes: [.v5]
)
