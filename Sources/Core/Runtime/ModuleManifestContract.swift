import Foundation
import CoreFoundation

struct MGTManifestError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Shared protocol identity and public module metadata, independent of source-tree layout.
enum MGTModuleManifestContract {
    typealias Object = [String: Any]
    // Host JSONL envelope version; module protocols are independent.
    static let hostProtocolVersion = 6
    static let minimumHostProtocolVersion = hostProtocolVersion
    static let idPattern = "[a-z][a-z0-9_]{0,63}"
    static let presentationPrefixPattern = "[A-Za-z][A-Za-z0-9_]*\\."
    /// The game's own release number, independent of the App's product version.
    static let packVersionPattern = "(?:0|[1-9][0-9]{0,8})(?:\\.(?:0|[1-9][0-9]{0,8})){2}"

    // Host request deadlines use integral nanoseconds. Keep every declared
    // budget nonzero and safely representable by the Host's transport clock.
    static let commandTimeoutRange: ClosedRange<Double> = 1e-9...86_400
    static func isValidCommandTimeout(_ seconds: Double) -> Bool {
        seconds.isFinite && commandTimeoutRange.contains(seconds)
    }

    static func isValidPresentationPrefix(_ prefix: String) -> Bool {
        matches(prefix, presentationPrefixPattern)
            && !prefix.hasPrefix("host.")
            && !"host.".hasPrefix(prefix)
    }

    static func hostCapabilities(raw: Object) throws -> Object? {
        guard let value = raw["hostCapabilities"] else { return nil }
        let caps = try object(value, "hostCapabilities")
        let required: Set<String> = ["recoversLostOutcomes", "quitResetSettingsPaths", "presentationKeyPrefix"]
        let allowed = required.union(["sidebarIconResource", "workbench", "residentResources"])
        try check(
            Set(caps.keys).isSuperset(of: required) && Set(caps.keys).isSubset(of: allowed),
            "hostCapabilities has missing or unknown fields."
        )
        guard caps["recoversLostOutcomes"] != nil else {
            throw MGTManifestError("hostCapabilities.recoversLostOutcomes is required.")
        }
        let recovers = try bool(caps["recoversLostOutcomes"], false, "hostCapabilities.recoversLostOutcomes")
        var resetPaths: [String] = []
        var seenPaths = Set<String>()
        for item in try array(caps["quitResetSettingsPaths"], "hostCapabilities.quitResetSettingsPaths", defaultEmpty: false) {
            let path = try relative(item, "hostCapabilities.quitResetSettingsPaths")
            try check(seenPaths.insert(path).inserted, "hostCapabilities.quitResetSettingsPaths must not contain duplicates.")
            resetPaths.append(path)
        }
        let prefix = try string(caps["presentationKeyPrefix"], "hostCapabilities.presentationKeyPrefix")
        try check(
            isValidPresentationPrefix(prefix),
            "hostCapabilities.presentationKeyPrefix must be a dot-terminated identifier not overlapping host."
        )
        var result: Object = [
            "recoversLostOutcomes": recovers,
            "quitResetSettingsPaths": resetPaths,
            "presentationKeyPrefix": prefix,
        ]
        if let icon = caps["sidebarIconResource"] {
            result["sidebarIconResource"] = try relative(icon, "hostCapabilities.sidebarIconResource")
        }
        if let resident = caps["residentResources"] {
            result["residentResources"] = try array(resident, "hostCapabilities.residentResources").map {
                try relative($0, "hostCapabilities.residentResources")
            }
        }
        if let workbench = caps["workbench"] {
            result["workbench"] = try relative(workbench, "hostCapabilities.workbench")
        }
        return result
    }

    static func check(_ valid: Bool, _ message: String) throws {
        if !valid { throw MGTManifestError(message) }
    }
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
    }
    static func object(_ value: Any?, _ name: String) throws -> Object {
        guard let result = value as? Object else { throw MGTManifestError("\(name) must be an object.") }
        return result
    }
    static func string(_ value: Any?, _ name: String) throws -> String {
        guard let result = value as? String else { throw MGTManifestError("\(name) must be a string.") }
        return result
    }
    static func bool(_ value: Any?, _ fallback: Bool, _ name: String) throws -> Bool {
        guard let value else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
            throw MGTManifestError("\(name) must be boolean.")
        }
        return n.boolValue
    }
    static func array(_ value: Any?, _ name: String, defaultEmpty: Bool = true) throws -> [Any] {
        if value == nil && defaultEmpty { return [] }
        guard let result = value as? [Any] else { throw MGTManifestError("\(name) must be an array.") }
        return result
    }
    static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func relative(_ value: Any?, _ name: String) throws -> String {
        let text = try string(value, name)
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        try check(!trimmed(text).isEmpty && !text.hasPrefix("/") && !text.contains("\\") && !parts.contains("..") && parts.contains(where: { $0 != "." }), "\(name) must stay inside the project root.")
        return parts.filter { $0 != "." }.joined(separator: "/")
    }
    static func publicMetadata(raw: Object) throws -> Object {
        try check(raw["backend"] == nil, "backend is retired; declare module files in appResources.")
        let id = try string(raw["id"], "id")
        try check(matches(id, idPattern), "id must be a lowercase safe identifier.")
        let display = try string(raw["displayName"], "displayName")
        try check(!trimmed(display).isEmpty && display.unicodeScalars.count <= 120, "displayName must be a non-empty string.")
        let pack = try string(raw["packVersion"], "packVersion")
        try check(matches(pack, packVersionPattern), "packVersion must be MAJOR.MINOR.PATCH.")
        guard let proto = raw["protocolVersion"] as? NSNumber, CFGetTypeID(proto) != CFBooleanGetTypeID(), !["d", "f"].contains(String(cString: proto.objCType)), proto.doubleValue.rounded() == proto.doubleValue, (1...1_000_000).contains(proto.intValue) else { throw MGTManifestError("protocolVersion must be a positive integer.") }
        let t = try object(raw["targetApplication"], "targetApplication")
        let process = try string(t["processName"], "targetApplication.processName")
        let bundle = try string(t["bundleIdentifier"] ?? "", "targetApplication.bundleIdentifier")
        let suffix = try string(t["executablePathSuffix"] ?? "", "targetApplication.executablePathSuffix")
        try check(!trimmed(process).isEmpty && process.unicodeScalars.count <= 120 && bundle.unicodeScalars.count <= 255, "Invalid targetApplication identity.")
        try check(!suffix.contains("\\") && !suffix.hasPrefix("/") && !suffix.split(separator: "/").contains(".."), "targetApplication.executablePathSuffix must be a contained relative path.")
        try check(!trimmed(bundle).isEmpty || !trimmed(suffix).isEmpty, "targetApplication requires bundleIdentifier or executablePathSuffix.")
        if let steam = raw["steamAppId"] { try check(matches(try string(steam, "steamAppId"), "[1-9][0-9]*"), "steamAppId must be a positive decimal string.") }
        var target: Object = ["processName": trimmed(process), "bundleIdentifier": trimmed(bundle)]
        if !trimmed(suffix).isEmpty { target["executablePathSuffix"] = trimmed(suffix) }
        var result: Object = ["id": id, "displayName": trimmed(display), "packVersion": pack, "protocolVersion": proto.intValue, "targetApplication": target]
        if let save = raw["saveManagement"], !(save is NSNull) {
            let s = try object(save, "saveManagement")
            try check(s["provider"] == nil, "saveManagement.provider is retired.")
            let roots = try array(s["roots"], "saveManagement.roots", defaultEmpty: false)
            try check(!roots.isEmpty, "saveManagement.roots must be non-empty.")
            var ids = Set<String>()
            for item in roots {
                let root = try object(item, "saveManagement.root")
                let rid = try string(root["id"], "save root id")
                try check(matches(rid, idPattern) && ids.insert(rid).inserted, "saveManagement root IDs must be unique safe identifiers.")
                let path = trimmed(try string(root["path"], "save root path"))
                try check(path.hasPrefix("/") || path.hasPrefix("~/"), "saveManagement root path must be absolute or ~-relative.")
                let includes = try array(root["include"], "save root include", defaultEmpty: false)
                try check(!includes.isEmpty, "saveManagement include must not be empty.")
                for item in includes { _ = try relative(trimmed(try string(item, "include pattern")), "include pattern") }
            }
            let policy = try string(s["restorePolicy"] ?? "hotPreferred", "restorePolicy")
            try check(["hotPreferred", "stoppedOnly"].contains(policy), "Invalid save restorePolicy.")
            result["saveManagement"] = ["supported": true, "hotBackup": try bool(s["hotBackup"], true, "hotBackup"), "restorePolicy": policy, "stagedRestore": try bool(s["stagedRestore"], false, "stagedRestore")]
        }
        return result
    }
}
