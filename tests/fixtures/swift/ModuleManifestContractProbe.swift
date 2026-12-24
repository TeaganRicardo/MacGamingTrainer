import Foundation

/// Compile only the Core contract, without source-tree or packaging code.
@main
struct ModuleManifestContractProbe {
    static func main() {
        do { try project() }
        catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
    }

    static func project() throws {
        let rows: [[String: Any]] = try CommandLine.arguments.dropFirst().map { path in
            let source = try Data(contentsOf: URL(fileURLWithPath: path))
            let declaration = try MGTModuleManifestContract.object(JSONSerialization.jsonObject(with: source), path)
            var metadata = try MGTModuleManifestContract.publicMetadata(raw: declaration)
            metadata["hostProtocolVersion"] = MGTModuleManifestContract.hostProtocolVersion
            return metadata
        }
        let bytes = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
        FileHandle.standardOutput.write(bytes)
    }
}
