import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#endif

final class FixtureContracts: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-staging-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    private func write(_ name: String, _ value: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
        return url
    }
    private func command(_ executable: String, _ args: [String]) throws {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = args
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) \(args)")
    }
    private func tree(_ at: URL) -> [String] {
        (FileManager.default.enumerator(atPath: at.path)?.compactMap { $0 as? String } ?? []).sorted()
    }
    func testExportFiltersAndMetadata() throws {
        let source = root.appendingPathComponent("assets")
        let file = try write("assets/Nested/value", "hello")
        _ = try write("assets/Nested/.DS_Store", "ignore")
        _ = try write("assets/code.pyc", "ignore")
        _ = try write("assets/__pycache__/cached", "ignore")
        let timestamp = Date(timeIntervalSince1970: 1234567890)
        try FileManager.default.setAttributes([.posixPermissions: 0o750, .modificationDate: timestamp], ofItemAtPath: source.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        #if canImport(Darwin)
        try command("/usr/bin/xattr", ["-w", "com.example.mgt-staging", "directory", source.path])
        #endif
        let target = root.appendingPathComponent("staged")
        try BuildStaging.stageSourceTree(root: root, source: source, destination: target)
        XCTAssertEqual(tree(target), ["Nested", "Nested/value"])
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("Nested/value")), Data("hello".utf8))
        let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o750)
        XCTAssertEqual(attrs[.modificationDate] as? Date, timestamp)
        #if canImport(Darwin)
        var value = [CChar](repeating: 0, count: 16)
        XCTAssertEqual(getxattr(target.path, "com.example.mgt-staging", &value, value.count, 0, 0), 9)
        #endif
        XCTAssertThrowsError(try BuildStaging.stageSourceTree(root: root, source: source, destination: target))
    }
    func testIndexUsesWorkingTreeAndOmitsUntracked() throws {
        _ = try write("assets/known", "staged")
        try command("/usr/bin/env", ["git", "-C", root.path, "init", "-q"])
        try command("/usr/bin/env", ["git", "-C", root.path, "add", "assets/known"])
        _ = try write("assets/known", "working tree")
        _ = try write("assets/untracked", "must not ship")
        let target = root.appendingPathComponent("staged")
        try BuildStaging.stageSourceTree(root: root, source: root.appendingPathComponent("assets"), destination: target)
        XCTAssertEqual(tree(target), ["known"])
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("known"), encoding: .utf8), "working tree")
    }
    func testSourceAndDestinationLinksRejected() throws {
        _ = try write("assets/real", "value")
        let source = root.appendingPathComponent("assets")
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("alias").path, withDestinationPath: "real")
        XCTAssertThrowsError(try BuildStaging.stageSourceTree(root: root, source: source, destination: root.appendingPathComponent("staged")))
        try FileManager.default.removeItem(at: source.appendingPathComponent("alias"))
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "not-created")
        XCTAssertThrowsError(try BuildStaging.stageSourceTree(root: root, source: source, destination: dangling))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("not-created").path))
    }
    func testRuntimeLocalizationResourcesAndMarker() throws {
        _ = try write("Resources/Localization/en.lproj/Host.strings", "English")
        _ = try write("Resources/Localization/zh-CN.lproj/Host.strings", "中文")
        _ = try write("Modules/reference/data.txt", "resource")
        let selection: [String: Any] = ["id": "core-only", "swiftWorkerIDs": [String](), "moduleIDs": [String](),
                                         "modules": [[String: Any]](), "appResources": [[String: Any]]()]
        let target = root.appendingPathComponent("Example.app/Contents/Resources")
        try BuildStaging.stageRuntime(selection, root: root, resources: target)
        try BuildStaging.verifyHostLocalization(source: root.appendingPathComponent("Resources/Localization"), resources: target)
        let manifest = root.appendingPathComponent("selection.json")
        try JSONSerialization.data(withJSONObject: selection).write(to: manifest)
        let marker = target.appendingPathComponent("GAME_MODULES.json")
        XCTAssertTrue(try BuildStaging.run("write-game-modules", [manifest.path, marker.path]))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "[]\n")
        var bundled = selection
        bundled["moduleIDs"] = ["reference"]
        bundled["swiftWorkerIDs"] = ["reference"]
        XCTAssertThrowsError(try BuildStaging.stageRuntime(bundled, root: root, resources: target))
        try FileManager.default.createDirectory(at: target.appendingPathComponent("Modules"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try BuildStaging.stageRuntime(selection, root: root, resources: target))
        // Detached Pack fixture resources still use the checked resource stager.
        let resources = root.appendingPathComponent("PackResources")
        try BuildStaging.packageAppResources(["appResources": [["source": "Modules/reference/data.txt", "destination": "data.txt"]]],
                                             root: root, resources: resources)
        XCTAssertEqual(try String(contentsOf: resources.appendingPathComponent("data.txt"), encoding: .utf8), "resource")
        XCTAssertThrowsError(try BuildStaging.packageAppResources(["appResources": [["source": "Modules/reference/data.txt", "destination": "../../outside"]]], root: root, resources: resources))

    }
    #if canImport(Darwin)
    func testCleanupIsSelectiveAndDoesNotFollowLinks() throws {
        let file = try write("Example.app/Contents/file", "value")
        let external = try write("external", "untouched")
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("alias").path, withDestinationPath: external.path)
        let finder = String(repeating: "01", count: 32)
        for path in [file.path, external.path] { try command("/usr/bin/xattr", ["-wx", "com.apple.FinderInfo", finder, path]) }
        XCTAssertEqual(getxattr(file.path, "com.apple.FinderInfo", nil, 0, 0, 0), 32)
        XCTAssertEqual(getxattr(external.path, "com.apple.FinderInfo", nil, 0, 0, 0), 32)
        try command("/usr/bin/xattr", ["-w", "com.example.mgt-staging", "keep", file.path])
        try BuildStaging.cleanSigningMetadata(app: app, staging: root)
        XCTAssertEqual(getxattr(file.path, "com.apple.FinderInfo", nil, 0, 0, 0), -1)
        XCTAssertEqual(getxattr(external.path, "com.apple.FinderInfo", nil, 0, 0, 0), 32)
        XCTAssertEqual(getxattr(file.path, "com.example.mgt-staging", nil, 0, 0, 0), 4)
        let alias = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: app.path)
        XCTAssertThrowsError(try BuildStaging.cleanSigningMetadata(app: alias, staging: root))
    }
    private func signedApp(_ name: String, module: String) throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        _ = try write("\(name).app/Contents/Resources/ACTIVE_GAME_ID", module + "\n")
        let source = try write("\(name).c", "int main(void) { return 0; }\n")
        let binary = app.appendingPathComponent("Contents/MacOS/Fixture")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try command("/usr/bin/clang", [source.path, "-o", binary.path])
        let info: [String: Any] = ["CFBundleIdentifier": "org.example.mgt.staging", "CFBundleExecutable": "Fixture", "CFBundleName": name, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", app.path])
        return app
    }
    func testSignedPublicationAndModuleMismatch() throws {
        let first = try signedApp("First", module: "reference")
        let sourceMarker = first.appendingPathComponent("Contents/Resources/ACTIVE_GAME_ID")
        let attribute = "com.example.mgt-publication"
        try command("/usr/bin/xattr", ["-w", attribute, "keep", sourceMarker.path])
        try command("/usr/bin/xattr", ["-wx", "com.apple.FinderInfo", String(repeating: "01", count: 32), sourceMarker.path])
        let dist = root.appendingPathComponent("dist")
        try BuildStaging.publishApp(source: first, dist: dist, name: "Product")
        let product = dist.appendingPathComponent("Product.app")
        try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", product.path])
        let installedMarker = product.appendingPathComponent("Contents/Resources/ACTIVE_GAME_ID")
        let expected = Array("keep".utf8)
        var retained = [UInt8](repeating: 0, count: expected.count)
        XCTAssertEqual(getxattr(installedMarker.path, attribute, &retained, retained.count, 0, 0), expected.count)
        XCTAssertEqual(retained, expected)
        XCTAssertEqual(getxattr(installedMarker.path, "com.apple.FinderInfo", nil, 0, 0, 0), -1)
        XCTAssertEqual(getxattr(sourceMarker.path, "com.apple.FinderInfo", nil, 0, 0, 0), 32)
        let second = try signedApp("Second", module: "reference")
        try BuildStaging.publishApp(source: second, dist: dist, name: "Product")
        let priorInfo = try Data(contentsOf: product.appendingPathComponent("Contents/Info.plist"))
        let foreign = try signedApp("Foreign", module: "other")
        XCTAssertThrowsError(try BuildStaging.publishApp(source: foreign, dist: dist, name: "Product"))
        XCTAssertEqual(try Data(contentsOf: product.appendingPathComponent("Contents/Info.plist")), priorInfo)
        _ = try write("Second.app/Contents/Resources/ACTIVE_GAME_ID", "tampered\n")
        XCTAssertThrowsError(try BuildStaging.publishApp(source: second, dist: dist, name: "Product"))
        XCTAssertEqual(try Data(contentsOf: product.appendingPathComponent("Contents/Info.plist")), priorInfo)
        XCTAssertEqual(tree(dist).filter { $0.hasPrefix(".mgt-publish-") || $0.contains("previous-") }, [])
        let alias = root.appendingPathComponent("dist-alias")
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: dist.path)
        XCTAssertThrowsError(try BuildStaging.publishApp(source: first, dist: alias, name: "Product"))
    }
    #endif
}
