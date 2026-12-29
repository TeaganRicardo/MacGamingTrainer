import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct AppPublicationChecks {
    enum Fault: Error, CaseIterable {
        case copy, candidateRename, verification, removeFailed, restorePrevious
    }
    struct Failure: Error { let description: String }
    static var files: FileManager { .default }
    static let product = "Product.app"
    static let relativePayload = "Contents/Resources/payload.txt"

    static func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try condition() else { throw Failure(description: "App publication check failed at line \(line)") }
    }

    static func fixture(_ directory: URL, payload: String) throws {
        let resources = directory.appendingPathComponent("Contents/Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("core-only\n".utf8).write(to: resources.appendingPathComponent("ACTIVE_GAME_ID"))
        try Data(payload.utf8).write(to: resources.appendingPathComponent("payload.txt"))
    }

    static func withApps(_ body: (URL, URL) throws -> Void) throws {
        let root = files.temporaryDirectory.appendingPathComponent("mgt-app-publication-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("Source.app"), dist = root.appendingPathComponent("dist")
        try fixture(source, payload: "new")
        try fixture(dist.appendingPathComponent(product), payload: "old")
        try body(source, dist)
    }

    static func payload(_ app: URL) throws -> String {
        try String(contentsOf: app.appendingPathComponent(relativePayload), encoding: .utf8)
    }

    static func expectFailure(_ body: () throws -> Void) throws -> Error {
        do { try body() } catch { return error }
        throw Failure(description: "Publication accepted an injected failure")
    }

    static func fault(_ fault: Fault) throws {
        try withApps { source, dist in
            let output = dist.appendingPathComponent(product)
            let original = try Data(contentsOf: output.appendingPathComponent(relativePayload))
            let startingDirectory = files.currentDirectoryPath
            var verifications = 0
            let verify: (String) throws -> Void = { path in
                verifications += 1
                try check(payload(URL(fileURLWithPath: path)) == "new")
                if path == product, fault != .copy && fault != .candidateRename { throw Fault.verification }
            }
            let error = try expectFailure {
                if fault == .copy {
                    try AppPublication.publish(source: source, dist: dist, name: "Product",
                                               cleanSigningMetadata: { _, _ in }, verifySignature: verify,
                                               copy: { _, candidate in
                        try files.createDirectory(atPath: candidate, withIntermediateDirectories: false)
                        throw Fault.copy
                    })
                } else {
                    try AppPublication.publish(source: source, dist: dist, name: "Product",
                                               cleanSigningMetadata: { _, _ in }, verifySignature: verify,
                                               renamePath: { from, to in
                        if (fault == .candidateRename && from.hasPrefix(".mgt-publish-") && to == product)
                            || (fault == .removeFailed && from == product && to.hasSuffix(".failed.app"))
                            || (fault == .restorePrevious && from.hasPrefix(".Product.previous-") && to == product) {
                            errno = EIO
                            return -1
                        }
                        return rename(from, to)
                    })
                }
            }
            try check(files.currentDirectoryPath == startingDirectory)
            try check(payload(source) == "new")
            let entries = try files.contentsOfDirectory(at: dist, includingPropertiesForKeys: nil)
            try check(!entries.contains { $0.lastPathComponent.hasPrefix(".mgt-publish-") })
            switch fault {
            case .copy, .candidateRename, .verification:
                try check(entries.map(\.lastPathComponent) == [product])
                try check(Data(contentsOf: output.appendingPathComponent(relativePayload)) == original)
                switch fault {
                case .copy: try check(error as? Fault == .copy && verifications == 0)
                case .candidateRename:
                    try check((error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EIO))
                    try check(verifications == 1)
                default: try check(error as? Fault == .verification && verifications == 2)
                }
            case .removeFailed, .restorePrevious:
                let backups = entries.filter { $0.lastPathComponent.hasPrefix(".Product.previous-") }
                try check(backups.count == 1 && verifications == 2)
                let backup = backups[0]
                try check(Data(contentsOf: backup.appendingPathComponent(relativePayload)) == original)
                try check(entries.filter { (try? payload($0)) == "old" } == backups)
                // Foundation can enumerate /var via its /private alias. Check
                // the exact path the caller supplied and its actual contents.
                let reported = dist.appendingPathComponent(backup.lastPathComponent)
                try check(String(describing: error).contains("preserved backup at \(reported.path)"))
                try check(Data(contentsOf: reported.appendingPathComponent(relativePayload)) == original)
            }
        }
    }

    static func replace(mask: mode_t) throws {
        try withApps { source, dist in
            let resources = source.appendingPathComponent("Contents/Resources")
            let icon = resources.appendingPathComponent("icon.icns")
            let privateValue = source.appendingPathComponent(relativePayload)
            let link = resources.appendingPathComponent("icon-alias")
            try Data("icon".utf8).write(to: icon)
            try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: icon.path)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privateValue.path)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dist.path)
            try files.createSymbolicLink(atPath: link.path, withDestinationPath: icon.lastPathComponent)
            let originalMask = umask(mask)
            defer { _ = umask(originalMask) }
            var verifications = 0
            try AppPublication.publish(source: source, dist: dist, name: "Product",
                                       cleanSigningMetadata: { _, _ in }, verifySignature: { _ in verifications += 1 })
            let output = dist.appendingPathComponent(product)
            try check(verifications == 2)
            try check(payload(output) == "new")
            for file in [icon, privateValue] {
                let copy = output.appendingPathComponent("Contents/Resources/\(file.lastPathComponent)")
                try check(Data(contentsOf: copy) == Data(contentsOf: file))
                let old = try files.attributesOfItem(atPath: file.path)
                let new = try files.attributesOfItem(atPath: copy.path)
                for key in [FileAttributeKey.posixPermissions, .ownerAccountID, .groupOwnerAccountID] {
                    let expected = old[key] as? NSNumber
                    try check(expected != nil && expected == new[key] as? NSNumber)
                }
            }
            let copiedLink = output.appendingPathComponent("Contents/Resources/icon-alias")
            try check(files.destinationOfSymbolicLink(atPath: copiedLink.path) == icon.lastPathComponent)
            try check((files.attributesOfItem(atPath: dist.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            try check(files.contentsOfDirectory(atPath: dist.path) == [product])
        }
    }

    static func main() throws {
        for failure in Fault.allCases { try fault(failure) }
        for mask: mode_t in [0o022, 0o077] { try replace(mask: mask) }
        print("app_publication_transaction_ok")
    }
}
