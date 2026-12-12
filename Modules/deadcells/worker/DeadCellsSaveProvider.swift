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
}
