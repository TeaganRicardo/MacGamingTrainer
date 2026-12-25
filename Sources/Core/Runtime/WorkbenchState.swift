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
