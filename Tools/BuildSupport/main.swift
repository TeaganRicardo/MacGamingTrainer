import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    guard let command = arguments.first else { throw BuildToolError("Expected a packaging command") }
    let values = Array(arguments.dropFirst())
    let handlers: [(String, [String]) throws -> Bool] = [BuildManifest.run, BuildProducts.run, BuildStaging.run, BuildAssets.run, BuildNative.run, BuildSigning.run, BuildVerify.run]
    var handled = false
    for handler in handlers where !handled { handled = try handler(command, values) }
    if !handled { throw BuildToolError("Unknown packaging command: \(command)") }
} catch {
    FileHandle.standardError.write(Data("Packaging failed: \(error)\n".utf8))
    exit(2)
}
