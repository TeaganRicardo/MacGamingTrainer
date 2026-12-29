import XCTest

extension FixtureContracts {
    func testWorkerHelloNumericIdentity() throws {
        for literal in ["6.0", "6e0", "6.5", "true", "false", "9223372036854775808", "18446744073709551615", "\"6\""] {
            let number = try JSONSerialization.jsonObject(with: Data(literal.utf8), options: [.fragmentsAllowed])
            XCTAssertNil(BuildVerify.integer(number), literal)
        }
        for value in [Int.min, 0, 1, 6, Int.max] {
            XCTAssertEqual(BuildVerify.integer(NSNumber(value: value)), value)
        }

        let root = try BuildVerify.temp("mgt-test-hello-")
        defer { try? FileManager.default.removeItem(at: root) }
        let worker = root.appendingPathComponent("worker")
        let reply = root.appendingPathComponent("reply.json")
        try """
        #!/bin/sh
        read -r request || exit 1
        /bin/cat "$1"
        if read -r extra; then exit 2; fi
        exit 0
        """.write(to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)
        func probe(_ frame: String) throws {
            try (frame + "\n").write(to: reply, atomically: true, encoding: .utf8)
            try BuildVerify.probeHello(executable: worker, manifest: reply, id: "fixture",
                                       hostProtocolVersion: 6, moduleProtocolVersion: 1,
                                       expected: ["id": "fixture", "protocolVersion": 1])
        }
        let valid = #"{"id":"hello","type":"result","ok":true,"gameID":"fixture","protocolVersion":6,"moduleProtocolVersion":1,"result":{"hostProtocolVersion":6,"game":{"id":"fixture","protocolVersion":1}}}"#
        try probe(valid)
        for key in [#""protocolVersion":6"#, #""moduleProtocolVersion":1"#, #""hostProtocolVersion":6"#, #""protocolVersion":1"#] {
            XCTAssertThrowsError(try probe(valid.replacingOccurrences(of: key, with: key + ".0")), key) {
                XCTAssertTrue(String(describing: $0).contains("mismatch"), "\($0)")
            }
        }
        let envelope = #"{"id":"hello","type":"mgt.file","file":"payload-00000000000000000000000000000000.json","bytes":4096.5}"#
        XCTAssertThrowsError(try probe(envelope)) {
            XCTAssertEqual(String(describing: $0), "Invalid payload size")
        }
    }

    func testToolCompletionAndTimeout() throws {
        let data = Data(repeating: 65, count: 256 * 1024)
        XCTAssertEqual(try BuildVerify.runTool(["/bin/cat"], input: data).0, data)
        XCTAssertThrowsError(try BuildVerify.runTool(["/bin/sh", "-c", "echo expected-message >&2; exit 3"])) {
            XCTAssertTrue(String(describing: $0).contains("expected-message"))
        }
        let home = try BuildVerify.temp("mgt-tool-timeout-")
        defer { try? FileManager.default.removeItem(at: home) }
        let sample = home.appendingPathComponent("large-output")
        try data.write(to: sample)
        let echo = ["/bin/cat", sample.path]
        XCTAssertEqual(try BuildIO.run(echo, capture: true), String(decoding: data, as: UTF8.self))
        XCTAssertEqual(try ReleaseArchiveProof.command(echo), data)
        // Closing stdout and exiting successfully are separate events.
        let fail = ["/bin/sh", "-c", "exec 1>&-; exit 7"]
        XCTAssertThrowsError(try BuildIO.run(fail, capture: true)) {
            XCTAssertTrue(String(describing: $0).contains("(7)"))
        }
        XCTAssertThrowsError(try ReleaseArchiveProof.command(fail)) {
            XCTAssertTrue(String(describing: $0).contains("(7)"))
        }
        // exec keeps the child's PID. An ignored TERM exercises forced termination and reaping.
        let shell = "trap '' TERM; echo $$ > pid; exec /bin/sleep 15"
        XCTAssertThrowsError(try BuildVerify.runTool(["/bin/sh", "-c", shell], timeout: 0.5, cwd: home)) {
            XCTAssertTrue(String(describing: $0).contains("Command timed out"))
        }
        let text = try String(contentsOf: home.appendingPathComponent("pid"), encoding: .utf8)
        let pid = try XCTUnwrap(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testArchiveExtractionIsolation() throws {
        let root = try BuildVerify.temp("mgt-archive-ownership-")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Test.app")
        let output = root.appendingPathComponent("shared")
        let archive = output.appendingPathComponent("Test.zip")
        for folder in [source, output] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let contents = Data("bundle".utf8), previous = Data("previous".utf8)
        try contents.write(to: source.appendingPathComponent("marker"))
        try previous.write(to: archive)
        var extraction: URL?
        func verify(_ app: URL) throws {
            extraction = app.deletingLastPathComponent()
            let directory = output.resolvingSymlinksInPath().path + "/"
            XCTAssertFalse(app.resolvingSymlinksInPath().path.hasPrefix(directory))
            XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("marker")), contents)
            XCTAssertEqual(try Data(contentsOf: archive), previous)
        }
        enum Rejection: Error { case fixture }
        XCTAssertThrowsError(try BuildVerify.archiveDirectory(source, to: archive) { app in
            try verify(app)
            throw Rejection.fixture
        }) { XCTAssertTrue($0 is Rejection) }
        XCTAssertEqual(try Data(contentsOf: archive), previous)
        let first = try XCTUnwrap(extraction)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        try BuildVerify.archiveDirectory(source, to: archive, verify: verify)
        let second = try XCTUnwrap(extraction)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertNotEqual(try Data(contentsOf: archive), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), ["Test.zip"])
    }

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
