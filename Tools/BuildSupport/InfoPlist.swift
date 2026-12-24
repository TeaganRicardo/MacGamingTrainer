#if os(macOS)
import Foundation

extension BuildAssets {
    static func git(_ root: URL, _ args: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", root.path] + args
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit && process.terminationStatus == 0 else { throw Failure("git failed") }
        var text = String(decoding: data, as: UTF8.self)
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }
    static func buildIdentity(_ root: URL, _ selection: [String: Any]) -> [String: Any] {
        var revision = "unknown", state = "unknown"
        do {
            let top = try url(git(root, ["rev-parse", "--show-toplevel"]))
            if top.resolvingSymlinksInPath() == root.resolvingSymlinksInPath() {
                let head = try git(root, ["rev-parse", "--verify", "HEAD"])
                if (head.count == 40 || head.count == 64) && head.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                    revision = head
                    state = try git(root, ["status", "--porcelain=v1", "--untracked-files=normal"]).isEmpty ? "clean" : "dirty"
                }
            }
        } catch {}
        let origin = revision == "unknown" ? "unknown" : (ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" ? "ci" : "local")
        return ["origin": origin, "sourceRevision": revision, "sourceState": state,
                "productSelection": selection["id"]!, "moduleIDs": selection["moduleIDs"]!]
    }
    static func patchInfo(_ args: [String]) throws {
        guard args.count >= 11, let sourceFlag = args.firstIndex(of: "--source-root"), sourceFlag >= 7, sourceFlag + 1 < args.count,
              let selectionFlag = args.firstIndex(of: "--selection-manifest"), selectionFlag + 1 < args.count else {
            throw Failure("patch-info-plist expects plist, bundle-id, app-name, minimum, has-icon, asset-info, architectures, --source-root and --selection-manifest")
        }
        let firstFlag = min(sourceFlag, selectionFlag)
        guard firstFlag >= 7 else { throw Failure("Missing package architectures") }
        let path = url(args[0]), assetInfo = try plist(url(args[5]))
        guard let accent = assetInfo["NSAccentColorName"] else { throw Failure("Asset info lacks NSAccentColorName") }
        guard let selection = try JSONSerialization.jsonObject(with: Data(contentsOf: url(args[selectionFlag + 1]))) as? [String: Any],
              selection["id"] != nil, selection["moduleIDs"] != nil else { throw Failure("Invalid selection manifest") }
        var data = try plist(path)
        data["CFBundleIdentifier"] = args[1]
        data["CFBundleName"] = args[2]
        data["CFBundleDisplayName"] = args[2]
        data["LSMinimumSystemVersion"] = args[3]
        data["LSArchitecturePriority"] = Array(args[6..<firstFlag])
        data["CFBundleIconFile"] = args[4] == "1" ? "AppIcon" : nil
        data["NSAccentColorName"] = accent
        data["MGTBuildIdentity"] = buildIdentity(url(args[sourceFlag + 1]), selection)
        try PropertyListSerialization.data(fromPropertyList: data, format: .xml, options: 0).write(to: path)
    }
}
#endif
