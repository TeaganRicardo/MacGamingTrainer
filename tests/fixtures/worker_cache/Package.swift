// swift-tools-version: 6.1
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let config = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: root.appendingPathComponent("app.json")))
let useAlternate = config["alternate"] ?? false
let env = ProcessInfo.processInfo.environment
precondition(env["MGT_SWIFTPM_MODULES"] == "cache_fixture")
let selected = try JSONDecoder().decode([String: [String]].self, from: Data(env["MGT_SWIFTPM_SOURCES"]!.utf8))
let workerSource = "Modules/cache_fixture/worker"
#if os(macOS)
let nativeSource = "Native/CommandMailbox"
#else
let nativeSource = "Native/LinuxWorker"
#endif
let package = Package(
    name: "WorkerCacheFixture", platforms: [.macOS(.v13)],
    products: [.executable(name: "cache_fixture-worker", targets: ["CacheFixtureWorker"])],
    targets: [
        .systemLibrary(name: "CacheNative", path: nativeSource),
        .executableTarget(name: "CacheFixtureWorker", dependencies: ["CacheNative"], path: workerSource,
                          sources: selected[workerSource],
                          swiftSettings: useAlternate ? [.define("ALTERNATE")] : []),
    ]
)
