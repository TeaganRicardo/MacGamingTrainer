import Foundation

enum PreferenceVersions {
    typealias Row = [String: Any]

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let input = try BackendFiles.json(Data(contentsOf: root.appendingPathComponent("versions.json")))
        precondition(HadesPreferences.versions == 1...10)
        let cases = input["cases"] as! [String: Row]
        var results = [String: Row]()
        for (name, document) in cases {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let file = directory.appendingPathComponent("preferences.json")
            let bytes = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
            try bytes.write(to: file)
            let store = VersionedDocumentStore(path: file, versions: HadesPreferences.versions)
            do { results[name] = ["features": try HadesPreferences.load(from: store)] }
            catch let error as WorkerFailure { results[name] = ["error": error.code] }
            if name == "future" {
                do { try HadesPreferences.save(HadesPreferences.defaults, to: store); fatalError("overwrote a future format") }
                catch let error as WorkerFailure { precondition(error.code == "preferences_unsupported_schema") }
            }
            let after = try Data(contentsOf: file)
            precondition(bytes == after, name)
        }

        let profiles = HadesPreferences.profiles(in: root.appendingPathComponent("profiles"))
        try FileManager.default.createDirectory(at: profiles.root, withIntermediateDirectories: false)
        let fixtures = input["profiles"] as! [String: Row]
        var bytes = [String: Data]()
        for (name, profile) in fixtures {
            let data = try JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys])
            bytes[name] = data
            try data.write(to: profiles.path(name))
        }
        let legacy = try profiles.load("Legacy")
        do { _ = try profiles.load("Future"); fatalError("loaded a future profile") }
        catch BackendStorageError.unsupportedVersion(11) {}
        for (name, original) in bytes {
            let now = try Data(contentsOf: profiles.path(name))
            precondition(now == original, name)
        }

        let current = legacy["features"] as! Row
        let resident = HadesPreferences.residentFeatures(current)
        let fields: Row = ["scene": "run", "status": "ready", "heroReady": true, "heroId": "fixture",
                           "features": resident, "activeFeatures": ["fullHealth": true], "dormantFeatures": ["forceRerolls": true]]
        let envelope = try JSONSerialization.data(withJSONObject: [
            "__mgtReceipt": ["id": "fixture", "method": "configure"], "result": fields,
        ])
        let observed = try HadesColdConnect.Observation(envelope, id: "fixture", read: .configure, pid: 42).sceneReply().payload
        let toggled = try HadesPreferences.edit(current, action: .setFeature, params: ["feature": "infiniteHealth", "value": false])
        var locked = HadesPreferences.defaults
        locked["moneyLock"] = 250
        let unlocked = try HadesPreferences.edit(locked, action: .setFeature, params: ["feature": "infiniteMoney", "value": true])
        let outcome: Row = ["preferences": results, "profileFeatures": current, "shortcuts": legacy["shortcuts"]!,
                            "resident": resident, "active": observed["activeFeatures"]!, "dormant": observed["dormantFeatures"]!,
                            "toggle": HadesPreferences.residentFeatures(toggled), "unlocked": unlocked]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: outcome))
    }
}
