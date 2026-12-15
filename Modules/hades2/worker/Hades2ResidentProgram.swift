import Foundation

/// Loads the module-owned `runtime/hades.lua` resident script and stamps its
/// exact SHA-256 revision placeholder, matching `core.resident_source`.
struct Hades2ResidentProgram {
    private static let placeholder = "__MGT_RESIDENT_SOURCE_SHA256__"

    let revision: String
    let bootstrap: String

    init(moduleDirectory: URL) throws {
        let script = moduleDirectory.appendingPathComponent("backend/runtime/hades.lua")
        let data = try Data(contentsOf: script)
        guard let template = String(data: data, encoding: .utf8) else {
            throw BackendStorageError.malformed
        }
        revision = saveHash(data)
        bootstrap = template.replacingOccurrences(of: Self.placeholder, with: revision)
    }
}
