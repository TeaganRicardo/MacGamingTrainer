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

    /// A stored speed target is not necessarily an applied speed. Even an
    /// explicit completed tag needs an effective coefficient in the receipt.
    /// Older compatible packs with no readback field report the coefficient
    /// directly in value.
    static func speedShortcutReceipt(_ report: [String: Any]?, controlID: String, requested: Double,
                                     singlePrecision: Bool, independent: Bool,
                                     awaitingRuntime: Bool) -> (feedback: ShortcutFeedback, effectiveSpeed: Double?) {
        guard let report, let value = confirmedSpeed(report, controlID: controlID, requested: requested,
                                                    singlePrecision: singlePrecision) else { return (.unconfirmed, nil) }
        let tag = report["shortcutFeedback"]
        let declared = (tag as? String).flatMap(ShortcutFeedback.init(rawValue:))
        guard tag == nil || declared == .completed || declared == .deferred else { return (.unconfirmed, nil) }
        if independent || awaitingRuntime || report["connected"] as? Bool == false || declared == .deferred {
            return (.deferred, nil)
        }
        guard report["connected"] as? Bool == true,
              let control = (report["controls"] as? [String: [String: Any]])?[controlID] else { return (.unconfirmed, nil) }
        if let readback = control["readback"] as? [String: Any] {
            switch readback["kind"] as? String {
            case "coefficient", "configured":
                // Older compatible Packs use the control's value as the
                // coefficient. If an explicit readback is present, it must
                // not contradict it (configured always requires an actual).
                if readback["kind"] as? String == "coefficient", readback["value"] == nil { break }
                guard let raw = readback["value"], let actual = (try? BackendValue(raw))?.number, actual.isFinite,
                      singlePrecision ? Float(actual).isFinite && Float(actual) == Float(requested) : actual == requested else {
                    return (.unconfirmed, nil)
                }
            default: return (.unconfirmed, nil)
            }
        }
        return (.completed, value)
    }

    enum ShortcutFeedback: String {
        case completed, enabled, disabled, deferred, unconfirmed

        static func isUnconfirmed(_ failure: BackendFailure) -> Bool {
            failure.outcomeUnknown && !failure.earlierAction
        }

        /// The accepted receipt, not mutable page state or a Worker's positive
        /// feedback tag alone, confirms a standard toggle. Other actions need
        /// their own operation-specific evidence from the Worker.
        static func confirm(_ report: [String: Any]?, controlID: String? = nil,
                            expectedToggle: Bool? = nil, independent: Bool = false,
                            awaitingRuntime: Bool = false) -> Self {
            guard let report else { return .unconfirmed }
            let tag = report["shortcutFeedback"]
            let declared = (tag as? String).flatMap(Self.init(rawValue:))
            guard tag == nil || declared != nil else { return .unconfirmed }
            if declared == .unconfirmed { return .unconfirmed }
            let connected = report["connected"].flatMap { try? BackendValue($0) }
            guard let expected = expectedToggle else {
                if awaitingRuntime { return .unconfirmed }
                return declared ?? (independent || connected == .bool(false) ? .deferred : .unconfirmed)
            }

            let control = controlID.flatMap { (report["controls"] as? [String: [String: Any]])?[$0] }
            let choice = control?["value"].flatMap { try? BackendValue($0) }
            guard let control, choice == .bool(expected) else { return .unconfirmed }
            // A detached reply can only acknowledge the matching durable
            // choice, never claim a native effect from an old active bit.
            if independent || connected == .bool(false) {
                return !expected && declared == .disabled ? .disabled : .deferred
            }
            // A deferred effect may be saved without a current native owner.
            // The tag is not authority to acknowledge a different choice.
            if declared == .deferred { return .deferred }
            if (declared == .enabled && !expected) || (declared == .disabled && expected) {
                return .unconfirmed
            }
            if awaitingRuntime { return .deferred }
            guard connected == .bool(true) else { return .unconfirmed }
            if expected, control["dormant"].flatMap({ try? BackendValue($0) }) == .bool(true) {
                return .deferred
            }
            guard let active = control["active"], (try? BackendValue(active)) == .bool(expected) else {
                return .unconfirmed
            }
            // The player hears which way the switch went, whatever the tag.
            return expected ? .enabled : .disabled
        }
    }


    /// The requested effect travels with its own receipt. A report's settings
    /// or transport success alone cannot attest an applied value or action.
    enum ReceiptExpectation {
        case action, observation, disableAll
        case profile(String)
        case toggle(String, expected: Bool)
        case value(String, expected: BackendValue, relative: Bool = false)
        case resource(String, item: String, expected: BackendValue, lock: Bool)
        case speed(String, requested: Double, singlePrecision: Bool)

        func confirm(_ report: [String: Any]?, independent: Bool, awaitingRuntime: Bool,
                     profileResult: [String: Any]? = nil) -> ShortcutFeedback {
            if case let .speed(id, value, precision) = self {
                return WorkbenchState.speedShortcutReceipt(report, controlID: id, requested: value,
                    singlePrecision: precision, independent: independent, awaitingRuntime: awaitingRuntime).feedback
            }
            if case let .toggle(id, expected) = self {
                return ShortcutFeedback.confirm(report, controlID: id, expectedToggle: expected,
                    independent: independent, awaitingRuntime: awaitingRuntime)
            }
            guard let report else { return .unconfirmed }
            let tag = report["shortcutFeedback"]
            let declared = (tag as? String).flatMap(ShortcutFeedback.init(rawValue:))
            guard tag == nil || declared != nil, declared != .unconfirmed else { return .unconfirmed }
            let connected = report["connected"].flatMap { try? BackendValue($0) }
            let controls = report["controls"] as? [String: [String: Any]]
            switch self {
            case .observation: return .completed
            case .disableAll:
                // Released Packs may tag a verified live reset as completed.
                // Only an accepted native receipt gets the OFF sound.
                if declared == .deferred { return .deferred }
                guard declared == .completed || declared == .disabled else { return .unconfirmed }
                if independent || connected == .bool(false) { return .deferred }
                guard !awaitingRuntime, connected == .bool(true) else { return .unconfirmed }
                return .disabled
            case .profile(let name):
                // A profile load commits desired settings, not every native
                // effect. Accept the actual profile/settings acknowledgement
                // (including compatible older Packs' returned shortcuts).
                if let loaded = profileResult?["loadedProfile"] {
                    guard let text = loaded as? String, text.utf8.elementsEqual(name.utf8) else { return .unconfirmed }
                } else {
                    guard report["settings"] is [String: Any] || profileResult?["shortcuts"] is [String: Any]
                        || profileResult?["profiles"] is [[String: Any]] || declared == .completed || declared == .deferred else {
                        return .unconfirmed
                    }
                }
                if independent || connected == .bool(false) || awaitingRuntime || declared == .deferred { return .deferred }
                return connected == .bool(true) ? .completed : .unconfirmed
            case .action:
                // An action's own explicit outcome (including an independent
                // verified local action) is the only positive action evidence.
                if let declared { return awaitingRuntime ? .unconfirmed : declared }
                if let notice = report["notice"] as? [String: Any] {
                    switch notice["tone"] as? String {
                    case "success": return .completed
                    case "information": return .deferred
                    case "warning": return .unconfirmed
                    default: break
                    }
                }
                return .unconfirmed
            case let .value(id, expected, relative):
                guard let control = controls?[id], Self.matches(control["value"], expected) else { return .unconfirmed }
                if independent || connected == .bool(false) || awaitingRuntime || declared == .deferred { return .deferred }
                guard connected == .bool(true) else { return .unconfirmed }
                if let readback = control["readback"] as? [String: Any] {
                    switch readback["kind"] as? String {
                    case "setting": return .deferred
                    case "configured":
                        guard let actual = readback["value"] else { return .deferred }
                        if relative {
                            // A declared relative metric's measurement includes
                            // native bonuses; only an exact Worker confirmation
                            // proves the separately reported requested layer.
                            guard declared == .completed, (try? BackendValue(actual))?.number != nil else { return .unconfirmed }
                            return .completed
                        }
                        // Null resets to the native value, not a requested
                        // coefficient. A command-specific proof may confirm it.
                        guard expected == .null ? declared == .completed : Self.matches(actual, expected) else { return .unconfirmed }
                    case "coefficient":
                        if let actual = readback["value"], !Self.matches(actual, expected) { return .unconfirmed }
                    default: return .unconfirmed
                    }
                }
                return .completed
            case let .resource(id, item, expected, lock):
                guard let resource = controls?[id]?["resource"] as? [String: Any],
                      let items = resource["items"] as? [String: [String: Any]],
                      let reading = items.first(where: { $0.key.utf8.elementsEqual(item.utf8) })?.value,
                      Self.matches(reading[lock ? "locked" : "value"], expected) else { return .unconfirmed }
                if independent || connected == .bool(false) || awaitingRuntime || declared == .deferred { return .deferred }
                guard connected == .bool(true) else { return .unconfirmed }
                if lock {
                    let active = reading["active"].flatMap { try? BackendValue($0) }
                    if expected == .bool(true) { return active == .bool(true) ? .completed : .deferred }
                    if active == .bool(false) { return .completed }
                    // Older Packs acknowledge clearing the selection without
                    // publishing a separate proof that its native effect ended.
                    return reading["active"] == nil ? .deferred : .unconfirmed
                }
                return .completed
            case .toggle, .speed: return .unconfirmed // handled above
            }
        }

        private static func matches(_ raw: Any?, _ expected: BackendValue) -> Bool {
            guard let raw, let value = try? BackendValue(raw) else { return false }
            // Integer and real JSON representations may differ; `number`
            // exposes only values representable without losing a digit.
            if let wanted = expected.number, let actual = value.number { return actual.bitPattern == wanted.bitPattern }
            return value.sameWireIdentity(as: expected)
        }
    }


    enum ConnectionMode: String, Codable { case attachable, launchOwned, offlineOnly }
    enum SessionRole: String, CaseIterable { case refresh, connect, disconnect, launch, disableAll }

    struct CurrentIssue: Codable, Equatable {
        var id: String
        var text: Text
        var title: Text? = nil

        /// The installed or running game is not the build this pack supports.
        /// Its first argument is that build. Core shows its own text instead.
        static let unsupportedGameID = "unsupportedGame"
        static func unsupportedGame(_ text: String, installed: String) -> Self {
            .init(id: unsupportedGameID, text: .init(text, arguments: [installed]))
        }
    }
    struct ReceiptNotice: Codable, Equatable {
        enum Tone: String, Codable { case success, information, warning }
        var text: Text
        var tone: Tone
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
        struct Identity: Hashable {
            let group: String?
            let id: String

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.id.utf8.elementsEqual(rhs.id.utf8)
                    && Control.sameValue(lhs.group.map(BackendValue.string), rhs.group.map(BackendValue.string))
            }
        }
        var identity: Identity { .init(group: group, id: id) }

        var id: String
        /// The game's own name by language, such as "en" and "zh-CN".
        var names: [String: String]?
        /// The name when the game has none.
        var title: Text?
        /// Short notes shown muted behind the name.
        var detail: [Text]?
        /// Localized notes whose names belong to the Worker, rather than a string-table key.
        var detailNames: [String: [String]]?
        /// Show this choice only while the choice input before this one has the option `group`.
        var group: String?
        /// False keeps the choice visible but refuses it.
        var enabled: Bool?
        /// The game's own description by language.
        var help: [String: String]?
        /// Additional literal names used only for finding this choice.
        var searchTerms: [String]?
        /// The heading this choice stands under. Choices with the same one stand together.
        var section: Text?
        var sectionNames: [String: String]?
        /// The submenu by language that holds this choice, such as the room type of an exit's rewards.
        var menu: [String: String]?
        /// Rules of the game that this choice breaks. It stays usable.
        var warnings: [Text]?
        /// How many of it there are. Core shows it from two on.
        var count: Int?
        /// The title of the action's button while this choice is picked.
        var button: Text?
        /// Picking this choice makes the action one that takes something away.
        var destructive: Bool?
        /// This choice's action reverses a currently installed plan.
        var latched: Bool?
        /// The Worker's suggested default for this choice's group.
        var selected: Bool?
        /// False identifies the acknowledged choice of a frozen group.
        /// The other groups remain editable.
        var inputEnabled: Bool?
        /// A reported option may explicitly be repeated by its declared action.
        var repeatable: Bool?
        /// A verified build-static catalog definition may remain visible while
        /// a native scene is retired. This does not carry action authority.
        var browsable: Bool?

        /// A report can replace an opaque ID without changing the displayed text.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity == rhs.identity && lhs.names == rhs.names && lhs.title == rhs.title
                && lhs.detail == rhs.detail && lhs.detailNames == rhs.detailNames && lhs.enabled == rhs.enabled
                && lhs.help == rhs.help && lhs.searchTerms == rhs.searchTerms && lhs.section == rhs.section
                && lhs.sectionNames == rhs.sectionNames && lhs.menu == rhs.menu && lhs.warnings == rhs.warnings
                && lhs.count == rhs.count && lhs.button == rhs.button && lhs.destructive == rhs.destructive
                && lhs.latched == rhs.latched && lhs.selected == rhs.selected && lhs.inputEnabled == rhs.inputEnabled
                && lhs.repeatable == rhs.repeatable && lhs.browsable == rhs.browsable
        }

        init(id: String, names: [String: String]? = nil, title: Text? = nil, detail: [Text]? = nil,
             detailNames: [String: [String]]? = nil, group: String? = nil, enabled: Bool? = nil, help: [String: String]? = nil,
             section: Text? = nil, sectionNames: [String: String]? = nil, count: Int? = nil, button: Text? = nil, destructive: Bool? = nil, latched: Bool? = nil,
             selected: Bool? = nil, inputEnabled: Bool? = nil, repeatable: Bool? = nil, browsable: Bool? = nil, searchTerms: [String]? = nil,
             menu: [String: String]? = nil, warnings: [Text]? = nil) {
            self.id = id
            self.names = names
            self.title = title
            self.detail = detail
            self.detailNames = detailNames
            self.group = group
            self.enabled = enabled
            self.help = help
            self.searchTerms = searchTerms
            self.section = section
            self.sectionNames = sectionNames
            self.menu = menu
            self.warnings = warnings
            self.count = count
            self.button = button
            self.destructive = destructive
            self.latched = latched
            self.selected = selected
            self.inputEnabled = inputEnabled
            self.repeatable = repeatable
            self.browsable = browsable
        }

        /// A static definition is just a label and its description. Never
        /// retain a runtime selection, count, enabled/latched state or action.
        var browsePresentation: Self? {
            guard browsable == true, group == nil else { return nil }
            return .init(id: id, names: names, title: title, help: help,
                         section: section, sectionNames: sectionNames, browsable: true, searchTerms: searchTerms, menu: menu)
        }
    }

    struct ResourceItem: Codable, Equatable {
        var value: BackendValue?
        var locked: Bool?
        /// Unlike a selected lock, this is proof of the current owner's effect.
        var active: Bool? = nil
        var issue: Text?
        var binding: BackendFields?
        static func == (lhs: Self, rhs: Self) -> Bool {
            Control.sameValue(lhs.value, rhs.value) && lhs.locked == rhs.locked && lhs.active == rhs.active && lhs.issue == rhs.issue
                && (lhs.binding == nil) == (rhs.binding == nil) && Control.sameBinding(lhs.binding, rhs.binding)
        }
    }

    struct ResourceObservation: Codable, Equatable {
        var catalogVersion: String?
        var catalog: BackendValue?
        var items: [String: ResourceItem]
        var refreshNeeded: Bool?
        var missingIssue: Text?

        static func == (lhs: Self, rhs: Self) -> Bool {
            // Keep a freshly verified version even when every reading is unchanged.
            Control.sameValue(lhs.catalogVersion.map(BackendValue.string), rhs.catalogVersion.map(BackendValue.string))
                && lhs.catalog == rhs.catalog && lhs.items == rhs.items
                && lhs.refreshNeeded == rhs.refreshNeeded && lhs.missingIssue == rhs.missingIssue
        }
    }

    struct Readback: Codable, Equatable {
        enum Kind: String, Codable { case setting, coefficient, previous, unavailable, configured }
        var kind: Kind
        var value: BackendValue? = nil
    }

    struct InputVariant: Codable, Equatable {
        var value: BackendValue?
        var selected: BackendValue?
        var choices: [Choice]?
        var list: String?
        var minimum: BackendValue?
        var ceiling: BackendValue?
        var inputEnabled: Bool?
        var omitted: Bool?
        var issue: Text?
        static func == (lhs: Self, rhs: Self) -> Bool {
            Control.sameValue(lhs.value, rhs.value) && Control.sameValue(lhs.selected, rhs.selected)
                && lhs.choices == rhs.choices && lhs.list == rhs.list && Control.sameValue(lhs.minimum, rhs.minimum)
                && Control.sameValue(lhs.ceiling, rhs.ceiling) && lhs.inputEnabled == rhs.inputEnabled
                && lhs.omitted == rhs.omitted && lhs.issue == rhs.issue
        }
    }

    struct SubjectAction: Codable, Equatable {
        var button: Text?
        var buttonNames: [String: String]?
        var latched: Bool?
        var destructive: Bool?
        var hidden: Bool?
        var issue: Text?
    }

    typealias PreEntry = MetricPreEntry

    struct Control: Codable, Equatable {
        /// Positive permission to await a first eligible metric owner.
        var preEntry: PreEntry?
        /// The value the game or the Worker last confirmed, never a requested one.
        var value: BackendValue?
        /// For a switch: whether the game reports its effect, apart from the choice in `value`.
        var active: Bool?
        /// For a switch that is on: it works, but the game has nothing for it to act on now.
        var dormant: Bool?
        var readback: Readback?
        /// Why the control cannot be used now.
        var issue: Text?
        /// Parameters Core returns unread with the control's next action. The Worker
        /// uses them to refuse an action meant for an earlier run, item or profile.
        var binding: BackendFields?
        /// The read-only lifetime of an opted-in top-level UI selection.
        /// Never sent with an action or used as its mutation authority.
        var selectionOwner: BackendFields?
        /// The one confirmed native operation replaced an exact physical
        /// entity. Separate from the default choice; never mutation authority.
        struct SelectionReplacement: Codable, Equatable {
            let previous: String
            let successor: String
            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.previous.utf8.elementsEqual(rhs.previous.utf8) && lhs.successor.utf8.elementsEqual(rhs.successor.utf8)
            }
        }
        var selectionReplacement: SelectionReplacement?
        var choices: [Choice]?
        /// The name of an entry in `lists` that holds the choices instead.
        var list: String?
        /// What an input starts with when there is no `value` it would change.
        var selected: BackendValue?
        /// The most a vital can hold, exactly as the Worker reported it.
        var maximum: BackendValue?
        /// Current lower bound in command units. Independent of the displayed value.
        var minimum: BackendValue?
        var ceiling: BackendValue?
        var detail: Text?
        /// The most a count can hold now. Core shows it behind the count.
        var capacity: Int?
        var resource: ResourceObservation?
        /// What an action without inputs is about to change, shown before its button.
        var subject: Choice?
        /// A reported action can change from applying to undoing a plan.
        var button: Text?
        var latched: Bool?
        /// An input may be frozen while its reported selection remains valid
        /// for the row's action (for example, cancelling an installed plan).
        var inputEnabled: Bool?
        var variants: [String: InputVariant]?
        /// Which physical subjects this action can currently operate on.
        var allowedSubjects: [String]?
        var subjectActions: [String: SubjectAction]?
        var choiceOrder: [String]?

        /// The Worker may place one linked lock on the currently observed metric.
        var lockVisible: Bool?

        init(value: BackendValue? = nil, active: Bool? = nil, issue: Text? = nil, binding: BackendFields? = nil,
             choices: [Choice]? = nil, list: String? = nil, selected: BackendValue? = nil,
             maximum: BackendValue? = nil, minimum: BackendValue? = nil, ceiling: BackendValue? = nil, detail: Text? = nil, capacity: Int? = nil,
             dormant: Bool? = nil, subject: Choice? = nil, readback: Readback? = nil,
             button: Text? = nil, latched: Bool? = nil, inputEnabled: Bool? = nil,
             variants: [String: InputVariant]? = nil, allowedSubjects: [String]? = nil, subjectActions: [String: SubjectAction]? = nil, choiceOrder: [String]? = nil, resource: ResourceObservation? = nil, lockVisible: Bool? = nil, preEntry: PreEntry? = nil, selectionOwner: BackendFields? = nil, selectionReplacement: SelectionReplacement? = nil) {
            self.value = value
            self.active = active
            self.readback = readback
            self.issue = issue
            self.binding = binding
            self.selectionOwner = selectionOwner
            self.selectionReplacement = selectionReplacement
            self.choices = choices
            self.list = list
            self.selected = selected
            self.maximum = maximum
            self.minimum = minimum
            self.ceiling = ceiling
            self.detail = detail
            self.capacity = capacity
            self.dormant = dormant
            self.subject = subject
            self.button = button
            self.latched = latched
            self.inputEnabled = inputEnabled
            self.resource = resource
            self.variants = variants
            self.allowedSubjects = allowedSubjects
            self.subjectActions = subjectActions
            self.choiceOrder = choiceOrder
            self.lockVisible = lockVisible
            self.preEntry = preEntry
        }

        /// Shared declared-editor admission. A named subject and a dependent
        /// option must actually occur in the report, not merely parse as IDs.
        func admitsSubject(_ id: String) -> Bool {
            guard issue == nil, allowedSubjects?.contains(where: { $0.utf8.elementsEqual(id.utf8) }) == true else { return false }
            let action = subjectActions?.first(where: { $0.key.utf8.elementsEqual(id.utf8) })?.value
            return action?.issue == nil && action?.hidden != true
        }

        func admitsVariantChoice(_ id: String, subject: String) -> Bool {
            guard let variant = variants?.first(where: { $0.key.utf8.elementsEqual(subject.utf8) })?.value,
                  variant.issue == nil, variant.omitted != true else { return false }
            return variant.choices?.contains(where: { $0.id.utf8.elementsEqual(id.utf8) && $0.enabled != false }) == true
        }

        /// Bindings are opaque wire values. Changing the sign of a real zero
        /// (including inside an aggregate binding) changes the receipt identity.
        static func sameBinding(_ lhs: BackendFields?, _ rhs: BackendFields?) -> Bool {
            BackendValue.object(lhs ?? [:]).sameWireIdentity(as: .object(rhs ?? [:]))
        }

        fileprivate static func sameValue(_ lhs: BackendValue?, _ rhs: BackendValue?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            return lhs.sameWireIdentity(as: rhs)
        }

        // An edit can move between subjects without changing any visible
        // option. Compare the same bytes used for admission, in list order
        // or by key for maps. Presentation values retain normal equality.
        private static func sameOptions(_ lhs: [String]?, _ rhs: [String]?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            guard lhs.count == rhs.count else { return false }
            // A retained report can still share its original list. Check
            // storage identity only while both buffers are borrowed.
            return lhs.withUnsafeBufferPointer { a in
                rhs.withUnsafeBufferPointer { b in
                    a.baseAddress == b.baseAddress || a.elementsEqual(b) { $0.utf8.elementsEqual($1.utf8) }
                }
            }
        }

        private static func sameOptions<Value: Equatable>(_ lhs: [String: Value]?, _ rhs: [String: Value]?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            guard lhs.count == rhs.count else { return false }
            return lhs.allSatisfy { key, value in
                guard let index = rhs.index(forKey: key) else { return false }
                let other = rhs[index]
                return key.utf8.elementsEqual(other.key.utf8) && value == other.value
            }
        }

        static func == (lhs: Control, rhs: Control) -> Bool {
            sameValue(lhs.value, rhs.value) && lhs.active == rhs.active && lhs.issue == rhs.issue
                && (lhs.binding == nil) == (rhs.binding == nil) && sameBinding(lhs.binding, rhs.binding)
                && (lhs.selectionOwner == nil) == (rhs.selectionOwner == nil) && sameBinding(lhs.selectionOwner, rhs.selectionOwner)
                && lhs.selectionReplacement == rhs.selectionReplacement
                && lhs.choices == rhs.choices && lhs.list == rhs.list && sameValue(lhs.selected, rhs.selected)
                && lhs.readback?.kind == rhs.readback?.kind && sameValue(lhs.readback?.value, rhs.readback?.value) && sameValue(lhs.maximum, rhs.maximum) && sameValue(lhs.minimum, rhs.minimum) && sameValue(lhs.ceiling, rhs.ceiling) && lhs.detail == rhs.detail && lhs.capacity == rhs.capacity
                && lhs.dormant == rhs.dormant && lhs.subject == rhs.subject
                && lhs.button == rhs.button && lhs.latched == rhs.latched && lhs.inputEnabled == rhs.inputEnabled
                && sameOptions(lhs.variants, rhs.variants) && sameOptions(lhs.allowedSubjects, rhs.allowedSubjects)
                && sameOptions(lhs.subjectActions, rhs.subjectActions) && sameOptions(lhs.choiceOrder, rhs.choiceOrder)
                && lhs.resource == rhs.resource && lhs.lockVisible == rhs.lockVisible && lhs.preEntry == rhs.preEntry
        }
    }

    struct Scene: Codable, Equatable {
        /// The game loads and nobody is there yet, a menu without a scene is open, or `owners` are in the scene.
        enum Phase: String, Codable { case loading, menu, ready }
        var phase: Phase
        /// Identities of who owns a ready scene, such as its hero and room.
        var owners: [String: String]?
    }

    var connected: Bool
    /// Module-reported identity for the existing current game-session record.
    var gameVersion: String?
    var runtimeRevision: String?
    var connectionMode: ConnectionMode?
    var sessionIssues: [String: Text]?
    var currentIssues: [CurrentIssue]?
    var notice: ReceiptNotice?
    /// The Worker is not done connecting: the game is not ready, or settings wait
    /// to be applied to it. Core sends `session.connect` again when that may have changed.
    var waiting: Bool?
    /// The scene that a connected report shows for certain. Without one the report tells nothing about it.
    var scene: Scene?
    var status: Text?
    var detail: Text?
    var controls: [String: Control]
    /// Choices that several controls share, sent once.
    var lists: [String: [Choice]]?
    /// What the Worker keeps only in its memory. Core hands the last ones, unread,
    /// to the Worker that replaces this one, through `session.restore`.
    var settings: BackendFields?

    init(connected: Bool, waiting: Bool? = nil, status: Text? = nil, detail: Text? = nil, controls: [String: Control],
         lists: [String: [Choice]]? = nil, settings: BackendFields? = nil,
         connectionMode: ConnectionMode? = nil, sessionIssues: [String: Text]? = nil,
         currentIssues: [CurrentIssue]? = nil, notice: ReceiptNotice? = nil,
         gameVersion: String? = nil, runtimeRevision: String? = nil, scene: Scene? = nil) {
        self.connected = connected
        self.scene = scene
        self.gameVersion = gameVersion
        self.runtimeRevision = runtimeRevision
        self.connectionMode = connectionMode
        self.sessionIssues = sessionIssues
        self.currentIssues = currentIssues
        self.notice = notice
        self.waiting = waiting
        self.status = status
        self.detail = detail
        self.controls = controls
        self.lists = lists
        self.settings = settings
    }

    /// Metadata is a single bounded version identifier, not paths or free-form logs.
    static func identityToken(_ value: String?) -> String? {
        guard let value, (1...128).contains(value.utf8.count),
              value.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || [45, 46, 95, 43, 58].contains(byte)
              }) else { return nil }
        return value
    }

    func choices(_ id: String) -> [Choice] {
        guard let control = controls[id] else { return [] }
        return control.choices ?? control.list.flatMap { lists?[$0] } ?? []
    }

    /// A retained choice is a local presentation preference, not an installed
    /// effect. A missing/disabled/frozen option cannot later revive itself.
    func canRetainSelection(_ choice: String, inputID: String) -> Bool {
        Self.canRetainSelection(choice, connected: connected, input: controls[inputID], choices: choices(inputID))
    }

    /// The rendered picker and the full receipt apply the same eligibility
    /// rule. A picker observes only its own control and shared option list.
    static func canRetainSelection(_ choice: String, connected: Bool, input: Control?,
                                   choices: @autoclosure () -> [Choice]) -> Bool {
        guard connected, let input, input.issue == nil,
              input.inputEnabled != false, input.latched != true, input.selectionOwner?.isEmpty == false else { return false }
        return choices().contains {
            $0.id.utf8.elementsEqual(choice.utf8) && $0.enabled != false && $0.inputEnabled != false && $0.latched != true && $0.group == nil
        }
    }

    func retainsSelection(_ choice: String, inputID: String, from previous: Self) -> Bool {
        previous.canRetainSelection(choice, inputID: inputID) && canRetainSelection(choice, inputID: inputID)
            && Control.sameBinding(previous.controls[inputID]?.selectionOwner, controls[inputID]?.selectionOwner)
    }

    /// Only a receipt proving an exact native successor may move an already
    /// picked value. A normal new default, an old receipt or another owner
    /// cannot adopt a replacement.
    func replacementSelection(of choice: String, inputID: String, from previous: Self) -> String? {
        guard previous.canRetainSelection(choice, inputID: inputID),
              let input = controls[inputID], let replacement = input.selectionReplacement,
              replacement.previous.utf8.elementsEqual(choice.utf8),
              Control.sameBinding(previous.controls[inputID]?.selectionOwner, input.selectionOwner),
              !choices(inputID).contains(where: { $0.id.utf8.elementsEqual(choice.utf8) }),
              canRetainSelection(replacement.successor, inputID: inputID) else { return nil }
        return replacement.successor
    }

    /// Rebuild a read-only choice input solely from independently marked
    /// static definitions. A dependent directory needs a retained static
    /// parent; old runtime variant state is never copied.
    func browseChoiceControl(_ id: String, parentIDs: Set<String>? = nil) -> Control? {
        guard let control = controls[id] else { return nil }
        func defaultChoice(_ selected: BackendValue?, in choices: [Choice]) -> BackendValue? {
            guard case .string(let id) = selected, choices.contains(where: { $0.id == id }) else { return nil }
            return selected
        }
        if let parentIDs {
            var filtered: [String: InputVariant] = [:]
            for (parent, variant) in control.variants ?? [:] where parentIDs.contains(parent) {
                let choices = (variant.choices ?? variant.list.flatMap { lists?[$0] } ?? []).compactMap(\.browsePresentation)
                if !choices.isEmpty {
                    filtered[parent] = .init(selected: defaultChoice(variant.selected, in: choices), choices: choices)
                }
            }
            return filtered.isEmpty ? nil : .init(variants: filtered)
        }
        let choices = self.choices(id).compactMap(\.browsePresentation)
        return choices.isEmpty ? nil : .init(choices: choices, selected: defaultChoice(control.selected, in: choices))
    }

    /// A group freeze changes which choice may be sent, even without a changed row binding.
    func frozenChoices(_ id: String) -> Set<Choice.Identity> {
        Set(choices(id).filter { $0.group != nil && $0.inputEnabled == false }.map(\.identity))
    }
}

extension WorkbenchState {
    /// A pack can add its own receipt evidence to a typed workbench. Decode
    /// its JSON as a receipt, not as a request: the token -0 is signed here.
    func wireFields() throws -> BackendFields {
        let data = try JSONEncoder().encode(self)
        guard let fields = try TrainerJSON.object(with: data) as? [String: Any] else {
            throw CocoaError(.coderInvalidValue)
        }
        return try fields.mapValues(BackendValue.init)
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
