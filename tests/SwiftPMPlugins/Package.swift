// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "FixturePlugins",
    platforms: [.macOS("26.0")],
    products: [
        .plugin(name: "MountedCoreSaveSources", targets: ["MountedCoreSaveSources"]),
    ],
    targets: [
        .plugin(name: "MountedCoreSaveSources", capability: .buildTool(), path: "MountedCoreSaveSources"),
    ],
    swiftLanguageModes: [.v5]
)
