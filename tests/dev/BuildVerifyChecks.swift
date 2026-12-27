// Compile with Tools/BuildSupport/*.swift except its main.swift.
// Only creates local fixture Apps and sends hello to fixture Workers.
import Foundation

enum BuildVerifyChecks {
    static var passed = 0
    static func expectFailure(_ label: String, _ body: () throws -> Void) throws {
        do { try body() } catch { passed += 1; print("PASS reject \(label)"); return }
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
        let args = ["--dist-dir", dist.path, "--archive", zip.path, "--require-python-free", "--require-lldb-free", "--verify-host-selection", "--probe-local-swift-workers"]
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
        let workerSource = root.appendingPathComponent("worker.swift")
        try #"""
        import Foundation
        let m = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String:Any]
        while let line = readLine() {
            let r = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String:Any]
            let game: [String:Any] = ["id":m["id"]!, "displayName":m["displayName"]!, "protocolVersion":m["protocolVersion"]!, "targetApplication":m["targetApplication"]!]
            let response: [String:Any] = ["id":r["id"]!, "type":"result", "gameID":m["id"]!, "protocolVersion":\#(MGTModuleManifestContract.hostProtocolVersion), "moduleProtocolVersion":m["protocolVersion"]!, "ok":true, "result":["hostProtocolVersion":\#(MGTModuleManifestContract.hostProtocolVersion),"game":game]]
            let data = try! JSONSerialization.data(withJSONObject: response,options:[.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
        }
        """#.write(to: workerSource, atomically: true, encoding: .utf8)
        let worker = root.appendingPathComponent("worker")
        _ = try BuildVerify.runTool(["xcrun", "swiftc", workerSource.path, "-o", worker.path])
        let arches = String(decoding: try BuildVerify.runTool(["xcrun", "lipo", "-archs", worker.path]).0, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
        let product: [String: Any] = ["schemaVersion": 1, "app": ["bundleIdentifier": "test.fixture", "displayName": "Fixture"],
                                      "architectures": arches, "minimumMacOS": "26.0", "modules": ["reference", "second"]]
        try writeJSON(product, root.appendingPathComponent("app.json"))
        for ids in [["reference", "second"], ["reference"]] {
            let selectionID = ids.count > 1 ? "all" : ids[0]
            let dist = root.appendingPathComponent(selectionID), app = dist.appendingPathComponent("Fixture.app")
            let c = app.appendingPathComponent("Contents"), r = c.appendingPathComponent("Resources")
            for path in [c.appendingPathComponent("MacOS"), c.appendingPathComponent("Helpers"), r] { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
            let host = c.appendingPathComponent("MacOS/Fixture")
            try FileManager.default.copyItem(at: worker, to: host)
            let info: [String:Any] = ["CFBundleIdentifier":"test.fixture", "CFBundleName":"Fixture", "CFBundleDisplayName":"Fixture", "CFBundleExecutable":"Fixture"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: c.appendingPathComponent("Info.plist"))
            try selectionID.write(to: r.appendingPathComponent("ACTIVE_GAME_ID"), atomically: true, encoding: .utf8)
            try writeJSON(ids, r.appendingPathComponent("GAME_MODULES.json"))
            var modules: [[String:Any]] = []
            for id in ids {
                let sourceDir = root.appendingPathComponent("Modules/\(id)")
                let metadata: [String:Any] = ["id":id,"displayName":id,"protocolVersion":1,"targetApplication":["processName":"none","bundleIdentifier":"none"]]
                try writeJSON(metadata, sourceDir.appendingPathComponent("module.json"))
                try writeJSON(metadata, r.appendingPathComponent("Modules/\(id)/module.json"))
                let moduleDir = r.appendingPathComponent("Modules/\(id)")
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sourceDir.path)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moduleDir.path)
                let helper = c.appendingPathComponent("Helpers/\(id)-worker")
                try FileManager.default.copyItem(at: worker, to: helper)
                var normalized = metadata
                normalized["hostProtocolVersion"] = MGTModuleManifestContract.hostProtocolVersion; normalized["manifestPath"] = "Modules/\(id)/module.json"; normalized["moduleDirectory"] = "Modules/\(id)"
                normalized["buildRequirements"] = ["entitlements": ""]
                normalized["app"] = ["bundleIdentifier": "test.game.\(id)"]
                modules.append(normalized)
            }
            let selection: [String:Any] = ["id":selectionID,"moduleIDs":ids,"swiftWorkerIDs":ids,"modules":modules,"app":["displayName":"Fixture","bundleIdentifier":"test.fixture","executable":"Fixture"],"frontend":["architectures":arches,"minimumMacOS":"26.0"]]
            let selectionPath = root.appendingPathComponent("\(selectionID).json"); try writeJSON(selection, selectionPath)
            // The unified and the single-game App must give one game's Worker the same identity.
            _ = try BuildSigning.run("sign-swift-workers", [selectionPath.path, c.path])
            let signed = try BuildVerify.runTool(["codesign","--display","--verbose=2",c.appendingPathComponent("Helpers/reference-worker").path]).1
            try BuildVerify.check(String(decoding: signed, as: UTF8.self).split(separator: "\n").contains("Identifier=test.game.reference.reference-worker"), "Worker identity depends on its App")
            _ = try BuildVerify.runTool(["codesign","--force","--sign","-","--timestamp=none",app.path])
            let previous = getenv("MGT_BUILD_ROOT").map { String(cString: $0) }; setenv("MGT_BUILD_ROOT",root.path,1)
            defer { if let previous { setenv("MGT_BUILD_ROOT",previous,1) } else { unsetenv("MGT_BUILD_ROOT") } }
            let zip = root.appendingPathComponent("\(selectionID).zip")
            let args = [selectionID,"--manifest",selectionPath.path,"--dist-dir",dist.path,"--archive",zip.path,"--require-python-free","--require-lldb-free","--probe-local-swift-workers"]
            _ = try BuildVerify.run("verify-module-build",args); passed += 1; print("PASS signed extracted \(selectionID), \(ids.count) Worker hello/EOF")
            let oldZip = try Data(contentsOf: zip)
            let extra = r.appendingPathComponent("extra.py"); try Data("print('bad')".utf8).write(to: extra)
            try expectFailure("extra Python payload") { _ = try BuildVerify.run("verify-module-build",args) }
            try BuildVerify.check(try Data(contentsOf: zip) == oldZip, "Failed validation replaced prior archive")
            try FileManager.default.removeItem(at: extra)
            let moduleManifest = r.appendingPathComponent("Modules/\(ids[0])/module.json")
            let original = try Data(contentsOf: moduleManifest)
            try Data("{}".utf8).write(to: moduleManifest)
            try expectFailure("changed resource") { try BuildVerify.verify(app:app,selection:selection,root:root,sdk:nil,python:true,lldb:true) }
            try original.write(to: moduleManifest)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:moduleManifest.path)
            try expectFailure("wrong module file mode") { try BuildVerify.verify(app:app,selection:selection,root:root,sdk:nil,python:true,lldb:true) }
            try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:moduleManifest.path)
            let helper = c.appendingPathComponent("Helpers/\(ids[0])-worker")
            _ = try BuildVerify.runTool(["codesign","--force","--sign","-","--identifier","test.fixture.\(ids[0])-worker","--timestamp=none",helper.path])
            try expectFailure("Worker signing identity taken from the App") { try BuildVerify.verify(app:app,selection:selection,root:root,sdk:nil,python:true,lldb:true) }
        }
        try checkCoreOnly(root: root, worker: worker, arches: arches)
        let shape = root.appendingPathComponent("bad-macho")
        try Data([0xca,0xfe,0xba,0xbe,0,0,0,1]).write(to:shape)
        try expectFailure("truncated Mach-O table") { _ = try BuildVerify.machoShape(shape) }
        print("PASS \(passed) archive acceptance cases")
    }
}
