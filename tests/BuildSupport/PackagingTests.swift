import XCTest

extension FixtureContracts {
    func testArchiveAcceptance() throws { try BuildVerifyChecks.run() }
    func testPackPublicationRollback() throws {
        let checkoutPath = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_REPOSITORY_ROOT"])
        let checkout = URL(fileURLWithPath: checkoutPath, isDirectory: true)
        let root = try BuildVerify.temp("mgt-pack-publication-checks-")
        defer { try? FileManager.default.removeItem(at: root) }
        try BuildVerifyChecks.checkPackPublication(root: root, checkout: checkout)
    }
    func testAssetCacheAndMetadata() throws { try BuildAssetsChecks.run() }
}

extension FixtureContracts {
    func testMetadataJSONSemantics() throws {
        for literal in ["1", "1.0", "true"] {
            let value = try MGTBuildManifest.object(MGTMetadataJSON.decode(Data("{\"schemaVersion\":\(literal)}".utf8)), "fixture")
            XCTAssertNoThrow(try MGTBuildManifest.validateProductSchema(value))
        }
        for literal in ["1.9", "0", "2", "false", "\"1\"", "null"] {
            let value = try MGTBuildManifest.object(MGTMetadataJSON.decode(Data("{\"schemaVersion\":\(literal)}".utf8)), "fixture")
            XCTAssertThrowsError(try MGTBuildManifest.validateProductSchema(value))
        }
        let duplicate = try MGTBuildManifest.object(MGTMetadataJSON.decode(Data(#"{"id":"old","nested":{"k":1,"k":2},"array":[{"v":false,"v":true}],"\u0069d":"new","integer":1,"floating":1.0}"#.utf8)), "fixture")
        XCTAssertEqual(duplicate["id"] as? String, "new")
        XCTAssertEqual((duplicate["nested"] as? [String: Any])?["k"] as? Int, 2)
        XCTAssertEqual((duplicate["array"] as? [[String: Any]])?.first?["v"] as? Bool, true)
        let integer = try XCTUnwrap(duplicate["integer"] as? NSNumber)
        let floating = try XCTUnwrap(duplicate["floating"] as? NSNumber)
        XCTAssertNotEqual(String(cString: integer.objCType), String(cString: floating.objCType))
        for invalid in [Data(#"{"id":}"#.utf8), Data(#"{"list":[1,]}"#.utf8), Data(#"{"id":"x",}"#.utf8),
                        Data([0xef, 0xbb, 0xbf]) + Data("{}".utf8), Data([123, 0, 125, 0]), Data([0xff])] {
            XCTAssertThrowsError(try MGTMetadataJSON.decode(invalid))
        }
    }
}

extension FixtureContracts {
    func testExportedSwiftSourceDiscovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-source-inputs-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Fixture.swift")
        try Data("public let fixture = 1".utf8).write(to: file)
        let found = try BuildIO.sourceFiles(root: root, directory: directory)
        XCTAssertEqual(found.map(\.path), [file.standardizedFileURL.resolvingSymlinksInPath().path])
        let link = directory.appendingPathComponent("Link.swift")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try BuildIO.sourceFiles(root: root, directory: directory))
    }
}

extension FixtureContracts {
    /// An empty product and explicit Core-only selector name the same App.
    /// Neither selector may silently include a Worker.
    func testEmptySelectionIsExplicit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-selection-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture"], format: .xml, options: 0)
            .write(to: root.appendingPathComponent("Info.plist"))
        try Data(#"{"schemaVersion":1,"app":{"bundleIdentifier":"com.example.fixture","displayName":"Fixture"},"architectures":["arm64"],"minimumMacOS":"26.0","modules":[]}"#.utf8)
            .write(to: root.appendingPathComponent("app.json"))
        for selector in ["all", ":core"] {
            let core = try MGTBuildManifest.normalizedSelection(root: root, selection: selector)
            XCTAssertEqual(core["id"] as? String, "core-only")
            XCTAssertEqual(core["moduleIDs"] as? [String], [])
            XCTAssertEqual(core["swiftWorkerIDs"] as? [String], [])
            XCTAssertThrowsError(try MGTBuildManifest.normalizedSelection(root: root, selection: selector, swiftWorker: "unselected"))
        }
    }
}
