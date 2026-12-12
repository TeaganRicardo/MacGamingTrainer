import CryptoKit
import Darwin
import Foundation

/// One selected installation, shared by the serialized resident and offline Save requests.
/// Reconnecting retires the observation, not the game's text. Only retain a parsed index
/// across that boundary after checking the bytes of *all* its inputs, including names.
final class Hades2InstalledText {
    private let game: URL
    private var cache: [String: Entry] = [:]

    init(game: URL) { self.game = game }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int
        let changed: Int

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec &* 1_000_000_000 &+ info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec &* 1_000_000_000 &+ info.st_ctimespec.tv_nsec
        }
    }

    private struct Entry {
        let index: Hades2TextIndex
        let hashes: [String: SHA256.Digest]
        let unreadable: [String]
        var watches: [String: Stamp?]?

        var current: Bool {
            guard let watches else { return false }
            return watches.allSatisfy { Stamp($0.key) == $0.value }
                && unreadable.allSatisfy { FileManager.default.contents(atPath: $0) == nil }
        }
    }

    func revalidate() {
        for language in cache.keys { cache[language]?.watches = nil }
    }

    func locationName(_ id: String, _ language: String) -> String? {
        index(language: language).displayNames[id]
    }

    func index(language: String) -> Hades2TextIndex {
        if let entry = cache[language], entry.current { return entry.index }
        let previous = cache.removeValue(forKey: language)
        let files = FileManager.default
        let base = game.path
        guard files.fileExists(atPath: base) else { return Hades2TextIndex(language: language) }

        let resources = base + "/Contents/Resources/"
        let roots = ["Content/Game/Text", "Game/Text", "Content/Text"].map { resources + $0 }
        let gardens = ["Content/Scripts/GardenData.lua", "Scripts/GardenData.lua"].map { resources + $0 }
        let garden = gardens.first { path in
            var directory = ObjCBool(false)
            return files.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
        }
        let approved = Set(["HelpText", "TraitText", "ScreenText", "MiscText"].flatMap {
            ["\($0).sjson", "\($0).\(language).sjson"]
        })
        var candidates = Set<String>()
        var descriptions = Set<String>()
        let existing = roots.filter { files.fileExists(atPath: $0) }
        let suffix = ".\(language).sjson"
        func collect(_ root: String, inLanguage: Bool) {
            guard let children = try? files.contentsOfDirectory(atPath: root) else { return }
            for name in children {
                if name.hasSuffix(".sjson") {
                    guard inLanguage || name.hasSuffix(suffix) else { continue }
                    let path = root + "/" + name
                    candidates.insert(path)
                    if approved.contains(name) { descriptions.insert(path) }
                } else {
                    let path = root + "/" + name
                    var info = stat()
                    if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                        collect(path, inLanguage: inLanguage || name == language)
                    }
                }
            }
        }
        for root in existing.isEmpty ? [base] : existing {
            collect(root, inLanguage: root.split(separator: "/").contains(Substring(language)))
        }

        let watched = [base] + roots + roots.map { $0 + "/" + language } + gardens + descriptions
        var watches = Dictionary(uniqueKeysWithValues: watched.map { ($0, Stamp($0)) })
        if let garden { candidates.insert(garden) }
        var sources = [(String, Data)]()
        var unreadable = [String]()
        var hashes: [String: SHA256.Digest] = [:]
        var seeds: Data?
        // Path components, not a flat path string, determine which duplicate Id wins.
        let ordered = candidates.map { $0.split(separator: "/") }.sorted { $0.lexicographicallyPrecedes($1) }
        for components in ordered {
            let path = "/" + components.joined(separator: "/")
            guard let raw = files.contents(atPath: path) else {
                unreadable.append(path)
                watches.updateValue(Stamp(path), forKey: path)
                continue
            }
            hashes[path] = SHA256.hash(data: raw)
            if path == garden { seeds = raw } else { sources.append((path, raw)) }
        }
        let index: Hades2TextIndex
        if let previous, previous.hashes == hashes {
            index = previous.index
        } else {
            index = Hades2TextIndex(language: language, sources: sources, approved: descriptions, garden: seeds)
        }
        if !index.displayNames.isEmpty || !index.descriptions.isEmpty || !unreadable.isEmpty {
            cache[language] = Entry(index: index, hashes: hashes, unreadable: unreadable, watches: watches)
        }
        return index
    }
}
