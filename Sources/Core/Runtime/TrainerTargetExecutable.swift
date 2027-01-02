#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// A kernel executable path and the enclosing bundle metadata, shared by
/// Host notification matching and the backend's authoritative target query.
struct TrainerTargetExecutable {
    let url: URL
    let bundle: URL?

    init(_ path: String) {
        url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let macOS = url.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let root = contents.deletingLastPathComponent()
        bundle = macOS.lastPathComponent == "MacOS" && contents.lastPathComponent == "Contents"
            && root.pathExtension == "app" ? root : nil
    }

    /// The folder the game is installed in: the program's own, or the one that
    /// holds its app bundle.
    var folder: URL { (bundle ?? url).deletingLastPathComponent() }

    /// One game build as players can compare it, the same in every language.
    static func build(version: String?, steamBuild: String?) -> String {
        [version, steamBuild.map { "Steam " + $0 }].compactMap { $0 }.joined(separator: " · ")
    }

    static func path(for pid: pid_t) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return nil
        #endif
    }

    private func bundleInfo() -> [String: Any]? {
        guard let bundle,
              let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    func matches(suffix: String, bundleID: String, processName: String = "", presenceOnly: Bool = false) -> Bool {
        if !suffix.isEmpty {
            // A bare game program can be wrapped in an app bundle where it was installed.
            let unwrapped = folder.appendingPathComponent(url.lastPathComponent)
            guard [url, unwrapped].contains(where: { $0.path.hasSuffix("/" + suffix) }) else { return false }
        }
        guard !bundleID.isEmpty else { return !suffix.isEmpty }
        let info = bundleInfo()
        let actual = (info?["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let actual, !actual.isEmpty {
            guard actual == bundleID else { return false }
        } else if suffix.isEmpty && !presenceOnly {
            return false
        }
        return !suffix.isEmpty || processName.isEmpty || url.lastPathComponent == processName
            || info?["CFBundleExecutable"] as? String == processName
    }
}
