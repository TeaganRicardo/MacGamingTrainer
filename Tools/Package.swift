// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MGTBuildTools", platforms: [.macOS("26.0")],
    products: [.executable(name: "BindingGenerator", targets: ["BindingGenerator"])],
    targets: [
        .executableTarget(name: "BindingGenerator", path: "BindingGenerator"),
    ], swiftLanguageModes: [.v5]
)
