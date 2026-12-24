import Foundation
import PackagePlugin

/// The plugin compiler reads the same module-owned declaration as Package.swift,
/// but only needs the ordered staging inputs for the target it is building.
struct FixtureInputs: Decodable {
    struct Input: Decodable {
        let path: String
        let directory: Bool?
        let linuxOnly: Bool?
    }
    struct Target: Decodable {
        let name: String
        let stagedInputs: [Input]?
        let commandFixture: Bool?
    }
    struct Selection: Decodable { let targets: [Target] }
    let selections: [Selection]

    static func load(_ target: PackagePlugin.Target) throws -> (module: URL, target: Target, declaration: URL) {
        let tests = target.directoryURL.deletingLastPathComponent()
        let declaration = tests.appendingPathComponent("swiftpm-test-contracts.json")
        let graph = try JSONDecoder().decode(Self.self, from: Data(contentsOf: declaration))
        let matches = graph.selections.flatMap(\.targets).filter { $0.name == target.name }
        guard matches.count == 1, let specification = matches.first else {
            throw MissingFixtureTarget(name: target.name)
        }
        return (tests.deletingLastPathComponent(), specification, declaration)
    }

    static func sources(_ specification: Target, root: URL) throws -> [URL] {
        try (specification.stagedInputs ?? []).flatMap { input -> [URL] in
            #if !os(Linux)
            if input.linuxOnly == true { return [] }
            #endif
            let path = root.appendingPathComponent(input.path)
            guard input.directory == true else { return [path] }
            return try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
        }
    }

    static func copy(_ input: URL, target: String, work: URL, declaration: URL? = nil) -> Command {
        let output = work.appendingPathComponent(input.lastPathComponent)
        return .buildCommand(displayName: "Stage \(target) input \(input.lastPathComponent)",
                             executable: URL(fileURLWithPath: "/bin/cp"), arguments: [input.path, output.path],
                             inputFiles: [input] + (declaration.map { [$0] } ?? []), outputFiles: [output])
    }
}

private struct MissingFixtureTarget: Error { let name: String }
