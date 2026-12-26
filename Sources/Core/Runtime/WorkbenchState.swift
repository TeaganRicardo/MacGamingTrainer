import Foundation

/// What a Worker reports about the workbench its pack declares. A reply that
/// observes the game carries the complete state under `payloadKey`, never a
/// patch: a control that is missing here has no reading.
struct WorkbenchState: Codable, Equatable {
    static let payloadKey = "workbench"
    static func confirmedSpeed(_ report: [String: Any]?, controlID: String, requested: Double,
                               singlePrecision: Bool) -> Double? {
        guard let raw = (report?["controls"] as? [String: [String: Any]])?[controlID]?["value"],
              let value = (try? BackendValue(raw))?.number, value.isFinite, requested.isFinite else { return nil }
        if singlePrecision {
            let actual = Float(value), target = Float(requested)
            return actual.isFinite && target.isFinite && actual == target ? value : nil
        }
        return value == requested ? value : nil
    }

    enum ShortcutFeedback: String {
        case completed, enabled, disabled, deferred, unconfirmed

        static func isUnconfirmed(_ failure: BackendFailure) -> Bool {
            failure.outcomeUnknown && !failure.earlierAction
        }

        /// The received result, not the most recent mutable page state, owns the sound.
        static func confirm(_ report: [String: Any]?, controlID: String? = nil,
                            expectedToggle: Bool? = nil, independent: Bool = false) -> Self {
            if let tag = report?["shortcutFeedback"] as? String {
                guard let declared = Self(rawValue: tag) else { return .unconfirmed }
                // An independent toggle can change durable intent, never a live effect.
                if independent, expectedToggle != nil, [.enabled, .disabled, .completed].contains(declared) { return .deferred }
                return declared
            }
            if independent { return .deferred }
            guard let report else { return .unconfirmed }
            if let reportConnected = report["connected"], (try? BackendValue(reportConnected)) == .bool(false) { return .deferred }
            guard let controlID, let expectedToggle,
                  let control = (report["controls"] as? [String: [String: Any]])?[controlID],
                  let choice = control["value"], (try? BackendValue(choice)) == .bool(expectedToggle),
                  let active = control["active"], (try? BackendValue(active)) == .bool(expectedToggle) else {
                return .unconfirmed
            }
            return .completed
        }
    }


    /// A key of the pack's string tables, or one the Host owns.
    struct Text: Codable, Equatable {
        var key: String
        var arguments: [String]?

        init(_ key: String, arguments: [String]? = nil) {
            self.key = key
            self.arguments = arguments
        }
    }

    /// One option of a picker, in the order the Worker lists it.
    struct Choice: Codable, Equatable {
        var id: String
        /// The game's own name by language, such as "en" and "zh-CN".
        var names: [String: String]?
        /// The name when the game has none.
        var title: Text?
        /// Short notes shown muted behind the name.
        var detail: [Text]?
        /// Show this choice only while the choice input before this one has the option `group`.
        var group: String?
        /// False keeps the choice visible but refuses it.
        var enabled: Bool?
        /// The game's own description by language.
        var help: [String: String]?

        init(id: String, names: [String: String]? = nil, title: Text? = nil, detail: [Text]? = nil,
             group: String? = nil, enabled: Bool? = nil, help: [String: String]? = nil) {
            self.id = id
            self.names = names
            self.title = title
            self.detail = detail
            self.group = group
            self.enabled = enabled
            self.help = help
        }
    }

    struct Control: Codable, Equatable {
        /// The value the game or the Worker last confirmed, never a requested one.
        var value: BackendValue?
        /// For a switch: whether the game reports its effect, apart from the choice in `value`.
        var active: Bool?
        /// Why the control cannot be used now.
        var issue: Text?
        /// Parameters Core returns unread with the control's next action. The Worker
        /// uses them to refuse an action meant for an earlier run, item or profile.
        var binding: BackendFields?
        var choices: [Choice]?
        /// The name of an entry in `lists` that holds the choices instead.
        var list: String?
        /// What an input starts with when there is no `value` it would change.
        var selected: BackendValue?
        /// The most a vital can hold, a number with every digit the Worker reported.
        var maximum: BackendValue?
        /// The most a count can hold now. Core shows it behind the count.
        var capacity: Int?

        init(value: BackendValue? = nil, active: Bool? = nil, issue: Text? = nil, binding: BackendFields? = nil,
             choices: [Choice]? = nil, list: String? = nil, selected: BackendValue? = nil,
             maximum: BackendValue? = nil, capacity: Int? = nil) {
            self.value = value
            self.active = active
            self.issue = issue
            self.binding = binding
            self.choices = choices
            self.list = list
            self.selected = selected
            self.maximum = maximum
            self.capacity = capacity
        }

        /// Bindings are opaque wire values. Changing the sign of a real zero
        /// (including inside an aggregate binding) changes the receipt identity.
        static func sameBinding(_ lhs: BackendFields?, _ rhs: BackendFields?) -> Bool {
            sameFields(lhs ?? [:], rhs ?? [:])
        }

        private static func sameFields(_ lhs: BackendFields, _ rhs: BackendFields) -> Bool {
            lhs.count == rhs.count && lhs.allSatisfy { key, value in sameValue(value, rhs[key]) }
        }

        private static func sameValue(_ lhs: BackendValue?, _ rhs: BackendValue?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            switch (lhs, rhs) {
            case (.real(let a), .real(let b)): return a.bitPattern == b.bitPattern
            case (.object(let a), .object(let b)): return sameFields(a, b)
            case (.array(let a), .array(let b)):
                return a.count == b.count && zip(a, b).allSatisfy { sameValue($0.0, $0.1) }
            default: return lhs == rhs
            }
        }

        static func == (lhs: Control, rhs: Control) -> Bool {
            sameValue(lhs.value, rhs.value) && lhs.active == rhs.active && lhs.issue == rhs.issue
                && (lhs.binding == nil) == (rhs.binding == nil) && sameBinding(lhs.binding, rhs.binding)
                && lhs.choices == rhs.choices && lhs.list == rhs.list && sameValue(lhs.selected, rhs.selected)
                && sameValue(lhs.maximum, rhs.maximum) && lhs.capacity == rhs.capacity
        }
    }

    var connected: Bool
    var status: Text?
    var detail: Text?
    var controls: [String: Control]
    /// Choices that several controls share, sent once.
    var lists: [String: [Choice]]?

    init(connected: Bool, status: Text? = nil, detail: Text? = nil, controls: [String: Control],
         lists: [String: [Choice]]? = nil) {
        self.connected = connected
        self.status = status
        self.detail = detail
        self.controls = controls
        self.lists = lists
    }

    func choices(_ id: String) -> [Choice] {
        guard let control = controls[id] else { return [] }
        return control.choices ?? control.list.flatMap { lists?[$0] } ?? []
    }
}

/// The body of a reply that reports the workbench. Only a loaded profile adds
/// the profile list and the shortcuts it was saved with.
struct WorkbenchReport: Codable {
    let workbench: WorkbenchState
    var profiles: BackendValue? = nil
    var shortcuts: BackendValue? = nil
}

extension BackendValue {
    /// Whole numbers travel as integers. A negative zero stays real, or it would lose its sign.
    init(number: Double) {
        let isNegativeZero = number == 0 && number.sign == .minus
        self = isNegativeZero ? .real(number) : Int64(exactly: number).map(Self.integer) ?? .real(number)
    }

    /// Nil for a number that a `Double` cannot hold exactly.
    var number: Double? {
        switch self {
        case .integer(let value): Double(exactly: value)
        case .unsigned(let value): Double(exactly: value)
        case .real(let value) where value.isFinite: value
        default: nil
        }
    }
}
