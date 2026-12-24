import Foundation

/// Stages the game-free frontend graph and its fixture App; the driver builds and signs it.
@main
enum PrepareWorkbench {
    typealias Object = [String: Any]
    static let fm = FileManager.default

    static func object(_ value: Any?) throws -> Object {
        guard let result = value as? Object else { throw BuildToolError("Expected object in preview metadata") }
        return result
    }
    static func string(_ value: Any?) throws -> String {
        guard let result = value as? String, !result.isEmpty else { throw BuildToolError("Expected string in preview metadata") }
        return result
    }
    static func directory(_ path: URL, parents: Bool = false) throws {
        try fm.createDirectory(at: path, withIntermediateDirectories: parents)
    }
    static func copy(_ source: URL, to target: URL) throws {
        try directory(target.deletingLastPathComponent(), parents: true)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: source, to: target)
    }
    static func replaceOnce(_ data: String, _ original: String, _ replacement: String) throws -> String {
        let parts = data.components(separatedBy: original)
        guard parts.count == 2 else { throw BuildToolError("Cannot set the initial fixture value: \(original)") }
        return parts[0] + replacement + parts[1]
    }
    static func embeddedWorker(_ text: String, path: URL) throws -> String {
        // The two shared fixture scripts declare WORKER as a top-level raw block.
        // Preserve every byte between its delimiters, including both newlines.
        let marker = "\nWORKER = r\"\"\""
        guard text.components(separatedBy: marker).count == 2,
              let start = text.range(of: marker)?.upperBound, text[start...].hasPrefix("\n"),
              let end = text[start...].range(of: "\n\"\"\"\n")?.lowerBound else {
            throw BuildToolError("\(path.path) has no reusable raw WORKER block")
        }
        return String(text[start...end])
    }
    static func stagePeers(_ scenarios: [Object], root: URL, peers: URL, modules: [String: Object]) throws {
        try directory(peers)
        for scenario in scenarios {
            let game = try string(scenario["module"])
            let path = root.appendingPathComponent("Modules/\(game)/tests/").appendingPathComponent(try string(scenario["worker"]))
            let folder = peers.appendingPathComponent(try string(scenario["id"]))
            try directory(folder)
            let source = try String(contentsOf: path, encoding: .utf8)
            var worker = try (scenario["embedded"] as? Bool ?? true) ? embeddedWorker(source, path: path) : source
            for pair in scenario["seeds"] as? [[String]] ?? [] {
                guard pair.count == 2 else { throw BuildToolError("Invalid preview seed") }
                worker = try replaceOnce(worker, pair[0], pair[1])
            }
            let tokens = try BuildIO.strings(scenario["protocolTokens"])
            guard tokens.count == 2, let version = modules[game]?["protocolVersion"] as? Int,
                  tokens.allSatisfy({ !$0.isEmpty && worker.contains($0) }) else {
                throw BuildToolError("\(path.path): reusable worker protocol placeholders disappeared")
            }
            worker = worker.replacingOccurrences(of: tokens[0], with: String(MGTBuildManifest.hostProtocolVersion))
                .replacingOccurrences(of: tokens[1], with: String(version))
            for (name, value) in scenario["files"] as? Object ?? [:] {
                try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
                    .write(to: folder.appendingPathComponent(name))
            }
            try Data(worker.utf8).write(to: folder.appendingPathComponent("worker.py"))
        }
    }

    static func stage(_ sources: [URL], in folder: URL, imports: [String] = []) throws {
        try directory(folder)
        let prelude = Data(imports.map { "@testable import \($0)\n" }.joined().utf8)
        var seen: Set<String> = []
        for source in sources {
            var name = source.lastPathComponent, count = 0
            while !seen.insert(name).inserted {
                count += 1
                name = "\(count)_\(source.lastPathComponent)"
            }
            var content = prelude
            content.append(try Data(contentsOf: source))
            try content.write(to: folder.appendingPathComponent(name))
        }
    }

    static func prepare(_ arguments: [String]) throws {
        guard arguments.count == 4 else {
            throw BuildToolError("Usage: prepare-workbench CHECKOUT OUTPUT BINDING_GENERATOR MACOS_TARGET")
        }
        let root = URL(fileURLWithPath: arguments[0]).resolvingSymlinksInPath()
        let work = URL(fileURLWithPath: arguments[1]).resolvingSymlinksInPath()
        let generator = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let platform = arguments[3]
        guard platform.range(of: #"\A[0-9]+(?:\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil else {
            throw BuildToolError("Invalid preview macOS target")
        }
        let scripts = root.appendingPathComponent("tests/native_speed_preview")
        let scenariosURL = scripts.appendingPathComponent("fixture_scenarios.json")
        guard let scenarios = try MGTMetadataJSON.decode(Data(contentsOf: scenariosURL)) as? [Object], !scenarios.isEmpty else {
            throw BuildToolError("Invalid preview scenario list")
        }
        let games = try Set(scenarios.map { try string($0["module"]) }).sorted()
        let selection = try MGTBuildManifest.normalizedSelection(root: root, selection: games.joined(separator: ","))
        guard let modules = selection["modules"] as? [Object] else { throw BuildToolError("Invalid preview module list") }
        let byID = try Dictionary(uniqueKeysWithValues: modules.map { (try string($0["id"]), $0) })
        try stagePeers(scenarios, root: root, peers: work.appendingPathComponent("peers"), modules: byID)

        let contents = work.appendingPathComponent("WorkbenchPreview.app/Contents")
        let resources = contents.appendingPathComponent("Resources")
        try directory(resources, parents: true)
        let executable = "WorkbenchPreview"
        try directory(contents.appendingPathComponent("MacOS"))
        for locale in ["en", "zh-CN"] {
            let file = "\(locale).lproj/Host.strings"
            try copy(root.appendingPathComponent("Resources/Localization/").appendingPathComponent(file),
                     to: resources.appendingPathComponent(file))
        }
        for game in games {
            let source = root.appendingPathComponent("Modules/\(game)/frontend/Presentation/Localization")
            for item in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) where item.pathExtension == "json" {
                try copy(item, to: resources.appendingPathComponent("Modules/\(game)/").appendingPathComponent(item.lastPathComponent))
            }
        }
        for resource in selection["appResources"] as? [Object] ?? [] {
            try copy(root.appendingPathComponent(try string(resource["source"])),
                     to: resources.appendingPathComponent(try string(resource["destination"])))
        }
        // Match the staged SwiftPM executable's declared deployment target.
        let plist = ["CFBundleExecutable": executable, "CFBundleIdentifier": "org.mgt.fixture.WorkbenchPreview",
                     "CFBundleName": "Workbench Speed Preview", "CFBundlePackageType": "APPL",
                     "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "LSMinimumSystemVersion": platform,
                     "NSPrincipalClass": "NSApplication"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let staging = work.appendingPathComponent("staged-workbench")
        let package = staging.appendingPathComponent("MacGamingTrainer")
        try directory(package, parents: true)
        let generated = staging.appendingPathComponent("bindings")
        let swift = try object(object(selection["frontend"])["swift"])
        guard let layout = swift["modules"] as? [Object] else { throw BuildToolError("Missing preview Swift layout") }
        var targets: [String] = [], names: [String] = []
        let threads = String(max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8)))
        let flags = ["-parse-as-library", "-whole-module-optimization", "-num-threads", threads]
        func quoted(_ values: [String]) -> String { "[" + values.map { String(reflecting: $0) }.joined(separator: ", ") + "]" }
        for entry in layout where entry["role"] as? String != "app" {
            let name = try string(entry["name"])
            let sources = try BuildIO.strings(entry["sources"])
            let dependencies = try BuildIO.strings(entry["dependencies"])
            var files = try sources.flatMap {
                try BuildIO.sourceFiles(root: root, directory: root.appendingPathComponent($0)).filter { $0.pathExtension == "swift" }
            }
            if entry["role"] as? String == "game" {
                guard sources.count == 1 else { throw BuildToolError("Expected a single frontend source directory") }
                let output = generated.appendingPathComponent(name)
                try BuildIO.run([generator.path, root.path, output.path, name,
                                 root.appendingPathComponent(sources[0]).path, "--scripted-fixture-peer"])
                files += try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
            }
            try stage(files, in: package.appendingPathComponent(name))
            names.append(name)
            targets.append(".target(name: \(String(reflecting: name)), dependencies: \(quoted(dependencies)), path: \(String(reflecting: name)), swiftSettings: [.unsafeFlags(\(quoted(flags + ["-enable-testing"])))])")
        }
        let support = root.appendingPathComponent("tests/fixtures/swift")
        let harness = ["TrainerBackendFixture.swift", "InMemoryDefaults.swift", "NativeAccessibility.swift"].map { support.appendingPathComponent($0) }
            + ["HostedSpeedPreview.swift", "WorkbenchPreviewHost.swift"].map { scripts.appendingPathComponent($0) }
        let runner = "WorkbenchPreview"
        try stage(harness, in: package.appendingPathComponent(runner), imports: names)
        targets.append(".executableTarget(name: \"WorkbenchPreview\", dependencies: \(quoted(names)), path: \"WorkbenchPreview\", swiftSettings: [.unsafeFlags(\(quoted(flags)))])")
        let manifest = """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(name: "MacGamingTrainer", platforms: [.macOS("\(platform)")],
            products: [.executable(name: "WorkbenchPreview", targets: ["WorkbenchPreview"])],
            targets: [\(targets.joined(separator: ",\n    "))], swiftLanguageModes: [.v5])
        """
        try Data((manifest + "\n").utf8).write(to: package.appendingPathComponent("Package.swift"))
    }

    static func main() {
        do { try prepare(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("Preview App: \(error)\n".utf8))
            exit(2)
        }
    }
}
