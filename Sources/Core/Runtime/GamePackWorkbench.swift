import Foundation

/// The workbench a pack declares: which controls exist, what they are called and
/// which command each one sends. Values, availability and rules are not declared
/// here; the pack's Worker reports them as `WorkbenchState`.
public struct GamePackWorkbench: Decodable, Hashable, Sendable {
    public static let currentVersion = 1
    /// The Core capability a pack with a declared workbench requires.
    public static let coreCapability = "workbench_v1"

    /// A fixed command parameter.
    public enum Constant: Decodable, Hashable, Sendable {
        case bool(Bool), integer(Int), string(String)

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let flag = try? value.decode(Bool.self) { self = .bool(flag) }
            else if let number = try? value.decode(Int.self) { self = .integer(number) }
            else { self = .string(try value.decode(String.self)) }
        }
    }

    public struct Action: Decodable, Hashable, Sendable {
        public let command: String
        public let params: [String: Constant]
        /// Where the control's own value goes. A plain action has none.
        public let valueParam: String?

        private enum CodingKeys: String, CodingKey, CaseIterable { case command, params, valueParam }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            command = try fields.decode(String.self, forKey: .command)
            params = try fields.decodeStrictOptional([String: Constant].self, forKey: .params) ?? [:]
            valueParam = try fields.decodeStrictOptional(String.self, forKey: .valueParam)
        }
    }

    /// Commands the Host itself offers for the game.
    public struct Session: Decodable, Hashable, Sendable {
        public let refresh: Action
        /// Without `connect` and `disconnect` the pack works offline only.
        public let connect: Action?
        public let disconnect: Action?
        public let disableAll: Action?
        /// Sent before the App quits, so the Worker can release what must not outlive it.
        public let quit: Action?

        private enum CodingKeys: String, CodingKey, CaseIterable { case refresh, connect, disconnect, disableAll, quit }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            refresh = try fields.decode(Action.self, forKey: .refresh)
            connect = try fields.decodeStrictOptional(Action.self, forKey: .connect)
            disconnect = try fields.decodeStrictOptional(Action.self, forKey: .disconnect)
            disableAll = try fields.decodeStrictOptional(Action.self, forKey: .disableAll)
            quit = try fields.decodeStrictOptional(Action.self, forKey: .quit)
        }
    }

    /// The numbers an editor accepts. The Worker still validates every edit.
    public struct Count: Decodable, Hashable, Sendable {
        public let minimum: Double
        public let maximum: Double
        public let whole: Bool

        private enum CodingKeys: String, CodingKey, CaseIterable { case minimum, maximum, whole }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            minimum = try fields.decode(Double.self, forKey: .minimum)
            maximum = try fields.decode(Double.self, forKey: .maximum)
            whole = try fields.decodeStrictOptional(Bool.self, forKey: .whole) ?? true
        }
    }

    /// A number card. Without `edit` it only shows a reading.
    public struct Metric: Decodable, Hashable, Sendable, Identifiable {
        public struct Edit: Decodable, Hashable, Sendable {
            public let count: Count
            public let action: Action

            private enum CodingKeys: String, CodingKey, CaseIterable { case count, action }

            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                count = try fields.decode(Count.self, forKey: .count)
                action = try fields.decode(Action.self, forKey: .action)
            }
        }

        public let id: String
        public let title: String
        public let icon: String
        public let tint: String?
        public let edit: Edit?
        /// The switch this card's lock button repeats.
        public let feature: String?

        private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, icon, tint, edit, feature }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decode(String.self, forKey: .title)
            icon = try fields.decode(String.self, forKey: .icon)
            tint = try fields.decodeStrictOptional(String.self, forKey: .tint)
            edit = try fields.decodeStrictOptional(Edit.self, forKey: .edit)
            feature = try fields.decodeStrictOptional(String.self, forKey: .feature)
        }
    }

    public struct Row: Decodable, Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case toggle
            /// One request, with the title of its button.
            case action(button: String)
        }

        public let kind: Kind
        public let id: String
        public let title: String
        public let help: String?
        public let icon: String
        public let action: Action

        private enum CodingKeys: String, CodingKey, CaseIterable { case kind, id, title, help, icon, button, action }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decode(String.self, forKey: .title)
            help = try fields.decodeStrictOptional(String.self, forKey: .help)
            icon = try fields.decode(String.self, forKey: .icon)
            action = try fields.decode(Action.self, forKey: .action)
            switch try fields.decode(String.self, forKey: .kind) {
            case "toggle":
                guard !fields.contains(.button) else { throw unknown("button for a toggle", in: decoder) }
                kind = .toggle
            case "action": kind = .action(button: try fields.decode(String.self, forKey: .button))
            case let other: throw unknown("row kind \(other)", in: decoder)
            }
        }
    }

    public enum Group: Decodable, Hashable, Sendable {
        /// `collapsed` cards appear when the player expands their section.
        case metrics([Metric], collapsed: Bool)
        case rows([Row])
        /// The Host's own management actions for this game.
        case management

        private enum CodingKeys: String, CodingKey, CaseIterable { case kind, metrics, collapsed, rows }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            let kind = try fields.decode(String.self, forKey: .kind)
            let allowed: Set<CodingKeys>
            switch kind {
            case "metrics":
                allowed = [.kind, .metrics, .collapsed]
                self = .metrics(try fields.decode([Metric].self, forKey: .metrics),
                                collapsed: try fields.decodeStrictOptional(Bool.self, forKey: .collapsed) ?? false)
            case "rows":
                allowed = [.kind, .rows]
                self = .rows(try fields.decode([Row].self, forKey: .rows))
            case "management":
                allowed = [.kind]
                self = .management
            default: throw unknown("group kind \(kind)", in: decoder)
            }
            if let extra = fields.allKeys.first(where: { !allowed.contains($0) }) {
                throw unknown("\(extra.rawValue) for \(kind)", in: decoder)
            }
        }
    }

    public struct Section: Decodable, Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let icon: String
        /// Draw a divider before this section in the sidebar.
        public let separated: Bool
        public let groups: [Group]

        private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, icon, separated, groups }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decode(String.self, forKey: .title)
            icon = try fields.decode(String.self, forKey: .icon)
            separated = try fields.decodeStrictOptional(Bool.self, forKey: .separated) ?? false
            groups = try fields.decode([Group].self, forKey: .groups)
        }

        public var isExpandable: Bool {
            groups.contains { if case .metrics(_, true) = $0 { true } else { false } }
        }
    }

    public let workbenchVersion: Int
    public let session: Session
    public let sections: [Section]

    private enum CodingKeys: String, CodingKey, CaseIterable { case workbenchVersion, session, sections }

    public init(from decoder: Decoder) throws {
        let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
        workbenchVersion = try fields.decode(Int.self, forKey: .workbenchVersion)
        session = try fields.decode(Session.self, forKey: .session)
        sections = try fields.decode([Section].self, forKey: .sections)
    }

    public var toggles: [Row] {
        sections.flatMap(\.groups).flatMap { group -> [Row] in
            guard case .rows(let rows) = group else { return [] }
            return rows.filter { $0.kind == .toggle }
        }
    }
}

private func unknown(_ what: String, in decoder: Decoder) -> DecodingError {
    .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown workbench \(what)"))
}

// MARK: - Validation

extension GamePackWorkbench {
    /// The only Host texts a pack may name. Every other Host key stays free to change.
    public static let hostTexts: Set<String> = ["host.section.values", "host.section.common", "host.section.management"]

    /// Read the declaration of a pack whose files already match its manifest.
    static func load(for manifest: GamePackManifest, resource: (String) throws -> Data) throws -> GamePackWorkbench? {
        guard let path = manifest.capabilities.workbench else { return nil }
        var texts: Set<String>?
        for language in ["en", "zh-CN"] {
            let table = "\(manifest.id).\(language).json"
            guard manifest.resources.contains(table) else {
                throw GamePackValidationError.invalidField("A declared workbench needs the string table \(table).")
            }
            let strings: [String: String]
            do { strings = try TrainerJSON.moduleStringEntries(resource(table)) }
            catch TrainerJSON.ModuleStringTableError.unsupportedVersion {
                throw GamePackValidationError.invalidField("Pack string table \(table) has an unsupported schemaVersion.")
            } catch {
                throw GamePackValidationError.invalidField("Pack string table \(table) is unreadable: \(error.localizedDescription)")
            }
            texts = texts.map { $0.intersection(strings.keys) } ?? Set(strings.keys)
        }
        let workbench = try validated(resource(path), commands: Set(manifest.commands.map(\.name)),
                                      prefix: manifest.capabilities.presentationKeyPrefix, texts: texts ?? [])
        // The Host starts a Worker on quit for these paths, and only `quit` tells it why.
        guard manifest.capabilities.quitResetSettingsPaths.isEmpty || workbench.session.quit != nil else {
            throw GamePackValidationError.invalidField("Pack workbench: quitResetSettingsPaths needs session.quit.")
        }
        return workbench
    }

    static func validated(_ data: Data, commands: Set<String>, prefix: String, texts: Set<String>) throws -> GamePackWorkbench {
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw GamePackValidationError.invalidField("Pack workbench must be UTF-8 JSON.")
        }
        let index: TrainerJSON.NumberIndex, ranges: [Range<Int>]
        do {
            _ = try JSONSerialization.jsonObject(with: data)
            (index, ranges) = try TrainerJSON.indexEncodedNumbers(data, uniqueKeys: true)
        } catch {
            throw GamePackValidationError.invalidField("Pack workbench is malformed: \(error.localizedDescription)")
        }
        func token(_ ordinal: Int) -> String {
            String(decoding: data.dropFirst(ranges[ordinal].lowerBound).prefix(ranges[ordinal].count), as: UTF8.self)
        }
        // Recognize a newer declaration before interpreting fields it may introduce.
        guard case .object(let root) = index.nodes[0], let slot = root["workbenchVersion"],
              case .number(let ordinal) = index.nodes[slot], let version = Int(token(ordinal)) else {
            throw GamePackValidationError.invalidField("workbenchVersion must be an integer.")
        }
        guard version == currentVersion else {
            throw GamePackValidationError.unsupportedWorkbenchVersion(version)
        }
        // The declaration allows exact integer constants, not decimal or
        // exponent tokens that Codable might round to an integer. Count bounds
        // are deliberately real numbers.
        for case .object(let fields) in index.nodes {
            if let slot = fields["params"], case .object(let params) = index.nodes[slot] {
                for case .number(let ordinal) in params.values.map({ index.nodes[$0] }) {
                    guard Int(token(ordinal)) != nil else {
                        throw GamePackValidationError.invalidField("Pack workbench action constants must be integer tokens.")
                    }
                }
            }
        }
        let workbench: GamePackWorkbench
        do { workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: data) }
        catch { throw GamePackValidationError.invalidField("Pack workbench is malformed: \(error)") }
        try workbench.check(commands: commands, prefix: prefix, texts: texts)
        return workbench
    }

    private func check(commands: Set<String>, prefix: String, texts: Set<String>) throws {
        func require(_ valid: Bool, _ message: @autoclosure () -> String) throws {
            if !valid { throw GamePackValidationError.invalidField("Pack workbench: " + message()) }
        }
        func text(_ key: String?) throws {
            guard let key, !Self.hostTexts.contains(key) else { return }
            try require(!key.hasPrefix("host."), "\(key) is not a Host text that packs may use.")
            try require(key.hasPrefix(prefix), "\(key) is outside the pack's own keys.")
            try require(texts.contains(key), "\(key) is not in both string tables.")
        }
        func icon(_ name: String) throws {
            try require(TrainerSemanticIcon(rawValue: name) != nil, "unknown icon \(name).")
        }
        func action(_ action: Action, for id: String, hasValue: Bool) throws {
            try require(commands.contains(action.command), "\(id) uses the undeclared command \(action.command).")
            try require((action.valueParam != nil) == hasValue,
                        hasValue ? "\(id) needs a valueParam." : "\(id) has no value to send.")
            if let value = action.valueParam {
                try require(!value.isEmpty && action.params[value] == nil, "\(id) sends \(value) twice.")
            }
        }
        for (name, entry) in [("refresh", session.refresh), ("connect", session.connect),
                              ("disconnect", session.disconnect), ("disableAll", session.disableAll),
                              ("quit", session.quit)] {
            if let entry { try action(entry, for: "session." + name, hasValue: false) }
        }
        try require((session.connect == nil) == (session.disconnect == nil), "declare connect and disconnect together.")
        try require(!sections.isEmpty, "declare at least one section.")

        let identifier = "[A-Za-z][A-Za-z0-9_]{0,63}"
        var sectionIDs = Set<String>(), controlIDs = Set<String>()
        let toggleIDs = Set(toggles.map(\.id))
        var management = 0
        func control(_ id: String) throws {
            try require(MGTModuleManifestContract.matches(id, identifier), "invalid control ID \(id).")
            try require(controlIDs.insert(id).inserted, "duplicate control ID \(id).")
        }
        for section in sections {
            try require(MGTModuleManifestContract.matches(section.id, identifier), "invalid section ID \(section.id).")
            try require(sectionIDs.insert(section.id).inserted, "duplicate section ID \(section.id).")
            try require(!section.groups.isEmpty, "section \(section.id) is empty.")
            try text(section.title)
            try icon(section.icon)
            for group in section.groups {
                switch group {
                case .management: management += 1
                case .metrics(let metrics, _):
                    try require(!metrics.isEmpty, "section \(section.id) has an empty group.")
                    for metric in metrics {
                        try control(metric.id)
                        try text(metric.title)
                        try icon(metric.icon)
                        if let tint = metric.tint {
                            try require(TrainerMetricTint(rawValue: tint) != nil, "unknown tint \(tint).")
                        }
                        if let feature = metric.feature {
                            try require(toggleIDs.contains(feature), "\(metric.id) names the unknown switch \(feature).")
                        }
                        if let edit = metric.edit {
                            try require(edit.count.minimum.isFinite && edit.count.maximum.isFinite
                                        && edit.count.minimum <= edit.count.maximum, "\(metric.id) has invalid bounds.")
                            try action(edit.action, for: metric.id, hasValue: true)
                        }
                    }
                case .rows(let rows):
                    try require(!rows.isEmpty, "section \(section.id) has an empty group.")
                    for row in rows {
                        try control(row.id)
                        try text(row.title)
                        try text(row.help)
                        try icon(row.icon)
                        switch row.kind {
                        case .toggle: try action(row.action, for: row.id, hasValue: true)
                        case .action(let button):
                            try text(button)
                            try action(row.action, for: row.id, hasValue: false)
                        }
                    }
                }
            }
        }
        try require(management == 1, "declare the management group once.")
    }
}
