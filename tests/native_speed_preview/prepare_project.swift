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

    // These are the original project and shared scheme, unchanged and local to the fixture.
    let template = source.appendingPathComponent("Project")
    let project = root.appendingPathComponent("NativeSpeedPreview.xcodeproj")
    let schemes = project.appendingPathComponent("xcshareddata/xcschemes")
    try fm.createDirectory(at: schemes, withIntermediateDirectories: true)
    for (file, folder) in [("project.pbxproj", project), ("NativeSpeedPreview.xcscheme", schemes)] {
        try Data(contentsOf: template.appendingPathComponent(file)).write(to: folder.appendingPathComponent(file), options: .atomic)
    }
}

do {
    try prepare(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("Preview project: \(error)\n".utf8))
    exit(2)
}
