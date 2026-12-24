import Foundation

struct Hades2SaveProvider: SaveProvider {
    /// The selected installation's text index supplies official location names.
    let locationName: (_ id: String, _ language: String) -> String?

    private static func profile(_ file: SaveFile) throws -> String? {
        let bytes = try file.data()
        guard bytes.count >= 8, bytes.starts(with: "SGB1".utf8) else { return nil }
        let length = Int(UInt32(littleEndian: bytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
        }))
        guard (1...64).contains(length), bytes.count >= 8 + length,
              let name = String(data: bytes[8..<(8 + length)], encoding: .utf8), name.hasPrefix("Profile"),
              name.count > 7, name.dropFirst(7).unicodeScalars.allSatisfy({
                  let kind = $0.properties.numericType
                  return kind == .decimal || kind == .digit
              }) else { return nil }
        return name
    }

    /// A recovery copy is active only if the validation marker is newer than the main save.
    /// Compare integer nanoseconds: converting to Date loses close writes.
    static func activeFile(_ files: [SaveFile]) -> SaveFile? {
        guard let active = files.first(where: { $0.key.relativePath == "activeProfile" }),
              let name = try? profile(active),
              let main = files.first(where: { $0.key.relativePath == name + ".sav" }) else { return nil }
        guard let temp = files.first(where: { $0.key.relativePath == name + "_Temp.sav" }),
              let marker = files.first(where: { $0.key.relativePath == name + ".v.sav" }) else { return main }
        guard let a = try? saveStat(marker.url)?.saveModificationTime, let b = try? saveStat(main.url)?.saveModificationTime else {
            return nil
        }
        return (a.tv_sec, a.tv_nsec) > (b.tv_sec, b.tv_nsec) ? temp : main
    }

    static func missingActiveSources(_ files: [SaveFile]) -> [SaveKey] {
        Dictionary(grouping: files, by: { $0.key.rootID }).values.compactMap { root in
            guard let marker = root.first(where: { $0.key.relativePath == "activeProfile" }),
                  let name = try? profile(marker) else { return nil }
            let key = SaveKey(rootID: marker.key.rootID, relativePath: name + ".sav")
            return root.contains(where: { $0.key == key }) ? nil : key
        }
    }

    static func defaultSource(_ files: [SaveFile]) -> SaveKey? {
        let candidates = Dictionary(grouping: files, by: { $0.key.rootID }).values.compactMap(activeFile)
        return candidates.count == 1 ? candidates[0].key : nil
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        guard let slot = Self.activeFile(files), let header = try? Hades2SaveHeader(slot.data()) else {
            return ["defaultName": NSNull(), "nameDetails": [String]()]
        }
        let time = createdAt.prefix(16).replacingOccurrences(of: "T", with: " ")
        func label(_ language: String) -> [String: Any] {
            let official = locationName(header.location, language)
            let fallback = header.mapName.isEmpty ? header.location : header.mapName
            let location = official.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            let en = language == "en"
            let night = BackendFiles.localizedText("hades2.worker.saveProvider.night.0", en ? "en" : "zh-CN", [String(describing: header.completedRuns)])
            let grasp = BackendFiles.localizedText("hades2.worker.saveProvider.grasp.0", en ? "en" : "zh-CN", [String(describing: header.grasp)])
            let fear = BackendFiles.localizedText("hades2.worker.saveProvider.fear.0", en ? "en" : "zh-CN", [String(describing: header.shrinePoints)])
            return ["name": "\(time) · \(night) · \(location)", "details": [night, location, grasp, fear]]
        }
        let primary = label("en")
        return ["defaultName": primary["name"]!, "nameDetails": primary["details"]!,
                "localizedPresentation": ["zh-CN": label("zh-CN"), "en": primary]]
    }
}
