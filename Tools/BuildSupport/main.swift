import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    guard let command = arguments.first else { throw BuildToolError("Expected a packaging command") }
    let values = Array(arguments.dropFirst())
    var handlers: [(String, [String]) throws -> Bool] = [
        BuildManifest.run, BuildPackManifest.run, BuildPackBuilder.run, BuildFrontendInputs.run, DirectWorkers.run, BuildDevelopmentWorkers.run, BuildStaging.run, BuildNative.run, BuildSigning.run, BuildVerify.run, BuildIndependentRelease.run
    ]
    #if os(macOS)
    handlers.append(BuildAssets.run)
    #endif
    var handled = false
    for handler in handlers where !handled { handled = try handler(command, values) }
    if !handled { throw BuildToolError("Unknown packaging command: \(command)") }
} catch {
    FileHandle.standardError.write(Data("Packaging failed: \(error)\n".utf8))
    exit(2)
}
