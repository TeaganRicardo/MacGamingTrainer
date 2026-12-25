// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "LinuxWorker",
    products: [.library(name: "MGTLinuxWorker", targets: ["MGTLinuxWorker"])],
    targets: [.systemLibrary(name: "MGTLinuxWorker", path: "LinuxWorker")]
)
