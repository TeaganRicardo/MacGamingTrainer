// Compile with Tools/BuildSupport/*.swift except its main.swift.
// Only creates local fixture Apps and sends hello to fixture Workers.
import Foundation

enum BuildVerifyChecks {
    static var passed = 0
    static func expectFailure(_ label: String, matching expected: String? = nil, _ body: () throws -> Void) throws {
        do { try body() } catch {
            if let expected, !String(describing: error).contains(expected) { throw error }
            passed += 1; print("PASS reject \(label)"); return
        }
        throw BuildVerify.Failure(description: "Accepted invalid \(label)")
    }
    static func writeJSON(_ value: Any, _ path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
    }
    static func checkCoreOnly(root: URL, worker: URL, arches: [String]) throws {
        let fm = FileManager.default
        let source = root.appendingPathComponent("core-only-source")
        // A configured, absent game is intentional: an explicit empty
        // selection must not discover or load any game's declarations.
        let info: [String: Any] = ["schemaVersion": 1, "app": ["bundleIdentifier": "test.core.fixture", "displayName": "Core Fixture"], "architectures": arches, "minimumMacOS": "26.0", "modules": ["unselected"]]
        try writeJSON(info, source.appendingPathComponent("app.json"))
        try fm.createDirectory(at: source.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
        try Data().write(to: source.appendingPathComponent("Sources/App.swift"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture"], format: .xml, options: 0).write(to: source.appendingPathComponent("Info.plist"))
        let selection = try MGTBuildManifest.normalizedSelection(root: source, selection: ":core")
        let plan = root.appendingPathComponent("core-only-plan.json")
        try writeJSON(selection, plan)
        let dist = root.appendingPathComponent("core-only-dist")
        let app = dist.appendingPathComponent("Core Fixture.app"), c = app.appendingPathComponent("Contents"), r = c.appendingPathComponent("Resources")
        let modules = r.appendingPathComponent("Modules"), helpers = c.appendingPathComponent("Helpers")
        for path in [c.appendingPathComponent("MacOS"), modules, helpers] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
        try fm.copyItem(at: worker, to: c.appendingPathComponent("MacOS/Fixture"))
        let plist = ["CFBundleIdentifier": "test.core.fixture", "CFBundleName": "Core Fixture", "CFBundleDisplayName": "Core Fixture", "CFBundleExecutable": "Fixture"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: c.appendingPathComponent("Info.plist"))
        try "core-only".write(to: r.appendingPathComponent("ACTIVE_GAME_ID"), atomically: true, encoding: .utf8)
        try writeJSON([String](), r.appendingPathComponent("GAME_MODULES.json"))
        _ = try BuildVerify.runTool(["codesign", "--force", "--sign", "-", "--timestamp=none", app.path])
        let previous = getenv("MGT_BUILD_ROOT").map { String(cString: $0) }; setenv("MGT_BUILD_ROOT", source.path, 1)
        defer { if let previous { setenv("MGT_BUILD_ROOT", previous, 1) } else { unsetenv("MGT_BUILD_ROOT") } }
        let zip = root.appendingPathComponent("core-only.zip")
        let args = ["--dist-dir", dist.path, "--archive", zip.path, "--require-python-free", "--require-lldb-free", "--verify-host-selection"]
        for selectionArgs in [["core-only"], [":core"], ["core-only", "--manifest", plan.path], [":core", "--manifest", plan.path]] {
            _ = try BuildVerify.run("verify-module-build", selectionArgs + args)
            passed += 1; print("PASS signed extracted core-only: \(selectionArgs)")
        }
        try expectFailure("bundled all cannot accept a Core-only plan") {
            _ = try BuildVerify.run("verify-module-build", ["all", "--manifest", plan.path] + args)
        }
        var emptyProduct = info
        emptyProduct["modules"] = [String]()
        try writeJSON(emptyProduct, source.appendingPathComponent("app.json"))
        for selectionArgs in [["all"], ["all", "--manifest", plan.path]] {
            _ = try BuildVerify.run("verify-module-build", selectionArgs + args)
            passed += 1; print("PASS signed extracted empty product: \(selectionArgs)")
        }
        let oldZip = try Data(contentsOf: zip)
        let invalidPlan = root.appendingPathComponent("core-only-invalid.json")
        var invalid = selection; invalid.removeValue(forKey: "moduleIDs")
        try writeJSON(invalid, invalidPlan)
        try expectFailure("core-only manifest omits module inventory") {
            _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
        }
        invalid = selection; invalid["swiftWorkerIDs"] = ["unselected"]
        try writeJSON(invalid, invalidPlan)
        try expectFailure("core-only manifest declares Worker") {
            _ = try BuildVerify.run("verify-module-build", [":core", "--manifest", invalidPlan.path] + args)
        }
        for retired in [[String](), ["unselected"]] {
            invalid = selection; invalid["pythonModuleIDs"] = retired
            try writeJSON(invalid, invalidPlan)
            try expectFailure("core-only manifest uses the retired module inventory") {
                _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
            }
        }
        invalid = selection
        var requirements = try BuildVerify.dictionary(selection["buildRequirements"])
        for malformed in [0, NSNull()] as [Any] {
            requirements["processTimeWarp"] = malformed; invalid["buildRequirements"] = requirements
            try writeJSON(invalid, invalidPlan)
            try expectFailure("core-only manifest has nonboolean build requirement") {
                _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
            }
        }
        invalid = selection
        var frontend = try BuildVerify.dictionary(selection["frontend"])
        var swift = try BuildVerify.dictionary(frontend["swift"])
        var layout = swift["modules"] as! [[String: Any]]
        layout.append(["role": "game", "name": "Unselected"])
        swift["modules"] = layout; frontend["swift"] = swift; invalid["frontend"] = frontend
        try writeJSON(invalid, invalidPlan)
        try expectFailure("core-only manifest declares game frontend") {
            _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
        }
        invalid = selection; frontend = try BuildVerify.dictionary(selection["frontend"])
        frontend["architectures"] = arches.count == 1 ? [arches[0] == "arm64" ? "x86_64" : "arm64"] : Array(arches.prefix(1))
        invalid["frontend"] = frontend
        try writeJSON(invalid, invalidPlan)
        try expectFailure("core-only Host architecture set differs from manifest") {
            _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
        }
        invalid = selection; invalid["id"] = "all"
        try writeJSON(invalid, invalidPlan)
        try expectFailure("core-only manifest mismatched identity") {
            _ = try BuildVerify.run("verify-module-build", ["core-only", "--manifest", invalidPlan.path] + args)
        }
        try expectFailure("core-only Worker assertion") {
            _ = try BuildVerify.run("verify-module-build", ["core-only", "--swift-worker", "unselected"] + args)
        }
        let rogue = modules.appendingPathComponent("unselected")
        try fm.createDirectory(at: rogue, withIntermediateDirectories: false)
        try writeJSON(["id": "unselected"], rogue.appendingPathComponent("module.json"))
        _ = try BuildVerify.runTool(["codesign", "--force", "--sign", "-", "--timestamp=none", app.path])
        try expectFailure("core-only extra module directory") { _ = try BuildVerify.run("verify-module-build", ["core-only"] + args) }
        try fm.removeItem(at: rogue)
        let extraEntitlements = root.appendingPathComponent("core-only-extra-entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.app-sandbox": true], format: .xml, options: 0).write(to: extraEntitlements)
        _ = try BuildVerify.runTool(["codesign", "--force", "--sign", "-", "--entitlements", extraEntitlements.path, "--timestamp=none", app.path])
        _ = try BuildVerify.runTool(["codesign", "--verify", "--deep", "--strict", app.path])
        try expectFailure("validly signed core-only Host has an unexpected entitlement") {
            _ = try BuildVerify.run("verify-module-build", ["core-only"] + args)
        }
        try BuildVerify.check(try Data(contentsOf: zip) == oldZip, "Rejected core-only manifest or artifact replaced prior archive")
    }
    /// Exercise the real publication filesystem transaction, including the
    /// final verifier failing after the staged directory has been installed.
    static func checkPackPublication(root: URL, checkout: URL) throws {
        let source = checkout.appendingPathComponent("ContractFixtures/reference_module")
        let declaration = source.appendingPathComponent("module.json")
        let raw = try MGTBuildManifest.json(declaration)
        let fm = FileManager.default
        let prior = root.appendingPathComponent("prior-reference.pack")
        let workerPath = "worker/reference_fixture-worker"
        let worker = prior.appendingPathComponent(workerPath)
        try fm.createDirectory(at: worker.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("#!/bin/sh\nexit 0\n".utf8)
        try original.write(to: worker)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)
        for value in try MGTModuleManifestContract.array(raw["appResources"], "appResources") {
            let resource = try MGTModuleManifestContract.object(value, "appResource")
            let from = source.appendingPathComponent(try MGTModuleManifestContract.string(resource["source"], "source"))
            let to = prior.appendingPathComponent(try MGTModuleManifestContract.string(resource["destination"], "destination"))
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
        }
        _ = try BuildPackManifest.emit(manifestURL: declaration, packDirectory: prior,
                                       workerRelativePath: workerPath, architectures: [])
        let manifest = try Data(contentsOf: prior.appendingPathComponent(GamePackManifest.fileName))
        let temporary = root.appendingPathComponent("publication-staging")
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        let staged = temporary.appendingPathComponent("pack")
        try fm.copyItem(at: prior, to: staged)
        let tampered = Data("invalid replacement".utf8)
        try tampered.write(to: staged.appendingPathComponent(workerPath))
        do {
            _ = try BuildPackBuilder.installPackDirectory(from: staged, to: prior, tempRoot: temporary, id: "reference_fixture")
            throw BuildVerify.Failure(description: "Published a damaged pack")
        } catch GamePackValidationError.fileSizeMismatch(let path, _, _) {
            try BuildVerify.check(path == workerPath, "Final validation rejected the wrong file.")
        }
        try BuildVerify.check(try Data(contentsOf: prior.appendingPathComponent(GamePackManifest.fileName)) == manifest,
                              "Final validation failure changed the previous pack manifest.")
        try BuildVerify.check(try Data(contentsOf: worker) == original, "Final validation failure changed the previous worker bytes.")
        try BuildVerify.check(try Data(contentsOf: staged.appendingPathComponent(workerPath)) == tampered,
                              "Rejected staged pack was lost instead of being rolled back.")
        try BuildVerify.check(!fm.fileExists(atPath: root.appendingPathComponent(temporary.lastPathComponent + "-previous-pack").path),
                              "Successful rollback left the only old package in temporary staging.")
        _ = try GamePackValidator.validatePack(at: prior)
        print("PASS invalid installed pack restores the previous verified pack")
    }

    /// The old bundled-App fixture is replaced by an actual standalone Pack.
    /// Re-sealing altered bytes proves the verifier checks source and signing,
    /// not merely the (self-consistent) hash inventory.
    static func checkSignedPack(root: URL, checkout: URL, executable: URL, arches: [String]) throws {
        let fm = FileManager.default
        let source = checkout.appendingPathComponent("ContractFixtures/reference_module")
        let declaration = source.appendingPathComponent("module.json")
        let raw = try MGTBuildManifest.json(declaration)
        let pack = root.appendingPathComponent("reference.pack")
        let workerPath = "worker/reference_fixture-worker"
        let worker = pack.appendingPathComponent(workerPath)
        try fm.createDirectory(at: worker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: executable, to: worker)
        for value in try MGTModuleManifestContract.array(raw["appResources"], "appResources") {
            let resource = try MGTModuleManifestContract.object(value, "appResource")
            let original = source.appendingPathComponent(try MGTModuleManifestContract.string(resource["source"], "source"))
            let destination = pack.appendingPathComponent(try MGTModuleManifestContract.string(resource["destination"], "destination"))
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: original, to: destination)
        }
        let sdk = String(decoding: try BuildVerify.runTool(["xcrun", "--sdk", "macosx", "--show-sdk-version"]).0, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = try BuildSigning.workerIdentifier(rawManifest: raw, id: "reference_fixture")
        func sign(_ identity: String, entitlements: URL? = nil) throws {
            var args = ["codesign", "--force", "--sign", "-", "--timestamp=none", "--identifier", identity]
            if let entitlements { args += ["--entitlements", entitlements.path] }
            _ = try BuildVerify.runTool(args + [worker.path])
        }
        func seal() throws {
            _ = try BuildPackManifest.emit(manifestURL: declaration, packDirectory: pack,
                                           workerRelativePath: workerPath, architectures: arches)
        }
        let zip = root.appendingPathComponent("reference.zip")
        let arguments = [pack.path, "--module-dir", source.path, "--archive", zip.path, "--linked-sdk", sdk]
        try sign(identifier); try seal()
        try BuildPackArtifact.verify(arguments)
        let prior = try Data(contentsOf: zip)

        try sign("test.fixture.wrong-worker"); try seal()
        try expectFailure("Pack Worker signing identity", matching: "Worker signature identity mismatch") { try BuildPackArtifact.verify(arguments) }
        let entitlements = root.appendingPathComponent("worker-extra-entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.app-sandbox": true], format: .xml, options: 0).write(to: entitlements)
        try sign(identifier, entitlements: entitlements); try seal()
        try expectFailure("Pack Worker unrequested entitlements", matching: "Worker entitlement mismatch") { try BuildPackArtifact.verify(arguments) }
        try sign(identifier)
        let resource = pack.appendingPathComponent("reference_fixture.en.json")
        try (Data(contentsOf: resource) + Data([10])).write(to: resource); try seal()
        try expectFailure("Pack declared source bytes changed", matching: "Packaged file differs from source") { try BuildPackArtifact.verify(arguments) }
        try Data(contentsOf: source.appendingPathComponent("resources/Localization/reference_fixture.en.json")).write(to: resource)
        try seal()
        try BuildPackArtifact.verify([pack.path, "--module-dir", source.path, "--linked-sdk", sdk])
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: worker.path)
        try expectFailure("Pack Worker not executable") { try seal(); try BuildPackArtifact.verify(arguments) }
        try BuildVerify.check(try Data(contentsOf: zip) == prior, "Rejected Pack replaced prior archive")
    }

    static func run() throws {
        try BuildVerify.check(try BuildVerify.entitlements(Data(" \n\t".utf8)) == NSDictionary(), "Blank codesign output is not empty entitlements")
        passed += 1; print("PASS blank codesign entitlement output")
        let linkageFile = URL(fileURLWithPath: "/tmp/Fixture")
        func linkage(_ tail: String) throws {
            try BuildVerify.verifyLinkageOutput(linkageFile.path + ":\n" + tail,
                                                file: linkageFile, shape: (false, 1), python: true, lldb: true)
        }
        try linkage("\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)")
        passed += 1; print("PASS linkage without final newline")
        try expectFailure("final Python dependency without newline") {
            try linkage("\t/usr/lib/libpython3.13.dylib (compatibility version 1.0.0, current version 1.0.0)")
        }
        try expectFailure("final LLDB dependency without newline") {
            try linkage("\t/usr/lib/liblldb.dylib (compatibility version 1.0.0, current version 1.0.0)")
        }
        try expectFailure("malformed final linkage without newline") { try linkage("not a dependency") }

        let root = try BuildVerify.temp("mgt-verify-checks-"); defer { try? FileManager.default.removeItem(at: root) }
        let binarySource = root.appendingPathComponent("fixture.swift")
        try "print(\"Fixture\")".write(to: binarySource, atomically: true, encoding: .utf8)
        let worker = root.appendingPathComponent("fixture")
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        _ = try BuildVerify.runTool(["xcrun", "swiftc", "-target", "\(arch)-apple-macosx26.0", binarySource.path, "-o", worker.path])
        let arches = [arch]
        let checkout = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_XCTEST_REPOSITORY_ROOT"] ?? BuildIO.root.path)
        try checkSignedPack(root: root, checkout: checkout, executable: worker, arches: arches)
        try checkCoreOnly(root: root, worker: worker, arches: arches)
        let shape = root.appendingPathComponent("bad-macho")
        try Data([0xca,0xfe,0xba,0xbe,0,0,0,1]).write(to:shape)
        try expectFailure("truncated Mach-O table") { _ = try BuildVerify.machoShape(shape) }
        print("PASS \(passed) archive acceptance cases")
    }
}
