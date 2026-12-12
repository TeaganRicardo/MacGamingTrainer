import Foundation

/// The manifest scopes the game paths. A Steam account must be numeric, and
/// only live slots, presets and options belong to a backup or restore.
struct DeadCellsSaveProvider: SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) -> [SaveKey] {
        declared.compactMap { file in
            let key = file.key
            if key.rootID == "steam" {
                let account = key.relativePath.prefix { $0 != "/" }
                guard account.wholeMatch(of: #/[0-9]+/#) != nil else { return nil }
            }
            let name = file.url.lastPathComponent
            guard name.wholeMatch(of: #/user_[0-9]+\.dat|customGameData_[0-9]+(?:_customPreset_[0-9]+)?\.json|dc_options\.json/#) != nil else {
                return nil
            }
            return key
        }
    }
}
