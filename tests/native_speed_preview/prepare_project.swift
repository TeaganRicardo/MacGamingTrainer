import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct PreparationError: Error, CustomStringConvertible { let description: String }

func prepare(_ arguments: [String]) throws {
    guard arguments.count == 2 else {
        throw PreparationError(description: "Usage: swift prepare_project.swift OUTPUT PEER_INTERPRETER")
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
    let interpreter = arguments[1]
    guard interpreter.hasPrefix("/"), fm.isExecutableFile(atPath: interpreter) else {
        throw PreparationError(description: "Expected the absolute interpreter path for the existing scripted peers")
    }

    for name in ["PreviewUITestApp.swift", "PreviewUITests.swift"] {
        try Data(contentsOf: source.appendingPathComponent(name)).write(to: root.appendingPathComponent(name), options: .atomic)
    }
    let paths = "enum FixturePaths { static let home = \(String(reflecting: root.path)); static let python = \(String(reflecting: interpreter)) }\n"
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
