import Foundation

/// The manifest scopes the game paths. A Steam account must be numeric, and
/// only live slots, presets and options belong to a backup or restore.
struct DeadCellsSaveProvider: SaveProvider {
    enum Kind { case slot, options, custom }

    static func kind(_ key: SaveKey) -> Kind? {
        if key.rootID == "steam" {
            let account = key.relativePath.prefix { $0 != "/" }
            guard account.wholeMatch(of: #/[0-9]+/#) != nil else { return nil }
        }
        guard let name = key.relativePath.split(separator: "/").last else { return nil }
        if name == "dc_options.json" { return .options }
        if name.wholeMatch(of: #/user_[0-9]+\.dat/#) != nil { return .slot }
        if name.wholeMatch(of: #/customGameData_[0-9]+(?:_customPreset_[0-9]+)?\.json/#) != nil { return .custom }
        return nil
    }

    func resolve(roots: [String: URL], declared: [SaveFile]) -> [SaveKey] {
        declared.map(\.key).filter { Self.kind($0) != nil }
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        let relevant = files.map(\.key).filter { Self.kind($0) != nil }
        guard !relevant.isEmpty else { return nil }
        let slots = Set(relevant.compactMap { key -> Int? in
            guard Self.kind(key) == .slot, let name = key.relativePath.split(separator: "/").last,
                  let match = name.wholeMatch(of: #/user_([0-9]+)\.dat/#) else { return nil }
            return Int(match.1)
        }).sorted()
        let hasOptions = relevant.contains { Self.kind($0) == .options }
        let customCount = relevant.filter { Self.kind($0) == .custom }.count
        let timestamp = createdAt.prefix(16).replacingOccurrences(of: "T", with: " ")
        func label(_ language: String) -> [String: Any] {
            var details: [String] = []
            for slot in slots.prefix(4) {
                details.append(BackendFiles.localizedText(
                    "deadcells.worker.saveProvider.slot", language, [String(slot)]
                ))
            }
            if hasOptions && details.count < 4 {
                details.append(BackendFiles.localizedText("deadcells.worker.saveProvider.options", language))
            }
            if customCount > 0 && details.count < 4 {
                details.append(BackendFiles.localizedText(
                    customCount == 1 ? "deadcells.worker.saveProvider.customOne" : "deadcells.worker.saveProvider.customMany",
                    language, [String(customCount)]
                ))
            }
            let summary: String
            if slots.count == 1 && !hasOptions && customCount == 0 {
                summary = details[0]
            } else {
                summary = BackendFiles.localizedText(
                    relevant.count == 1 ? "deadcells.worker.saveProvider.fileOne" : "deadcells.worker.saveProvider.fileMany",
                    language, [String(relevant.count)]
                )
            }
            return ["name": "\(timestamp) · \(summary)", "details": details]
        }
        let primary = label("en")
        return [
            "defaultName": primary["name"]!,
            "nameDetails": primary["details"]!,
            "localizedPresentation": ["en": primary, "zh-CN": label("zh-CN")],
        ]
    }
}
