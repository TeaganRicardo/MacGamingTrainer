// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "FixturePlugins",
    platforms: [.macOS("26.0")],
    products: [
        .plugin(name: "PreferenceSources", targets: ["PreferenceSources"]),
        .plugin(name: "MountedCoreSaveSources", targets: ["MountedCoreSaveSources"]),
    ],
    dependencies: [
        .package(path: "../../Tools"),
    ],
    targets: [
        .plugin(name: "PreferenceSources", capability: .buildTool(),
                dependencies: [.product(name: "BindingGenerator", package: "tools")], path: "PreferenceSources"),
        .plugin(name: "MountedCoreSaveSources", capability: .buildTool(), path: "MountedCoreSaveSources"),
    ],
    swiftLanguageModes: [.v5]
)
