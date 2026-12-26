import Foundation

func value<T>(_ dictionary: [String: Any], _ key: String) throws -> T {
    guard let result = dictionary[key] as? T else { throw HandoffError("Missing or invalid \(key)") }
    return result
}

func verify(_ path: String, revision: String, checksum: String) throws -> [String: Any] {
    guard revision.range(of: #"\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z"#, options: .regularExpression) != nil else {
        throw HandoffError("Use the full candidate commit SHA")
    }
    func source(_ name: String) throws -> Data { try ReleaseArchiveProof.command(["git", "cat-file", "blob", "\(revision):\(name)"]) }
    guard let product = try MGTMetadataJSON.decode(source("app.json")) as? [String: Any] else {
        throw HandoffError("Invalid app.json")
    }
    let version = try ReleaseArchiveProof.plist(source("Info.plist"))
    let app: [String: Any] = try value(product, "app")
    let appName: String = try value(app, "displayName")
    let modules: [String] = try value(product, "modules")
    let architectures: [String] = try value(product, "architectures")
    let minimum: String = try value(product, "minimumMacOS")
    let digest = try ReleaseArchiveProof.verify(URL(fileURLWithPath: path), checksum: checksum, appName: appName,
        expectedInfo: [
            "CFBundleShortVersionString": try value(version, "CFBundleShortVersionString") as Any,
            "CFBundleVersion": try value(version, "CFBundleVersion") as Any,
            "CFBundleIdentifier": try value(app, "bundleIdentifier") as String,
            "LSMinimumSystemVersion": minimum,
            "LSArchitecturePriority": architectures,
        ], expectedIdentity: [
            "sourceRevision": revision, "sourceState": "clean", "origin": "ci",
            "productSelection": modules.isEmpty ? "core-only" : "all", "moduleIDs": modules,
        ], modules: modules)
    return [
        "revision": revision, "sha256": digest,
        "version": try value(version, "CFBundleShortVersionString") as Any,
        "build": try value(version, "CFBundleVersion") as Any,
        "architectures": architectures, "minimumMacOS": minimum, "modules": modules,
    ]
}

@main enum ReleaseHandoff {
    static let usage = "usage: bash Tools/verify_release_handoff.sh ZIP --revision TESTED_COMMIT --sha256 TESTED_INNER_SHA256"

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            var position = 0, options: [String: String] = [:]
            var archive: String?, positionalOnly = false
            while position < arguments.count {
                let arg = arguments[position]
                position += 1
                if !positionalOnly && (arg == "--help" || arg == "-h") { print(usage); return }
                if !positionalOnly && arg == "--" { positionalOnly = true; continue }
                if !positionalOnly && arg.hasPrefix("-") {
                    let pair = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let option = String(pair[0])
                    guard ["--revision", "--sha256"].contains(option) else { throw HandoffError(usage) }
                    if pair.count == 2 { options[option] = String(pair[1]) }
                    else {
                        guard position < arguments.count else { throw HandoffError(usage) }
                        options[option] = arguments[position]
                        position += 1
                    }
                } else {
                    guard archive == nil else { throw HandoffError(usage) }
                    archive = arg
                }
            }
            guard let archive, let revision = options["--revision"], let checksum = options["--sha256"] else { throw HandoffError(usage) }
            let receipt = try verify(archive, revision: revision, checksum: checksum)
            let bytes = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: bytes, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("Release handoff: \(error)\n".utf8))
            exit(2)
        }
    }
}
