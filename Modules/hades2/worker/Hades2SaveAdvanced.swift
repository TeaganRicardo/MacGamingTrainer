import Foundation

/// The Lua path describes a logical owner; the suffix identifies the original
/// occurrence on that owner's ordered table, never the filtered page index.
struct Hades2SaveAdvanced {
    let zh: Bool
    static let rootID = #"save-container:["main"]:2"#

    static var invalid: WorkerFailure {
        WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
    }

    // Fixed fields and individual names use ranges in the original header.
    // Format changes own the conditional cosmetics slot, not a Lua key.
    struct HeaderEdit {
        let range: Range<Int>
        let notableKey: Int?
        let bytes: Data
        let after: Any
        let unchanged: Bool

        init(row: SaveObject, header: Hades2SaveHeader, operation: String, input: Any?) throws {
            let name = row["rawId"] as! String
            let before = row["displayValue"]!
            // Only the ordered notable names have numeric header keys.
            notableKey = Int(name)
            if let notableKey {
                range = header.notableRange(notableKey - 1)
                if operation == "unset" {
                    bytes = Data()
                    after = NSNull()
                    unchanged = false
                    return
                }
            } else {
                range = header.scalarRanges[name]!
            }
            (bytes, after, unchanged) = try Self.encode(name, before: before, width: range.count, input: input)
        }

        // A full replacement and an individual edit must use identical wire
        // widths, UTF-8 limits and unsigned timestamp rules.
        static func encode(_ name: String, before: Any, width: Int, input: Any?) throws -> (Data, Any, Bool) {
            let failure = SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation",
                                      "Invalid Save header value for " + name)
            let bytes: Data
            if let original = before as? Double {
                guard let input, case .number(let value) = (try? Key(component: input))?.lookup,
                      let n = UInt32(exactly: value), n <= UInt32.max >> ((4 - width) * 8)
                else { throw failure }
                if name == "game_version", !Hades2SaveHeader.versions.contains(UInt16(n)) { throw failure }
                bytes = withUnsafeBytes(of: n.littleEndian) { Data($0.prefix(width)) }
                // Negative zero is a distinct Lua intent even though SGB1
                // encodes the same unsigned zero and Detail reads back zero.
                return (bytes, scalar(.number(bits: value.bitPattern)).wire, value.bitPattern == original.bitPattern)
            } else {
                var text = try headerText(input, failure: failure)
                if name == "timestamp" {
                    // Python limits decimal conversion, including leading zeroes.
                    guard text.utf8.count <= 4_300, text.utf8.allSatisfy({ (48...57).contains($0) }),
                          let value = UInt64(text) else { throw failure }
                    bytes = withUnsafeBytes(of: value.littleEndian) { Data($0) }
                    text = String(value)
                } else {
                    guard text.utf8.count <= Hades2SaveHeader.maxTextBytes else { throw failure }
                    var encoded = withUnsafeBytes(of: UInt32(text.utf8.count).littleEndian) { Data($0) }
                    encoded.append(contentsOf: text.utf8)
                    bytes = encoded
                }
                return (bytes, text, text.utf8.elementsEqual((before as! String).utf8))
            }
        }
    }

    private static func headerText(_ input: Any?, failure: SaveFailure) throws -> String {
        guard let text = String(data: try stringBytes(input, failure: failure), encoding: .utf8) else { throw failure }
        return text
    }

    static func stringBytes(_ input: Any?, failure: Error) throws -> Data {
        let tag = input as? SaveObject
        guard let text = (tag?["value"] ?? input) as? String,
              tag == nil || tag?["luaType"] as? String == "string" else { throw failure }
        if let encoding = tag?["encoding"], !(encoding is NSNull) {
            // Foundation accepts excess padding on some platforms. Require
            // complete quartets and at most two trailing '=' like Python's
            // validate=True; unused bits need not be canonical.
            let padding = text.hasSuffix("==") ? 2 : text.hasSuffix("=") ? 1 : 0
            guard encoding as? String == "base64", text.utf8.count.isMultiple(of: 4),
                  !text.utf8.dropLast(padding).contains(61), let data = Data(base64Encoded: text) else { throw failure }
            return data
        }
        return Data(text.utf8)
    }

    typealias Names = (en: String, cn: String)

    func notableRow(_ index: Int, in header: Hades2SaveHeader) -> SaveObject {
        var row = physical([.text("header"), .text("notable_lua_data")], index, .integer(NSNumber(value: index + 1)),
                           .string(Data(header.notable[index].utf8)), false, container: true)
        row["englishName"] = Self.notable.en
        row["name"] = zh ? Self.notable.cn : Self.notable.en
        row["editable"] = true
        row["mutationKinds"] = ["set", "unset"]
        row["readOnlyReason"] = nil
        return row
    }

    func browse(_ document: Hades2SaveDocument, path: [Any], search: String, offset: Int, limit: Int) throws
            -> (items: [SaveObject], total: Int) {
        let marker = path.first as? SaveObject
        let namespace = marker?["saveContainer"]
        let container = namespace != nil
        var prefix = [Key]()
        var total = 0, items = [SaveObject]()
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
        func matches(_ text: String) -> Bool {
            text.folding(options: .caseInsensitive, locale: nil).utf8.contains(needle.utf8)
        }
        func include(_ index: Int, _ key: Key, _ value: @autoclosure () -> LuaValue, ambiguous: Bool = false,
                     labels: Names? = nil, count: Int? = nil, root: Bool = false) {
            if !needle.isEmpty {
                let raw = key.display
                guard matches(raw) || (labels.map { matches($0.en) || (zh && matches($0.cn)) } ?? false) else { return }
            }
            defer { total += 1 }
            guard total >= offset, items.count < limit else { return }
            var row = physical(prefix, index, key, value(), ambiguous, container: container || root)
            if container, prefix.first == .text("payload"), !ambiguous {
                row["editable"] = true
                row["mutationKinds"] = Self.operations(value())
                row["readOnlyReason"] = nil
            } else if (root && (key == .text("payload") || key == .text("header"))) ||
                      (container && prefix == [.text("header")] &&
                       (document.header.scalarRanges[key.display] != nil || key == .text("notable_lua_data"))) {
                row["editable"] = true
                row["mutationKinds"] = key == .text("payload") || key == .text("notable_lua_data")
                    ? ["set", "addMembership", "removeMembership"] : ["set"]
                row["readOnlyReason"] = nil
            }
            if let labels {
                row["englishName"] = labels.en
                row["name"] = zh ? labels.cn : labels.en
            }
            if let count { row["childCount"] = count }
            if root && key == .text("main") {
                // Main edits plan scalar leaves only; structural changes
                // remain separate, explicitly addressed member actions.
                row["childCount"] = nil
                row["editable"] = true
                row["mutationKinds"] = ["set", "addMembership", "removeMembership"]
                row["readOnlyReason"] = nil
            }
            items.append(row)
        }

        var owner = document.values[0]
        var components = path[...]
        if let namespace {
            guard let name = namespace as? String, marker?.count == 1 else { throw Self.invalid }
            prefix = [.text(name)]
            components = path.dropFirst()
            switch name {
            case "header":
                let fields = Self.headerFields(document.header)
                if components.isEmpty {
                    for (i, field) in fields.enumerated() {
                        include(i, .text(field.key), field.value, labels: field.names,
                                count: field.key == "notable_lua_data" ? document.header.notable.count : nil)
                    }
                } else {
                    guard components.count == 1, let component = components.first,
                          try Key(component: component) == .text("notable_lua_data") else { throw Self.invalid }
                    let all = needle.isEmpty || matches(Self.notable.en) || (zh && matches(Self.notable.cn))
                    for i in document.header.notable.indices where all || matches(String(i + 1)) {
                        if total >= offset, items.count < limit { items.append(notableRow(i, in: document.header)) }
                        total += 1
                    }
                }
                return (items, total)
            case "payload":
                guard let component = components.first else {
                    for i in document.values.indices.dropFirst() {
                        include(i - 1, .integer(NSNumber(value: i)), document.values[i])
                    }
                    return (items, total)
                }
                let key = try Key(component: component)
                guard case .number(let n) = key.lookup, let i = Int(exactly: n),
                      i > 0, i < document.values.count else { throw Self.invalid }
                prefix.append(key)
                owner = document.values[i]
                components = components.dropFirst()
            default: throw Self.invalid
            }
        }
        for component in components {
            let key = try Key(component: component)
            guard let next = try Self.child(key, of: owner) else { throw Self.invalid }
            prefix.append(key)
            owner = next
        }
        guard case .table(_, let entries) = owner else { throw Self.invalid }
        let duplicates = Self.duplicateKeys(entries)
        for (i, entry) in entries.enumerated() {
            let key = Key(entry.key)
            include(i, key, entry.value, ambiguous: duplicates.contains(key))
        }
        if path.isEmpty {
            include(0, .text("header"), .table(array: 0, entries: []),
                    labels: (BackendFiles.localizedText("hades2.worker.saveAdvanced.save.container.header", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.save.container.header", "zh-CN")), count: Self.headerFields(document.header).count, root: true)
            include(1, .text("payload"), .table(array: 0, entries: []),
                    labels: (BackendFiles.localizedText("hades2.worker.saveAdvanced.extra.lua.payloads", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.extra.lua.payloads", "zh-CN")), count: document.values.count - 1, root: true)
            include(2, .text("main"), owner, labels: (BackendFiles.localizedText("hades2.worker.saveAdvanced.main.lua.root.structure", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.main.lua.root.structure", "zh-CN")), root: true)
        }
        return (items, total)
    }

    // Header and extra payloads are namespaces, never keys under the main Lua root.
    // Keep the same ordered field list (including optional cosmetics) as Query.
    static func containerView(_ document: Hades2SaveDocument) -> LuaValue {
        func string(_ text: String) -> LuaValue { .string(Data(text.utf8)) }
        func vector(_ values: [LuaValue]) -> LuaValue {
            .table(array: values.count, entries: values.enumerated().map {
                (.number(bits: Double($0.offset + 1).bitPattern), $0.element)
            })
        }
        let fields = headerFields(document.header).map { field -> LuaValue.Entry in
            let value = field.key == "notable_lua_data" ? vector(document.header.notable.map(string)) : field.value
            return (string(field.key), value)
        }
        return .table(array: 0, entries: [
            (string("header"), .table(array: 0, entries: fields)),
            (string("payload"), vector(Array(document.values.dropFirst()))),
            (string("main"), document.values[0]),
        ])
    }

    static func duplicateKeys(_ entries: [LuaValue.Entry]) -> Set<Key> {
        var seen = Set<Key>(), duplicates = Set<Key>()
        for entry in entries {
            let key = Key(entry.key)
            if !seen.insert(key).inserted { duplicates.insert(key) }
        }
        return duplicates
    }

    static func child(_ key: Key, of owner: LuaValue) throws -> LuaValue? {
        guard case .table(_, let entries) = owner else { throw invalid }
        var found: LuaValue?
        for entry in entries where Key(entry.key) == key.lookup {
            guard found == nil else { throw invalid }
            found = entry.value
        }
        return found
    }

    static let notable: Names = (BackendFiles.localizedText("hades2.worker.saveAdvanced.notable.lua.data.names", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.notable.lua.data.names", "zh-CN"))

    static func headerFields(_ h: Hades2SaveHeader, cosmetics: Bool? = nil) -> [(key: String, names: Names, value: LuaValue)] {
        func number(_ n: some BinaryInteger) -> LuaValue { .number(bits: Double(n).bitPattern) }
        func text(_ s: String) -> LuaValue { .string(Data(s.utf8)) }
        var fields: [(String, Names, LuaValue)] = [
            ("game_version", (BackendFiles.localizedText("hades2.worker.saveAdvanced.save.format.version", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.save.format.version", "zh-CN")), number(h.version)),
            ("save_flags", (BackendFiles.localizedText("hades2.worker.saveAdvanced.save.flags", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.save.flags", "zh-CN")), number(h.flags)),
            ("timestamp", (BackendFiles.localizedText("hades2.worker.saveAdvanced.timestamp.uint64.decimal", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.timestamp.uint64.decimal", "zh-CN")), text(String(h.timestamp))),
            ("location", (BackendFiles.localizedText("hades2.worker.saveAdvanced.location", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.location", "zh-CN")), text(h.location)),
            ("completed_runs", (BackendFiles.localizedText("hades2.worker.saveAdvanced.completed.runs", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.completed.runs", "zh-CN")), number(h.completedRuns)),
            ("accumulated_meta_points", (BackendFiles.localizedText("hades2.worker.saveAdvanced.accumulated.meta.points", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.accumulated.meta.points", "zh-CN")), number(h.metaPoints)),
            ("active_shrine_points", (BackendFiles.localizedText("hades2.worker.saveAdvanced.active.shrine.points", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.active.shrine.points", "zh-CN")), number(h.shrinePoints)),
            ("meta_upgrade_level", (BackendFiles.localizedText("hades2.worker.saveAdvanced.meta.upgrade.level", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.meta.upgrade.level", "zh-CN")), number(h.grasp)),
        ]
        if cosmetics ?? (h.cosmetics != nil) {
            fields.append(("cosmetics_points", (BackendFiles.localizedText("hades2.worker.saveAdvanced.cosmetics.points", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.cosmetics.points", "zh-CN")), number(h.cosmetics ?? 0)))
        }
        fields += [
            ("easy_mode", (BackendFiles.localizedText("hades2.worker.saveAdvanced.easy.mode.byte", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.easy.mode.byte", "zh-CN")), number(h.easyMode)),
            ("hard_mode", (BackendFiles.localizedText("hades2.worker.saveAdvanced.hard.mode.byte", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.hard.mode.byte", "zh-CN")), number(h.hardMode)),
            ("notable_lua_data", notable, .table(array: 0, entries: [])),
            ("map_name", (BackendFiles.localizedText("hades2.worker.saveAdvanced.map.name", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.map.name", "zh-CN")), text(h.mapName)),
            ("next_map_name", (BackendFiles.localizedText("hades2.worker.saveAdvanced.next.map.name", "en"), BackendFiles.localizedText("hades2.worker.saveAdvanced.next.map.name", "zh-CN")), text(h.nextMapName)),
        ]
        return fields
    }
}
