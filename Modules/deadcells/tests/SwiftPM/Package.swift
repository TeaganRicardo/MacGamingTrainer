// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "DeadCellsPreferenceFixture",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "TrainerCore",
            path: "Support/TrainerCore"),
        .testTarget(name: "DeadCellsPreferenceTests",
            dependencies: ["TrainerCore"],
            path: ".",
            exclude: ["Support"]),
    ],
    swiftLanguageModes: [.v5]
)
