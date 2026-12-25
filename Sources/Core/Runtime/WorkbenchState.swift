import Foundation

/// What a Worker reports about the workbench its pack declares. A reply that
/// observes the game carries the complete state under `payloadKey`, never a
/// patch: a control that is missing here has no reading.
struct WorkbenchState: Codable, Equatable {
    static let payloadKey = "workbench"

    /// A key of the pack's string tables, or one the Host owns.
    struct Text: Codable, Equatable {
        var key: String
        var arguments: [String]?

        init(_ key: String, arguments: [String]? = nil) {
            self.key = key
            self.arguments = arguments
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

        init(value: BackendValue? = nil, active: Bool? = nil, issue: Text? = nil, binding: BackendFields? = nil) {
            self.value = value
            self.active = active
            self.issue = issue
            self.binding = binding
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
        }
    }

    var connected: Bool
    var status: Text?
    var detail: Text?
    var controls: [String: Control]

    init(connected: Bool, status: Text? = nil, detail: Text? = nil, controls: [String: Control]) {
        self.connected = connected
        self.status = status
        self.detail = detail
        self.controls = controls
    }
}

/// The body of a reply that reports nothing but the workbench.
struct WorkbenchReport: Codable {
    let workbench: WorkbenchState
}
