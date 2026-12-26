import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct PreparationError: Error, CustomStringConvertible { let description: String }

func prepare(_ arguments: [String]) throws {
    guard arguments.count == 1 else {
        throw PreparationError(description: "Usage: swift prepare_project.swift OUTPUT")
    }
    let fm = FileManager.default
    let requested = URL(fileURLWithPath: arguments[0])
    try fm.createDirectory(at: requested, withIntermediateDirectories: true)
    guard let resolved = realpath(requested.path, nil) else {
        throw PreparationError(description: "Cannot resolve the preview directory")
    }
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved))
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for name in ["PreviewUITestApp.swift", "PreviewUITests.swift"] {
        try Data(contentsOf: source.appendingPathComponent(name)).write(to: root.appendingPathComponent(name), options: .atomic)
    }
    // XCTest can read the staged fixture but its runner cannot create files there.
    // Prepare each launch's private HOME before starting Xcode, not in the test.
    struct Scenario: Decodable { let id: String }
    let scenarios = try JSONDecoder().decode([Scenario].self,
        from: Data(contentsOf: source.appendingPathComponent("fixture_scenarios.json")))
    var nonces: [String: String] = [:]
    for scenario in scenarios {
        let folder = root.appendingPathComponent("peers/\(scenario.id)")
        for locale in ["en", "zh-CN"] {
            let nonce = UUID().uuidString
            try fm.createDirectory(at: folder.appendingPathComponent("home-\(nonce)"),
                                   withIntermediateDirectories: false)
            nonces["\(scenario.id):\(locale)"] = nonce
        }
    }
    let paths = "enum FixturePaths { static let home = \(String(reflecting: root.path)); static let nonces = \(String(reflecting: nonces)) }\n"
    try Data(paths.utf8).write(to: root.appendingPathComponent("FixturePaths.swift"), options: .atomic)

    // The staged App plist and SwiftPM graph already use the manifest's
    // deployment floor. Use that exact value for all three Xcode settings.
    let plist = try Data(contentsOf: root.appendingPathComponent("WorkbenchPreview.app/Contents/Info.plist"))
    guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
          let minimum = info["LSMinimumSystemVersion"] as? String,
          minimum.range(of: #"\A[0-9]+(?:\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil else {
        throw PreparationError(description: "Missing or invalid staged preview deployment minimum")
    }
    let template = source.appendingPathComponent("Project")
    let project = root.appendingPathComponent("NativeSpeedPreview.xcodeproj")
    let schemes = project.appendingPathComponent("xcshareddata/xcschemes")
    try fm.createDirectory(at: schemes, withIntermediateDirectories: true)
    let projectText = try String(contentsOf: template.appendingPathComponent("project.pbxproj"), encoding: .utf8)
    let token = "__MGT_PREVIEW_MINIMUM_MACOS__"
    guard projectText.components(separatedBy: token).count == 4 else {
        throw PreparationError(description: "Expected three preview deployment settings")
    }
    try projectText.replacingOccurrences(of: token, with: minimum)
        .write(to: project.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    try Data(contentsOf: template.appendingPathComponent("NativeSpeedPreview.xcscheme"))
        .write(to: schemes.appendingPathComponent("NativeSpeedPreview.xcscheme"), options: .atomic)
}

do {
    try prepare(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("Preview project: \(error)\n".utf8))
    exit(2)
}
