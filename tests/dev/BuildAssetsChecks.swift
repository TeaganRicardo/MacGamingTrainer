import Foundation
import Darwin

// Focused host-tool checks; run with the two BuildSupport source files.
struct BuildAssetsChecks {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw BuildAssets.Failure(message) }
    }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mgt-build-assets-check-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let catalog = root.appendingPathComponent("目录😀.xcassets"), cache = root.appendingPathComponent("cache")
        try fm.createDirectory(at: catalog, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: catalog.appendingPathComponent("a.json"))
        let actool = root.appendingPathComponent("actool"), calls = root.appendingPathComponent("calls")
        let script = """
        #!/bin/sh
        while [ "$#" -gt 0 ]; do
          case "$1" in
            --compile) out="$2"; shift;;
            --output-partial-info-plist) info="$2"; shift;;
          esac
          shift
        done
        printf 'compiled assets' > "$out/Assets.car"
        printf '<plist version="1.0"><dict><key>NSAccentColorName</key><string>AccentColor</string></dict></plist>' > "$info"
        printf x >> '\(calls.path)'
        """
        try Data(script.utf8).write(to: actool)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: actool.path)
        let oldCache = ProcessInfo.processInfo.environment["MGT_BUILD_APP_ASSET_CACHE_DIR"]
        let oldSalt = ProcessInfo.processInfo.environment["MGT_BUILD_APP_ASSET_TOOLCHAIN"]
        defer {
            if let oldCache { setenv("MGT_BUILD_APP_ASSET_CACHE_DIR", oldCache, 1) } else { unsetenv("MGT_BUILD_APP_ASSET_CACHE_DIR") }
            if let oldSalt { setenv("MGT_BUILD_APP_ASSET_TOOLCHAIN", oldSalt, 1) } else { unsetenv("MGT_BUILD_APP_ASSET_TOOLCHAIN") }
        }
        setenv("MGT_BUILD_APP_ASSET_CACHE_DIR", cache.path, 1)
        unsetenv("MGT_BUILD_APP_ASSET_TOOLCHAIN")
        func count() throws -> Int { try Data(contentsOf: calls).count }
        func compile(_ name: String, minimum: String = "13.0") throws -> (URL, URL) {
            let outputs = root.appendingPathComponent(name), info = root.appendingPathComponent(name + ".plist")
            try fm.createDirectory(at: outputs, withIntermediateDirectories: true)
            try BuildAssets.compileAssets([actool.path, catalog.path, outputs.path, info.path, root.path, minimum, "AccentColor"])
            return (outputs, info)
        }
        let a = try compile("cold"), b = try compile("warm")
        try require(count() == 1, "Warm restore compiled again")
        try require(Data(contentsOf: a.0.appendingPathComponent("Assets.car")) == Data(contentsOf: b.0.appendingPathComponent("Assets.car")), "Assets differ")
        try require(Data(contentsOf: a.1) == Data(contentsOf: b.1), "Asset plist differs")
        let entries = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        try require(entries.count == 1, "Expected one compiled asset entry")
        let entry = entries[0]
        try Data("corrupt".utf8).write(to: entry.appendingPathComponent("resources/Assets.car"))
        _ = try compile("repaired")
        try require(count() == 2, "Corrupt assets reused")
        try Data("bad receipt".utf8).write(to: entry.appendingPathComponent("receipt.json"))
        _ = try compile("receipt-repaired")
        try require(count() == 3, "Corrupt receipt reused")
        _ = try compile("deployment", minimum: "14.0")
        try require(count() == 4, "Changed deployment reused")
        try Data("two".utf8).write(to: catalog.appendingPathComponent("a.json"))
        _ = try compile("input-change")
        try require(count() == 5, "Changed assets reused")
        setenv("MGT_BUILD_APP_ASSET_TOOLCHAIN", "new-toolchain", 1)
        _ = try compile("salt-change")
        try require(count() == 6, "Changed toolchain reused")
        try Data((script + "\n# changed\n").utf8).write(to: actool)
        _ = try compile("compiler-change")
        try require(count() == 7, "Changed compiler reused")
        unsetenv("MGT_BUILD_APP_ASSET_CACHE_DIR")
        _ = try compile("uncached")
        try require(count() == 8, "No-cache compilation omitted")
        try require(BuildAssets.jsonString("目录😀\n") == "\"\\u76ee\\u5f55\\ud83d\\ude00\\n\"", "v2 JSON encoding changed")
        try require(BuildAssets.files(catalog).map { BuildAssets.relative($0, to: catalog) } == ["a.json"], "Unicode path truncated")
        let manifest = root.appendingPathComponent("selection.json")
        try Data("{\"id\":\"all\",\"moduleIDs\":[\"hades\",\"hades2\"]}".utf8).write(to: manifest)
        for icon in ["0", "1"] {
            let metadata = root.appendingPathComponent("Info-\(icon).plist")
            let original: [String: Any] = ["CFBundleIconFile": "Old", "CFBundleVersion": "7", "Preserved": ["nested": true]]
            try PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0).write(to: metadata)
            try BuildAssets.patchInfo([metadata.path, "example.app", "App 中文", "13.0", icon, a.1.path, "arm64", "x86_64", "--source-root", root.path, "--selection-manifest", manifest.path])
            let value = try BuildAssets.plist(metadata)
            try require(value["CFBundleIdentifier"] as? String == "example.app", "Bundle id")
            try require(value["CFBundleDisplayName"] as? String == "App 中文", "Bundle name")
            try require(value["CFBundleVersion"] as? String == "7", "Version changed")
            try require(value["LSArchitecturePriority"] as? [String] == ["arm64", "x86_64"], "Architectures reordered")
            try require((value["CFBundleIconFile"] as? String) == (icon == "1" ? "AppIcon" : nil), "Icon handling")
            try require((value["MGTBuildIdentity"] as? [String: Any])?["sourceRevision"] as? String == "unknown", "Non-checkout identity")
            try require((value["Preserved"] as? [String: Bool])?["nested"] == true, "Unrelated plist field changed")
        }
        print("PASS native assets cache, invalidation, recovery and Info.plist checks")
    }
}
