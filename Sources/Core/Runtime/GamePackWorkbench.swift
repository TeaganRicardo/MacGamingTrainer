import Foundation

/// The workbench a pack declares: which controls exist, what they are called and
/// which command each one sends. Values, availability and rules are not declared
/// here; the pack's Worker reports them as `WorkbenchState`.
public struct GamePackWorkbench: Decodable, Hashable, Sendable {
    public static let currentVersion = 1
    /// The Core capability a pack with a declared workbench requires.
    public static let coreCapability = "workbench_v1"
    public static let subjectSettingsCapability = "editor_subject_settings_v1"
    public static let ownerRetainedChoiceCapability = "owner_retained_choice_v1"
    /// Earlier versions of Core cannot read `shortcuts` without `slots`.
    public static let pageOrderShortcutsCapability = "page_order_shortcuts_v1"
    public static let sharedControlTitlesCapability = "shared_control_titles_v1"
    /// Earlier versions of Core cannot read an editor action's `confirmation`.
    public static let editorConfirmationCapability = "editor_confirmation_v1"

    /// Capabilities of the validated declaration.
    public var requiredCoreCapabilities: [String] {
        var names = [Self.coreCapability]
        if editors.contains(where: { $0.layout.settingsSubject != nil }) { names.append(Self.subjectSettingsCapability) }
        if rows.contains(where: { $0.inputs.contains(where: \.retainsOwnerChoice) }) { names.append(Self.ownerRetainedChoiceCapability) }
        if let shortcuts, shortcuts.slots == nil { names.append(Self.pageOrderShortcutsCapability) }
        if usesSharedControlText { names.append(Self.sharedControlTitlesCapability) }
        if editors.contains(where: { $0.actions.contains { $0.confirmation != nil } }) { names.append(Self.editorConfirmationCapability) }
        return names
    }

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

    public struct Request: Hashable, Sendable {
        public let command: String
        public let params: [String: Constant]
        /// Where the control's own value goes. A plain action has none.
        public let valueParam: String?
    }

    public struct Action: Decodable, Hashable, Sendable {
        public let live: Request
        /// Sent instead of `live` while the game is not connected.
        public let offline: Request?

        public func request(connected: Bool) -> Request { connected ? live : offline ?? live }

        private enum CodingKeys: String, CodingKey, CaseIterable { case command, params, valueParam, offline }

        private struct Offline: Decodable {
            let command: String?
            let params: [String: Constant]?
            let valueParam: String?

            private enum CodingKeys: String, CodingKey, CaseIterable { case command, params, valueParam }

            init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                command = try fields.decodeStrictOptional(String.self, forKey: .command)
                params = try fields.decodeStrictOptional([String: Constant].self, forKey: .params)
                valueParam = try fields.decodeStrictOptional(String.self, forKey: .valueParam)
            }
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            let live = Request(command: try fields.decode(String.self, forKey: .command),
                               params: try fields.decodeStrictOptional([String: Constant].self, forKey: .params) ?? [:],
                               valueParam: try fields.decodeStrictOptional(String.self, forKey: .valueParam))
            self.live = live
            offline = try fields.decodeStrictOptional(Offline.self, forKey: .offline).map {
                Request(command: $0.command ?? live.command, params: $0.params ?? live.params,
                        valueParam: $0.valueParam ?? live.valueParam)
            }
        }
    }

    /// Commands the Host itself offers for the game.
    public struct Session: Decodable, Hashable, Sendable {
        public let refresh: Action
        /// A read-only observation while the Host cannot trust its live target.
        public let passiveRefresh: Action?
        /// Without `connect` and `disconnect` the pack works offline only.
        public let connect: Action?
        public let disconnect: Action?
        /// Starts the game. Core sends it once and then waits for the game's process.
        public let launch: Action?
        public let disableAll: Action?
        /// Pure local alternatives when game-side cleanup is unsafe. Their
        /// commands release local resources or clear intent, never mutate the game.
        public let localDisconnect: Action?
        public let localDisableAll: Action?
        public let localQuit: Action?
        /// Sent before the App quits, so the Worker can release what must not outlive it.
        public let quit: Action?
        /// Gives a replacement Worker the `settings` that the last one reported.
        public let restore: Action?
        /// Reloads durable settings and retires an old lease when this Host
        /// actually regains target ownership from another Host.
        public let reacquire: Action?
        /// Invalidate a connected Worker's native runtime generation before
        /// reading again on a real runtimeReset lifecycle signal.
        public let runtimeReset: Action?
        /// Wait for the Worker’s observed readiness rather than assuming attachment.
        public let observedReadiness: Bool
        /// A newly launched game has a native boot/readiness signal before it
        /// accepts automatic attachment. Manual attachment is unchanged.
        public let deferAutomaticConnectUntilReady: AutomaticConnectReadiness?

        public struct AutomaticConnectReadiness: Decodable, Hashable, Sendable {
            package let ready: Set<String>
            package let reset: Set<String>

            private enum CodingKeys: String, CodingKey, CaseIterable { case ready, reset }

            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                let ready = try fields.decode([String].self, forKey: .ready)
                let reset = try fields.decode([String].self, forKey: .reset)
                guard !ready.isEmpty, !reset.isEmpty, Set(ready).count == ready.count,
                      Set(reset).count == reset.count, Set(ready).isDisjoint(with: reset),
                      Set(ready).isSubset(of: ["bootReady", "mainMenu", "runtimeReady", "roomLoaded"]),
                      Set(reset).isSubset(of: ["mainMenu", "runtimeReset", "roomTransitionStarted"]) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                        debugDescription: "Invalid automatic connection readiness signals."))
                }
                self.ready = Set(ready)
                self.reset = Set(reset)
            }
        }
        /// After Core restores a save, the module needs a fresh observation.
        public let refreshAfterSaveRestore: Bool

        private enum CodingKeys: String, CodingKey, CaseIterable { case refresh, passiveRefresh, connect, disconnect, launch, disableAll, localDisconnect, localDisableAll, localQuit, quit, restore, reacquire, runtimeReset, observedReadiness, deferAutomaticConnectUntilReady, refreshAfterSaveRestore }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            refresh = try fields.decode(Action.self, forKey: .refresh)
            passiveRefresh = try fields.decodeStrictOptional(Action.self, forKey: .passiveRefresh)
            connect = try fields.decodeStrictOptional(Action.self, forKey: .connect)
            disconnect = try fields.decodeStrictOptional(Action.self, forKey: .disconnect)
            launch = try fields.decodeStrictOptional(Action.self, forKey: .launch)
            disableAll = try fields.decodeStrictOptional(Action.self, forKey: .disableAll)
            localDisconnect = try fields.decodeStrictOptional(Action.self, forKey: .localDisconnect)
            localDisableAll = try fields.decodeStrictOptional(Action.self, forKey: .localDisableAll)
            localQuit = try fields.decodeStrictOptional(Action.self, forKey: .localQuit)
            quit = try fields.decodeStrictOptional(Action.self, forKey: .quit)
            restore = try fields.decodeStrictOptional(Action.self, forKey: .restore)
            reacquire = try fields.decodeStrictOptional(Action.self, forKey: .reacquire)
            runtimeReset = try fields.decodeStrictOptional(Action.self, forKey: .runtimeReset)
            observedReadiness = try fields.decodeStrictOptional(Bool.self, forKey: .observedReadiness) ?? false
            deferAutomaticConnectUntilReady = try fields.decodeStrictOptional(AutomaticConnectReadiness.self, forKey: .deferAutomaticConnectUntilReady)
            refreshAfterSaveRestore = try fields.decodeStrictOptional(Bool.self, forKey: .refreshAfterSaveRestore) ?? false
        }
    }

    /// What the management group offers beside the session and the shortcuts.
    /// Core owns these sheets and windows, and their commands have the same
    /// names in every game.
    public struct Management: Decodable, Hashable, Sendable {
        public struct Sheet: Decodable, Hashable, Sendable {
            /// What this game keeps in a profile, or checks in its diagnostics.
            public let help: String

            private enum CodingKeys: String, CodingKey, CaseIterable { case help }

            public init(from decoder: Decoder) throws {
                help = try decodeStrictContainer(CodingKeys.self, from: decoder).decode(String.self, forKey: .help)
            }
        }

        public struct Diagnostics: Decodable, Hashable, Sendable {
            public let help: String
            /// A read-only diagnostics command while ownership or a
            /// restart-required outcome prevents a trusted live request.
            public let passive: Action?
            private enum CodingKeys: String, CodingKey, CaseIterable { case help, passive }
            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                help = try fields.decode(String.self, forKey: .help)
                passive = try fields.decodeStrictOptional(Action.self, forKey: .passive)
            }
        }

        public struct SaveEditor: Decodable, Hashable, Sendable {
            /// The icon of each domain the Worker reports, by domain ID.
            public let icons: [String: String]

            private enum CodingKeys: String, CodingKey, CaseIterable { case icons }

            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                icons = try fields.decodeStrictOptional([String: String].self, forKey: .icons) ?? [:]
            }
        }

        /// Admission-only legacy v1 declaration. The retired tool is not
        /// exposed to the workbench's runtime or management UI.
        fileprivate struct LegacyFileTransform: Decodable, Hashable, Sendable {
            struct Category: Decodable, Hashable, Sendable {
                let id: String
                let title: String
                let icon: String
                private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, icon }
                init(from decoder: Decoder) throws {
                    let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                    id = try f.decode(String.self, forKey: .id)
                    title = try f.decode(String.self, forKey: .title)
                    icon = try f.decode(String.self, forKey: .icon)
                }
            }

            let labels: String
            let icon: String
            let catalog: String
            let export: String
            let categories: [Category]
            let ruleIcons: [String: String]
            private enum CodingKeys: String, CodingKey, CaseIterable { case labels, icon, catalog, export, categories, ruleIcons }
            init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                labels = try f.decode(String.self, forKey: .labels)
                icon = try f.decode(String.self, forKey: .icon)
                catalog = try f.decode(String.self, forKey: .catalog)
                export = try f.decode(String.self, forKey: .export)
                categories = try f.decode([Category].self, forKey: .categories)
                ruleIcons = try f.decode([String: String].self, forKey: .ruleIcons)
            }
            func key(_ role: String) -> String { labels + role }
            static let roles = ["title", "explanation", "source", "chooseSource", "sourcePrompt", "noSource", "empty",
                                "edited", "reset", "preview", "export", "readFailed", "previewFailed", "exportFailed",
                                "percentMeaning.scale", "percentMeaning.chance", "percentMeaning.discount", "percentRange",
                                "percentLegacyFactor", "previewedRules", "previewExample", "lastExport", "exportedRules"]
        }

        /// Work on the files of a game that is not running, such as preparing its signature.
        public struct Maintenance: Decodable, Hashable, Sendable, Identifiable {
            /// A control of its own: the Worker reports whether there is anything to do.
            public let id: String
            public let title: String
            public let icon: String
            public let action: Action
            /// What the player agrees to before Core sends the action. Without it Core does not ask.
            public let confirm: String?

            private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, icon, action, confirm }

            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try fields.decode(String.self, forKey: .id)
                title = try fields.decode(String.self, forKey: .title)
                icon = try fields.decode(String.self, forKey: .icon)
                action = try fields.decode(Action.self, forKey: .action)
                confirm = try fields.decodeStrictOptional(String.self, forKey: .confirm)
            }
        }

        fileprivate let legacyFileTransform: LegacyFileTransform?
        public let maintenance: [Maintenance]
        public let profiles: Sheet?
        public let diagnostics: Diagnostics?
        public let saveEditor: SaveEditor?

        private enum CodingKeys: String, CodingKey, CaseIterable { case profiles, diagnostics, saveEditor, fileTransform, maintenance }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            legacyFileTransform = try fields.decodeStrictOptional(LegacyFileTransform.self, forKey: .fileTransform)
            maintenance = try fields.decodeStrictOptional([Maintenance].self, forKey: .maintenance) ?? []
            profiles = try fields.decodeStrictOptional(Sheet.self, forKey: .profiles)
            diagnostics = try fields.decodeStrictOptional(Diagnostics.self, forKey: .diagnostics)
            saveEditor = try fields.decodeStrictOptional(SaveEditor.self, forKey: .saveEditor)
        }

        /// The commands each entry needs. `commands.json` declares them like any other.
        fileprivate static let profileCommands = ["list_profiles", "save_profile", "load_profile", "delete_profile", "manage_newer_profile"]
        fileprivate static let saveEditorCommands = [
            "inventory", "open", "target", "query", "detail", "stage", "unstage", "review", "cancel", "apply", "close",
        ].map { "save_editor_" + $0 }
        /// A Save Editor can also replace a damaged save. Without these commands Core does not offer it.
        package static let saveRecoveryCommands = ["save_editor_preview_recovery", "save_editor_confirm_recovery"]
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

    /// The percentages an editor accepts, as the player reads them.
    public struct Percent: Decodable, Hashable, Sendable {
        public enum Meaning: String, Decodable, Hashable, Sendable {
            case relativeScale, cappedScale, coefficientOverride, absoluteProbability, addedPoints
            var fieldMeaning: TrainerPercentField.Meaning {
                switch self {
                case .relativeScale: .relativeScale
                case .cappedScale: .cappedScale
                case .coefficientOverride: .coefficientOverride
                case .absoluteProbability: .absoluteProbability
                case .addedPoints: .addedPoints
                }
            }
        }
        public let meaning: Meaning
        public let minimum: Double
        public let maximum: Double
        public let step: Double?
        /// The command and the state carry 1.5 for 150%, not 150.
        public let factor: Bool
        /// What an emptied field sends, in the unit of the command.
        public let reset: Double?
        public let resetsToNative: Bool

        private enum CodingKeys: String, CodingKey, CaseIterable { case minimum, maximum, step, factor, reset, meaning }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            meaning = try fields.decodeStrictOptional(Meaning.self, forKey: .meaning) ?? .relativeScale
            minimum = try fields.decode(Double.self, forKey: .minimum)
            maximum = try fields.decode(Double.self, forKey: .maximum)
            step = fields.contains(.step) ? try fields.decodeIfPresent(Double.self, forKey: .step) : 1
            factor = try fields.decodeStrictOptional(Bool.self, forKey: .factor) ?? false
            reset = try fields.decodeIfPresent(Double.self, forKey: .reset)
            resetsToNative = fields.contains(.reset) && reset == nil
        }

        /// The percentage editor of every game page. It computes in Decimal, so it
        /// cannot hold every Double: nil for a declaration it would have to change.
        var editor: TrainerPercentField? {
            func exact(_ value: Double) -> Decimal? {
                Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")).flatMap { Double("\($0)") == value ? $0 : nil }
            }
            let increment = step.flatMap(exact)
            guard let lowest = exact(minimum), let highest = exact(maximum), lowest <= highest,
                  step == nil || increment.map({ $0 > 0 }) == true else { return nil }
            return TrainerPercentField(meaning.fieldMeaning, encodedAs: factor ? .factor : .percentage, basis: "declared by the pack",
                                       percent: lowest ... highest, step: increment)
        }
    }

    /// A number card. Without `edit` it only shows a reading.
    public struct Metric: Decodable, Hashable, Sendable, Identifiable {
        public enum Style: String, Decodable, Sendable {
            case count
            /// A current value and its maximum. `edit` changes the current value.
            case vital
            /// A multiplier, always with an `edit`.
            case percent
            case stat
            case clock
        }
        public enum Unit: String, Decodable, Hashable, Sendable { case count, seconds, perSecond }

        public struct Relative: Decodable, Hashable, Sendable {
            public let measurement: String
            public let resetTitle: String
            public let clearTitle: String
            public let clear: Lock
            private enum CodingKeys: String, CodingKey, CaseIterable { case measurement, resetTitle, clearTitle, clear }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                measurement = try f.decode(String.self, forKey: .measurement)
                resetTitle = try f.decode(String.self, forKey: .resetTitle)
                clearTitle = try f.decode(String.self, forKey: .clearTitle)
                clear = try f.decode(Lock.self, forKey: .clear)
            }
        }

        public struct Edit: Decodable, Hashable, Sendable {
            public enum Bounds: Hashable, Sendable { case count(Count), percent(Percent) }

            /// Optional module-owned feedback for a requested percentage and its
            /// exact acknowledgement. Each key carries [declared title, percentage].
            public struct ReceiptFeedback: Decodable, Hashable, Sendable {
                public let waiting: String
                public let saved: String
                public let applied: String
                private enum CodingKeys: String, CodingKey, CaseIterable { case waiting, saved, applied }
                public init(from decoder: Decoder) throws {
                    let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                    waiting = try fields.decode(String.self, forKey: .waiting)
                    saved = try fields.decode(String.self, forKey: .saved)
                    applied = try fields.decode(String.self, forKey: .applied)
                }
            }

            public let bounds: Bounds
            public let action: Action
            public let receiptFeedback: ReceiptFeedback?

            private enum CodingKeys: String, CodingKey, CaseIterable { case count, percent, action, receiptFeedback }

            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                if let percent = try fields.decodeStrictOptional(Percent.self, forKey: .percent) {
                    guard !fields.contains(.count) else { throw unknown("count next to percent", in: decoder) }
                    bounds = .percent(percent)
                } else {
                    bounds = .count(try fields.decode(Count.self, forKey: .count))
                }
                action = try fields.decode(Action.self, forKey: .action)
                receiptFeedback = try fields.decodeStrictOptional(ReceiptFeedback.self, forKey: .receiptFeedback)
                if receiptFeedback != nil, case .count = bounds {
                    throw unknown("metric receipt feedback needs percentage bounds", in: decoder)
                }
            }
        }

        public struct MaximumEdit: Decodable, Hashable, Sendable {
            public let id: String
            public let count: Count
            public let action: Action
            /// The second field has its own search entry when the pack names it.
            public let title: String?
            public let help: String?
            public let searchTerms: [String]
            private enum CodingKeys: String, CodingKey, CaseIterable { case id, count, action, title, help, searchTerms }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try f.decode(String.self, forKey: .id)
                count = try f.decode(Count.self, forKey: .count)
                action = try f.decode(Action.self, forKey: .action)
                title = try f.decodeStrictOptional(String.self, forKey: .title)
                help = try f.decodeStrictOptional(String.self, forKey: .help)
                searchTerms = try f.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
            }
        }

        public struct Lock: Decodable, Hashable, Sendable {
            public let id: String
            public let action: Action
            private enum CodingKeys: String, CodingKey, CaseIterable { case id, action }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try f.decode(String.self, forKey: .id)
                action = try f.decode(Action.self, forKey: .action)
            }
        }

        public let id: String
        public let maximumEdit: MaximumEdit?
        public let lock: Lock?
        public let style: Style
        public let unit: Unit?
        public let relative: Relative?
        public let resetTitle: String?
        public let title: String
        /// Only for the percent style: the lock button of another card has its own help.
        public let help: String?
        public let icon: String
        public let tint: String?
        public let edit: Edit?
        /// The switch this card's lock button repeats.
        public let feature: String?
        /// Other words the player may search for.
        public let searchTerms: [String]

        private enum CodingKeys: String, CodingKey, CaseIterable { case id, style, title, help, icon, tint, edit, feature, maximumEdit, lock, searchTerms, unit, relative, resetTitle }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            maximumEdit = try fields.decodeStrictOptional(MaximumEdit.self, forKey: .maximumEdit)
            lock = try fields.decodeStrictOptional(Lock.self, forKey: .lock)
            style = try fields.decodeStrictOptional(Style.self, forKey: .style) ?? .count
            unit = try fields.decodeStrictOptional(Unit.self, forKey: .unit)
            relative = try fields.decodeStrictOptional(Relative.self, forKey: .relative)
            resetTitle = try fields.decodeStrictOptional(String.self, forKey: .resetTitle)
            title = try fields.decode(String.self, forKey: .title)
            help = try fields.decodeStrictOptional(String.self, forKey: .help)
            icon = try fields.decode(String.self, forKey: .icon)
            tint = try fields.decodeStrictOptional(String.self, forKey: .tint)
            edit = try fields.decodeStrictOptional(Edit.self, forKey: .edit)
            feature = try fields.decodeStrictOptional(String.self, forKey: .feature)
            searchTerms = try fields.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
        }
    }

    /// What the player sets before an action is sent. It is a control of its
    /// own: the Worker reports its choices or its number under its ID.
    public struct Input: Decodable, Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable { case choice, number(Count) }

        public let kind: Kind
        public let id: String
        public let title: String
        public let param: String
        /// List the choices by their names in the player's language, not as the Worker does.
        public let sorted: Bool
        /// An earlier choice in the same editor owns this input's variants.
        public let dependsOn: String?
        /// The Worker may explicitly omit this input from an action.
        public let optional: Bool
        /// Keep a local choice. A dependent input can reconcile an ordered
        /// option; a top-level input requires a reported selectionOwner.
        public let retainChoice: Bool
        /// Several editors may deliberately share one local choice preference.
        public let preference: String?
        var retainsOwnerChoice: Bool { retainChoice && dependsOn == nil && kind == .choice }
        var preferenceKey: String { retainsOwnerChoice ? "owner:" + id : preference ?? id }

        private enum CodingKeys: String, CodingKey, CaseIterable { case kind, id, title, param, count, sorted, dependsOn, optional, retainChoice, preference }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decode(String.self, forKey: .title)
            param = try fields.decode(String.self, forKey: .param)
            sorted = try fields.decodeStrictOptional(Bool.self, forKey: .sorted) ?? false
            dependsOn = try fields.decodeStrictOptional(String.self, forKey: .dependsOn)
            optional = try fields.decodeStrictOptional(Bool.self, forKey: .optional) ?? false
            retainChoice = try fields.decodeStrictOptional(Bool.self, forKey: .retainChoice) ?? false
            preference = try fields.decodeStrictOptional(String.self, forKey: .preference)
            switch try fields.decode(String.self, forKey: .kind) {
            case "choice":
                guard !fields.contains(.count) else { throw unknown("count for choice", in: decoder) }
                kind = .choice
            case "number":
                guard !fields.contains(.sorted) else { throw unknown("sorted for number", in: decoder) }
                kind = .number(try fields.decode(Count.self, forKey: .count))
            case let other: throw unknown("input kind \(other)", in: decoder)
            }
        }
    }

    public struct Multiplier: Decodable, Hashable, Sendable {
        public let id: String
        public let percent: Percent
        public let preset: Double
        public let resetTitle: String?
        public let action: Action
        /// The rate field can be found independently from its paired switch.
        public let title: String?
        public let help: String?
        public let searchTerms: [String]
        private enum CodingKeys: String, CodingKey, CaseIterable { case id, percent, preset, resetTitle, action, title, help, searchTerms }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try f.decode(String.self, forKey: .id)
            percent = try f.decode(Percent.self, forKey: .percent)
            preset = try f.decode(Double.self, forKey: .preset)
            resetTitle = try f.decodeStrictOptional(String.self, forKey: .resetTitle)
            action = try f.decode(Action.self, forKey: .action)
            title = try f.decodeStrictOptional(String.self, forKey: .title)
            help = try f.decodeStrictOptional(String.self, forKey: .help)
            searchTerms = try f.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
        }
    }
    public struct Confirmation: Decodable, Hashable, Sendable {
        public let title: String
        public let message: String
        private enum CodingKeys: String, CodingKey, CaseIterable { case title, message }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            title = try f.decode(String.self, forKey: .title)
            message = try f.decode(String.self, forKey: .message)
        }
    }
    public struct PairedAction: Decodable, Hashable, Sendable {
        public let id: String
        public let button: String
        public let action: Action
        public let help: String?
        public let shortcut: Bool
        public let shortcutTitle: String?
        private enum CodingKeys: String, CodingKey, CaseIterable { case id, button, action, help, shortcut, shortcutTitle }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try f.decode(String.self, forKey: .id)
            button = try f.decode(String.self, forKey: .button)
            action = try f.decode(Action.self, forKey: .action)
            help = try f.decodeStrictOptional(String.self, forKey: .help)
            shortcut = try f.decodeStrictOptional(Bool.self, forKey: .shortcut) ?? false
            shortcutTitle = try f.decodeStrictOptional(String.self, forKey: .shortcutTitle)
        }
    }

    public struct Row: Decodable, Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case toggle
            /// One request, with the title of its button.
            case action(button: String, inputs: [Input])
            /// A choice that is sent as soon as it is picked.
            case select
            /// A percentage that replaces the game's own until it is cleared.
            case percent(Percent)
            /// The game's speed, as a factor.
            case speed
        }

        public let kind: Kind
        public let id: String
        public let title: String
        public let help: String?
        public let icon: String
        public let action: Action
        /// Core assigns a global shortcut, which the player can change.
        public let shortcut: Bool
        /// An action that takes something away.
        public let destructive: Bool
        /// Keep valid action inputs for another invocation against the same owner.
        public let retainsSelection: Bool
        /// Repeated runtime one-shots may join their existing serial action queue.
        public let repeatable: Bool
        /// The Worker explicitly marks which selected option is repeatable.
        public let repeatableChoice: String?
        /// For a select: list the choices by name, as for an input.
        public let sorted: Bool
        /// Other words the player may search for.
        public let searchTerms: [String]

        public let speedPercent: Percent?
        public let multiplier: Multiplier?
        public let confirmation: Confirmation?
        public let pairedAction: PairedAction?
        /// Only editor actions have a named subject and adjustment review.
        public let subjectInput: String?
        public let confirmAdjustment: String?
        public let changedInputs: [String]?

        /// The native compact row: one or two option switches, then a picker.
        public let options: [Row]?

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case kind, id, title, help, icon, action, button, inputs, percent, shortcut, destructive, sorted, searchTerms, multiplier, confirmation, pairedAction, retainsSelection, options, repeatable, repeatableChoice
        }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decode(String.self, forKey: .title)
            help = try fields.decodeStrictOptional(String.self, forKey: .help)
            icon = try fields.decode(String.self, forKey: .icon)
            action = try fields.decode(Action.self, forKey: .action)
            shortcut = try fields.decodeStrictOptional(Bool.self, forKey: .shortcut) ?? false
            destructive = try fields.decodeStrictOptional(Bool.self, forKey: .destructive) ?? false
            retainsSelection = try fields.decodeStrictOptional(Bool.self, forKey: .retainsSelection) ?? false
            repeatable = try fields.decodeStrictOptional(Bool.self, forKey: .repeatable) ?? false
            repeatableChoice = try fields.decodeStrictOptional(String.self, forKey: .repeatableChoice)
            sorted = try fields.decodeStrictOptional(Bool.self, forKey: .sorted) ?? false
            searchTerms = try fields.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
            subjectInput = nil
            confirmAdjustment = nil
            changedInputs = nil
            let name = try fields.decode(String.self, forKey: .kind)
            speedPercent = name == "speed" ? try fields.decodeStrictOptional(Percent.self, forKey: .percent) : nil
            multiplier = name == "toggle" ? try fields.decodeStrictOptional(Multiplier.self, forKey: .multiplier) : nil
            confirmation = name == "action" ? try fields.decodeStrictOptional(Confirmation.self, forKey: .confirmation) : nil
            pairedAction = name == "percent" ? try fields.decodeStrictOptional(PairedAction.self, forKey: .pairedAction) : nil
            options = name == "toggle" ? try fields.decodeStrictOptional([Row].self, forKey: .options) : nil
            let own: Set<CodingKeys>
            switch name {
            case "toggle":
                own = [.shortcut, .multiplier, .options]
                kind = .toggle
            case "action":
                own = [.button, .inputs, .shortcut, .destructive, .confirmation, .retainsSelection, .repeatable, .repeatableChoice]
                kind = .action(button: try fields.decode(String.self, forKey: .button),
                               inputs: try fields.decodeStrictOptional([Input].self, forKey: .inputs) ?? [])
            case "select":
                own = [.sorted]
                kind = .select
            case "percent":
                own = [.percent, .pairedAction]
                kind = .percent(try fields.decode(Percent.self, forKey: .percent))
            case "speed":
                own = [.percent]
                kind = .speed
            default: throw unknown("row kind \(name)", in: decoder)
            }
            let allowed = own.union([.kind, .id, .title, .help, .icon, .action, .searchTerms])
            if let extra = fields.allKeys.first(where: { !allowed.contains($0) }) {
                throw unknown("\(extra.rawValue) for \(name)", in: decoder)
            }
        }

        public var inputs: [Input] { if case .action(_, let inputs) = kind { inputs } else { [] } }

        fileprivate init(editor: ChoiceEditor, action: ChoiceEditor.Operation) {
            kind = .action(button: action.button, inputs: editor.inputs.filter { action.inputIDs.contains($0.id) })
            id = action.id
            title = action.button
            help = action.help
            icon = editor.icon
            self.action = action.action
            shortcut = false
            destructive = action.destructive
            retainsSelection = false
            repeatable = action.repeatable
            repeatableChoice = nil
            sorted = false
            searchTerms = action.searchTerms
            speedPercent = nil
            multiplier = nil
            confirmation = action.confirmation
            pairedAction = nil
            options = nil
            subjectInput = action.subject
            confirmAdjustment = action.confirmAdjustment
            changedInputs = action.changes
        }
    }

    /// A bounded, shared selection and its edits; each operation consumes only
    /// its declared inputs. Worker receipts, not game-specific Core rules,
    /// determine the available subjects and dependent field values.
    public struct ChoiceEditor: Decodable, Hashable, Sendable, Identifiable {
        /// The input and action IDs that belong together. Core derives every width from what a row holds.
        public struct Layout: Decodable, Hashable, Sendable {
            /// Inputs on the title's line.
            public let header: [String]
            public let rows: [[String]]
            /// The initial subject of a settings header shared by independent operations.
            public let settingsSubject: String?
            /// Confirm before using a changed set of header values when pressing another subject's action.
            public let confirmSettingsChange: Bool
            private enum CodingKeys: String, CodingKey, CaseIterable { case header, rows, settingsSubject, confirmSettingsChange }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                header = try f.decodeStrictOptional([String].self, forKey: .header) ?? []
                rows = try f.decode([[String]].self, forKey: .rows)
                settingsSubject = try f.decodeStrictOptional(String.self, forKey: .settingsSubject)
                confirmSettingsChange = try f.decodeStrictOptional(Bool.self, forKey: .confirmSettingsChange) ?? false
            }
        }

        /// What stays together when a line wraps.
        package enum Part: Hashable, Sendable, Identifiable {
            /// An input, an action that reads it, and the actions that edit only this input.
            case input(Input, reader: Row, actions: [Row])
            case action(Row)

            package var id: String {
                switch self {
                case .input(let input, _, _): input.id
                case .action(let row): row.id
                }
            }
        }

        public struct Operation: Decodable, Hashable, Sendable {
            public let id: String
            public let button: String
            public let help: String?
            public let action: Action
            public let inputIDs: [String]
            public let subject: String
            public let destructive: Bool
            public let confirmation: Confirmation?
            public let confirmAdjustment: String?
            public let changes: [String]
            public let repeatable: Bool
            public let searchTerms: [String]
            private enum CodingKeys: String, CodingKey, CaseIterable {
                case id, button, help, action, inputIDs, subject, destructive, confirmation, confirmAdjustment, changes, repeatable, searchTerms
            }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try f.decode(String.self, forKey: .id)
                button = try f.decode(String.self, forKey: .button)
                help = try f.decodeStrictOptional(String.self, forKey: .help)
                action = try f.decode(Action.self, forKey: .action)
                inputIDs = try f.decode([String].self, forKey: .inputIDs)
                subject = try f.decode(String.self, forKey: .subject)
                destructive = try f.decodeStrictOptional(Bool.self, forKey: .destructive) ?? false
                confirmation = try f.decodeStrictOptional(Confirmation.self, forKey: .confirmation)
                confirmAdjustment = try f.decodeStrictOptional(String.self, forKey: .confirmAdjustment)
                changes = try f.decodeStrictOptional([String].self, forKey: .changes) ?? []
                repeatable = try f.decodeStrictOptional(Bool.self, forKey: .repeatable) ?? false
                searchTerms = try f.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
            }
        }

        public let id: String
        public let title: String
        public let icon: String
        public let searchInput: String?
        public let searchTerms: [String]
        public let inputs: [Input]
        public let actions: [Operation]
        public let layout: Layout
        private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, icon, searchInput, inputs, actions, layout, searchTerms }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try f.decode(String.self, forKey: .id)
            title = try f.decode(String.self, forKey: .title)
            icon = try f.decode(String.self, forKey: .icon)
            searchInput = try f.decodeStrictOptional(String.self, forKey: .searchInput)
            searchTerms = try f.decodeStrictOptional([String].self, forKey: .searchTerms) ?? []
            inputs = try f.decode([Input].self, forKey: .inputs)
            actions = try f.decode([Operation].self, forKey: .actions)
            layout = try f.decode(Layout.self, forKey: .layout)
        }
        public var rows: [Row] { actions.map { Row(editor: self, action: $0) } }
        package var headerParts: [Part] { parts(layout.header) }
        package var lineParts: [[Part]] { lineParts(for: nil) }

        /// A shared input may be read by several actions, including actions of different subjects.
        func reader(of input: Input, subject: String?) -> Row? {
            let readers = rows.filter { $0.inputs.contains(input) }
            return readers.first { $0.subjectInput == subject } ?? readers.first
        }

        package func headerParts(for subject: String) -> [Part] {
            var slots: [String: Int] = [:]
            var header: [Part] = []
            for part in parts(layout.header, subject: subject) {
                guard case .input(let input, let reader, _) = part else { continue }
                if let index = slots[input.param] {
                    if reader.subjectInput == subject { header[index] = part }
                } else {
                    slots[input.param] = header.count
                    header.append(part)
                }
            }
            return header
        }

        package func lineParts(for subject: String?) -> [[Part]] {
            layout.rows.map { parts($0, subject: subject) }
        }

        private func parts(_ ids: [String], subject: String? = nil) -> [Part] {
            let operations = rows
            var result: [Part] = []
            for id in ids {
                if let input = inputs.first(where: { $0.id == id }),
                   let reader = self.reader(of: input, subject: subject) {
                    result.append(.input(input, reader: reader, actions: []))
                } else if let row = operations.first(where: { $0.id == id }) {
                    if case .input(let input, let reader, let actions)? = result.last, row.changedInputs == [input.id] {
                        result[result.count - 1] = .input(input, reader: reader, actions: actions + [row])
                    } else { result.append(.action(row)) }
                }
            }
            return result
        }
    }

    /// A catalog lies outside the complete state reports: it is either a
    /// sealed pack resource or the current version of a Worker-owned catalog.
    public struct ResourceCatalog: Decodable, Hashable, Sendable {
        public struct Category: Decodable, Hashable, Sendable {
            public let id: String
            public let names: [String: String]
            private enum CodingKeys: String, CodingKey, CaseIterable { case id, names }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try f.decode(String.self, forKey: .id)
                names = try f.decode([String: String].self, forKey: .names)
            }
        }
        public struct Item: Decodable, Hashable, Sendable, Identifiable {
            public let id: String
            public let group: String
            public let names: [String: String]
            public let descriptions: [String: String]?
            public let icon: String?
            public let params: [String: Constant]
            private enum CodingKeys: String, CodingKey, CaseIterable { case id, group, names, descriptions, icon, params }
            public init(from decoder: Decoder) throws {
                let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
                id = try f.decode(String.self, forKey: .id)
                group = try f.decode(String.self, forKey: .group)
                names = try f.decode([String: String].self, forKey: .names)
                descriptions = try f.decodeStrictOptional([String: String].self, forKey: .descriptions)
                icon = try f.decodeStrictOptional(String.self, forKey: .icon)
                params = try f.decode([String: Constant].self, forKey: .params)
            }
        }
        public let groups: [Category]
        public let items: [Item]
        private enum CodingKeys: String, CodingKey, CaseIterable { case groups, items }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            groups = try f.decode([Category].self, forKey: .groups)
            items = try f.decode([Item].self, forKey: .items)
        }

        private static func parameterTokensAreExact(_ data: Data) throws -> Bool {
            // If every number in the catalog is an integer token, every
            // parameter is exact without building a node for every JSON value.
            // Use the indexed path for other numbers and detailed parse errors.
            if let tokens = try? TrainerJSON.numberTokens(with: data, rejectTrailingCommas: true),
               tokens.allSatisfy({ Int($0) != nil }) { return true }

            let (index, ranges) = try TrainerJSON.indexEncodedNumbers(data, uniqueKeys: true)
            for case .object(let fields) in index.nodes {
                guard let field = fields["params"], case .object(let params) = index.nodes[field] else { continue }
                for slot in params.values {
                    guard case .number(let ordinal) = index.nodes[slot] else { continue }
                    let range = ranges[ordinal]
                    let token = String(decoding: data.dropFirst(range.lowerBound).prefix(range.count), as: UTF8.self)
                    if Int(token) == nil { return false }
                }
            }
            return true
        }

        static func validated(_ data: Data, editor: ResourceEditor) throws -> Self {
            func require(_ valid: Bool, _ detail: String) throws {
                if !valid { throw GamePackValidationError.invalidField("Pack resource catalog \(editor.id): \(detail).") }
            }
            try require(!data.contains(0) && String(data: data, encoding: .utf8) != nil, "must be UTF-8 JSON")
            let exact: Bool
            do {
                _ = try JSONSerialization.jsonObject(with: data)
                exact = try parameterTokensAreExact(data)
            } catch { throw GamePackValidationError.invalidField("Pack resource catalog \(editor.id) is malformed: \(error).") }
            try require(exact, "parameters must use exact integer tokens")
            let catalog: Self
            do { catalog = try JSONDecoder().decode(Self.self, from: data) }
            catch { throw GamePackValidationError.invalidField("Pack resource catalog \(editor.id) is malformed: \(error).") }
            func names(_ values: [String: String]) -> Bool {
                Set(values.keys) == ["en", "zh-CN"] && values.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            let groups = Set(catalog.groups.map(\.id)), items = Set(catalog.items.map(\.id))
            try require(!catalog.items.isEmpty && !catalog.groups.isEmpty, "no items or groups")
            try require(groups.count == catalog.groups.count && catalog.groups.allSatisfy { !$0.id.isEmpty && names($0.names) }, "invalid or duplicate group IDs")
            try require(items.count == catalog.items.count && catalog.items.allSatisfy { !$0.id.isEmpty }, "duplicate or empty item IDs")
            try require(Set(catalog.items.map(\.group)) == groups, "unknown or unused group")
            try require(catalog.items.allSatisfy { names($0.names) && ($0.descriptions.map(names) ?? true) }, "item display text needs both languages")
            try require(catalog.items.allSatisfy { $0.icon.map { TrainerSemanticIcon(rawValue: $0) != nil } ?? true }, "unknown item icon")
            try require(Set(catalog.items.map(\.params)).count == catalog.items.count, "duplicate native item addresses")
            for item in catalog.items {
                try require(!item.params.isEmpty && item.params.keys.allSatisfy { !$0.isEmpty }, "invalid native item parameters")
                for action in [editor.action, editor.lock].compactMap({ $0 }) {
                    for request in [action.live, action.offline].compactMap({ $0 }) {
                        let occupied = Set(request.params.keys).union([request.valueParam].compactMap { $0 })
                        try require(occupied.isDisjoint(with: item.params.keys), "item parameters overlap the action")
                    }
                }
            }
            if let initial = editor.initialItem, editor.catalog != nil { try require(items.contains(initial), "unknown initial item") }
            return catalog
        }
    }

    public struct ResourceEditor: Decodable, Hashable, Sendable {
        public let id: String
        public let title: String
        public let icon: String
        /// Omitted for a versioned catalog reported by the Worker.
        public let catalog: String?
        public let initialItem: String?
        public let count: Count
        public let action: Action
        public let lock: Action?
        public let refresh: Action?
        public let preferReported: Bool
        public let lockedText: String?
        private enum CodingKeys: String, CodingKey, CaseIterable {
            case id, title, icon, catalog, initialItem, count, action, lock, refresh, preferReported, lockedText
        }
        public init(from decoder: Decoder) throws {
            let f = try decodeStrictContainer(CodingKeys.self, from: decoder)
            id = try f.decode(String.self, forKey: .id)
            title = try f.decode(String.self, forKey: .title)
            icon = try f.decode(String.self, forKey: .icon)
            catalog = try f.decodeStrictOptional(String.self, forKey: .catalog)
            initialItem = try f.decodeStrictOptional(String.self, forKey: .initialItem)
            count = try f.decode(Count.self, forKey: .count)
            action = try f.decode(Action.self, forKey: .action)
            lock = try f.decodeStrictOptional(Action.self, forKey: .lock)
            refresh = try f.decodeStrictOptional(Action.self, forKey: .refresh)
            preferReported = try f.decodeStrictOptional(Bool.self, forKey: .preferReported) ?? false
            lockedText = try f.decodeStrictOptional(String.self, forKey: .lockedText)
        }
    }

    public enum Group: Decodable, Hashable, Sendable {
        /// `collapsed` cards show one row until the player expands their section.
        case metrics([Metric], collapsed: Bool, columns: Int)
        case rows([Row])
        /// A panel with a search field for one action. The last input is the
        /// searched item; the inputs before it are settings.
        case acquisition(Row)
        case resourceEditor(ResourceEditor)
        case editor(ChoiceEditor)
        /// The Host's own management actions for this game.
        case management

        private enum CodingKeys: String, CodingKey, CaseIterable { case kind, metrics, collapsed, rows, row, columns, editor }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            let kind = try fields.decode(String.self, forKey: .kind)
            let allowed: Set<CodingKeys>
            switch kind {
            case "metrics":
                allowed = [.kind, .metrics, .collapsed, .columns]
                self = .metrics(try fields.decode([Metric].self, forKey: .metrics),
                                collapsed: try fields.decodeStrictOptional(Bool.self, forKey: .collapsed) ?? false,
                                columns: try fields.decodeStrictOptional(Int.self, forKey: .columns) ?? 4)
            case "rows":
                allowed = [.kind, .rows]
                self = .rows(try fields.decode([Row].self, forKey: .rows))
            case "acquisition":
                allowed = [.kind, .row]
                self = .acquisition(try fields.decode(Row.self, forKey: .row))
            case "resourceEditor":
                allowed = [.kind, .editor]
                self = .resourceEditor(try fields.decode(ResourceEditor.self, forKey: .editor))
            case "editor":
                allowed = [.kind, .editor]
                self = .editor(try fields.decode(ChoiceEditor.self, forKey: .editor))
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
            groups = try fields.decode([Group].self, forKey: .groups).reduce(into: []) { groups, group in
                // Consecutive collapsed cards continue the grid before them.
                // The width decides which cards show; the first group's column
                // count governs the whole grid. Invalid groups stay for `check`.
                if case .metrics(let more, collapsed: true, let moreColumns) = group, !more.isEmpty, (1...5).contains(moreColumns),
                   case .metrics(let first, _, let columns)? = groups.last, !first.isEmpty, (1...5).contains(columns) {
                    groups[groups.count - 1] = .metrics(first + more, collapsed: true, columns: columns)
                } else {
                    groups.append(group)
                }
            }
        }

        public var isExpandable: Bool {
            groups.contains { if case .metrics(_, true, _) = $0 { true } else { false } }
        }
    }

    /// What saved Profiles need to know about earlier shortcut names and defaults.
    public struct Shortcuts: Decodable, Hashable, Sendable {
        /// Released packs declare these three. Core checks them and otherwise ignores
        /// them: the page alone orders the defaults, and nothing is stored outside Profiles.
        public let slots: [String?]?
        public let storageVersion: Int?
        public let actionPrefix: String?
        public let aliases: [String: String]
        public let retired: [String]
        /// Frozen defaults in old unversioned Profile snapshots (not new layout allocation).
        public struct Chord: Decodable, Hashable, Sendable {
            public let keyCode: UInt32
            public let modifiers: UInt32
            public let keyLabel: String

            private enum CodingKeys: String, CodingKey, CaseIterable { case keyCode, modifiers, keyLabel }
            public init(from decoder: Decoder) throws {
                let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
                keyCode = try fields.decode(UInt32.self, forKey: .keyCode)
                modifiers = try fields.decode(UInt32.self, forKey: .modifiers)
                keyLabel = try fields.decode(String.self, forKey: .keyLabel)
            }
        }
        public let legacyProfileDefaults: [[String: Chord]]
        public enum SpeedPrecision: String, Decodable, Hashable, Sendable { case float32 }
        public let speedPrecision: SpeedPrecision?

        private enum CodingKeys: String, CodingKey, CaseIterable { case slots, storageVersion, actionPrefix, aliases, retired, legacyProfileDefaults, speedPrecision }

        public init(from decoder: Decoder) throws {
            let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
            slots = try fields.decodeStrictOptional([String?].self, forKey: .slots)
            storageVersion = try fields.decodeStrictOptional(Int.self, forKey: .storageVersion)
            actionPrefix = try fields.decodeStrictOptional(String.self, forKey: .actionPrefix)
            aliases = try fields.decodeStrictOptional([String: String].self, forKey: .aliases) ?? [:]
            retired = try fields.decodeStrictOptional([String].self, forKey: .retired) ?? []
            legacyProfileDefaults = try fields.decodeStrictOptional([[String: Chord]].self, forKey: .legacyProfileDefaults) ?? []
            speedPrecision = try fields.decodeStrictOptional(SpeedPrecision.self, forKey: .speedPrecision)
        }
    }

    public let workbenchVersion: Int
    public let session: Session
    public let management: Management?
    public let sections: [Section]
    public let shortcuts: Shortcuts?
    private var catalogs: [String: ResourceCatalog] = [:]
    private var usesSharedControlText = false

    public func catalog(for editor: ResourceEditor) -> ResourceCatalog? { catalogs[editor.id] }
    public var resourceEditors: [ResourceEditor] {
        sections.flatMap(\.groups).compactMap { if case .resourceEditor(let editor) = $0 { editor } else { nil } }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case workbenchVersion, session, management, sections, shortcuts }

    public init(from decoder: Decoder) throws {
        let fields = try decodeStrictContainer(CodingKeys.self, from: decoder)
        workbenchVersion = try fields.decode(Int.self, forKey: .workbenchVersion)
        session = try fields.decode(Session.self, forKey: .session)
        management = try fields.decodeStrictOptional(Management.self, forKey: .management)
        sections = try fields.decode([Section].self, forKey: .sections)
        shortcuts = try fields.decodeStrictOptional(Shortcuts.self, forKey: .shortcuts)
    }

    /// Every row in the order the player sees them, an acquisition's too.
    public var rows: [Row] {
        sections.flatMap(\.groups).flatMap { group -> [Row] in
            switch group {
            case .rows(let rows): rows.flatMap { [$0] + ($0.options ?? []) }
            case .acquisition(let row): [row]
            case .editor(let editor): editor.rows
            case .metrics, .management, .resourceEditor: []
            }
        }
    }

    public var editors: [ChoiceEditor] {
        sections.flatMap(\.groups).compactMap { group in
            if case .editor(let editor) = group { return editor }; return nil
        }
    }

    public var toggles: [Row] { rows.filter { $0.kind == .toggle } }
    public var speed: Row? { rows.first { $0.kind == .speed } }

    /// Core's own shortcuts, saved next to those of the rows, and a name that earlier versions of Core reserved.
    public enum ReservedShortcut: String, CaseIterable, Sendable {
        case decreaseGameSpeed, increaseGameSpeed, disableAll, layoutVersion
    }
}

extension GamePackWorkbench.Row.Kind {
    fileprivate var sendsValue: Bool { if case .action = self { false } else { true } }
}

private func unknown(_ what: String, in decoder: Decoder) -> DecodingError {
    .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown workbench \(what)"))
}

// MARK: - Validation

extension GamePackWorkbench {
    /// New common control names and verbs form a versioned presentation contract.
    static let sharedControlTexts: Set<String> = [
        "host.control.health", "host.control.gold", "host.control.infiniteHealth", "host.control.invincibility",
        "host.control.infiniteAmmo", "host.control.infiniteGold",
        "host.control.oneHitKill", "host.control.movementSpeed", "host.control.attackSpeed",
        "host.control.gameSpeed", "host.control.enemyProjectileSpeed", "host.control.enemyHealthMultiplier",
        "host.control.damageMultiplier", "host.control.goldGainMultiplier", "host.control.progression",
        "host.control.prepareDebugSignature", "host.control.restoreOriginalSignature", "host.control.stealthMode",
        "host.control.generate", "host.control.acquire", "host.control.remove",
        "host.control.reset", "host.control.apply", "host.control.unlock", "host.control.unlockAllCharacters",
        "host.control.discover", "host.control.clear", "host.control.open",
        "host.control.level", "host.control.rarity", "host.control.category", "host.control.entry",
        "host.control.character", "host.control.setLevel", "host.control.setRarity",
        "host.control.expireNow", "host.control.ownedItems", "host.control.currentEquipment",
        "host.control.refreshShop",
        "host.refresh", "host.cancel",
    ]

    /// The only Host texts a pack may name. Every other Host key stays free to change.
    public static let hostTexts = Set(["host.section.values", "host.section.common", "host.section.management"])
        .union(sharedControlTexts)

    /// The emitter and loader admit the same declaration and derive its actual capabilities.
    static func readDeclaration(path: String, id: String, resources: [String], commands: Set<String>,
                                prefix: String, resource: (String) throws -> Data) throws -> GamePackWorkbench {
        var texts: Set<String>?
        for language in ["en", "zh-CN"] {
            let table = "\(id).\(language).json"
            guard resources.contains(table) else {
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
        return try validated(resource(path), commands: commands, prefix: prefix, texts: texts ?? [])
    }

    /// Read the declaration of a pack whose files already match its manifest.
    static func load(for manifest: GamePackManifest, resource: (String) throws -> Data) throws -> GamePackWorkbench? {
        guard let path = manifest.capabilities.workbench else { return nil }
        var workbench = try readDeclaration(path: path, id: manifest.id, resources: manifest.resources,
                                            commands: Set(manifest.commands.map(\.name)),
                                            prefix: manifest.capabilities.presentationKeyPrefix, resource: resource)
        guard Set(workbench.requiredCoreCapabilities).isSubset(of: Set(manifest.requiredCoreCapabilities)) else {
            throw GamePackValidationError.invalidField("Pack manifest omits a capability used by its workbench.")
        }
        try workbench.checkSessionAvailability(commands: manifest.commands,
                                               resetsSettingsOnQuit: !manifest.capabilities.quitResetSettingsPaths.isEmpty)
        // The Host starts a Worker on quit for these paths, and only `quit` tells it why.
        guard manifest.capabilities.quitResetSettingsPaths.isEmpty || workbench.session.quit != nil else {
            throw GamePackValidationError.invalidField("Pack workbench: quitResetSettingsPaths needs session.quit.")
        }
        guard workbench.management?.saveEditor == nil || manifest.saveManagement != nil else {
            throw GamePackValidationError.invalidField("Pack workbench: management.saveEditor needs saveManagement.")
        }
        for editor in workbench.resourceEditors {
            guard let catalog = editor.catalog else { continue }
            guard manifest.resources.contains(catalog) else {
                throw GamePackValidationError.invalidField("Pack resource catalog \(editor.id) is not declared.")
            }
            workbench.catalogs[editor.id] = try ResourceCatalog.validated(resource(catalog), editor: editor)
        }
        return workbench
    }

    /// A live pack must retain an admissible observation and local release
    /// route when its ordinary game-side commands cannot be trusted. An
    /// offline-only workbench has no live route to release.
    private func checkSessionAvailability(commands: [TrainerCommandRule], resetsSettingsOnQuit: Bool) throws {
        let rules = Dictionary(uniqueKeysWithValues: commands.map { ($0.name, $0) })
        let live = session.connect != nil

        func require(_ valid: Bool, _ message: @autoclosure () -> String) throws {
            if !valid { throw GamePackValidationError.invalidField("Pack workbench: " + message()) }
        }
        func observation(_ command: String, for role: String) throws {
            let rule = rules[command]!
            try require(rule.pureObservation && !rule.requiresTrustedTarget && !rule.requiresTargetOwnership,
                        "\(role) must use a pureObservation command independent of live target trust and ownership.")
        }

        if let passive = session.passiveRefresh {
            try observation(passive.live.command, for: "session.passiveRefresh")
        } else if live {
            // The last report can still be connected when its ownership or
            // native route is lost. Either ordinary request must be safe.
            for request in [session.refresh.live, session.refresh.offline].compactMap({ $0 }) {
                try observation(request.command, for: "session.refresh (no session.passiveRefresh)")
            }
        }
        if let diagnostics = management?.diagnostics {
            if let passive = diagnostics.passive {
                try observation(passive.live.command, for: "management.diagnostics.passive")
            } else if live {
                try observation("diagnostics", for: "management.diagnostics (no passive alternative)")
            }
        }

        // A lifecycle action that may submit a change cannot also be
        // classified as an observation. An offline Quit may simply report
        // status after the ephemeral session has already been released.
        for (name, action) in [("connect", session.connect), ("launch", session.launch),
                                ("disconnect", session.disconnect), ("disableAll", session.disableAll),
                                ("restore", session.restore), ("quit", session.quit)] {
            if let action {
                try require(!rules[action.live.command]!.pureObservation,
                            "session.\(name) live action cannot use a pureObservation command.")
                // Connect and Launch themselves run while detached. A
                // detached Disconnect or ephemeral Quit may just read status,
                // but a requested reset of durable intent must not be called a read.
                let offlineMustChange = ["connect", "launch", "disableAll", "restore"].contains(name)
                    || (name == "quit" && resetsSettingsOnQuit)
                if let offline = action.offline, offlineMustChange {
                    try require(!rules[offline.command]!.pureObservation,
                                "session.\(name) offline action cannot use a pureObservation command.")
                }
            }
        }

        for (name, local, normal) in [("localDisconnect", session.localDisconnect, session.disconnect),
                                       ("localDisableAll", session.localDisableAll, session.disableAll),
                                       ("localQuit", session.localQuit, session.quit)] {
            try require(!live || normal == nil || local != nil, "session.\(name) is required for its live session action.")
            guard let local else { continue }
            let rule = rules[local.live.command]!
            try require(!rule.requiresTrustedTarget && !rule.supportsOfflineIntent && !rule.pureObservation,
                        "session.\(name) must use a local-only command without live target trust, offline intent, or pureObservation.")
            if name == "localDisconnect" {
                try require(!rule.requiresTargetOwnership, "session.localDisconnect must not require target ownership.")
            }
            if name == "localDisableAll" || name == "localQuit" && resetsSettingsOnQuit {
                try require(rule.requiresTargetOwnership, "session.\(name) must require ownership to clear durable settings.")
            }
        }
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
        if let layoutSlot = root["shortcuts"], case .object(let layout) = index.nodes[layoutSlot] {
            func integerField(_ fields: [String: Int], _ key: String) throws {
                guard let field = fields[key], case .number(let ordinal) = index.nodes[field], Int(token(ordinal)) != nil else {
                    throw GamePackValidationError.invalidField("shortcut \(key) must be an integer token.")
                }
            }
            if layout["storageVersion"] != nil { try integerField(layout, "storageVersion") }
            if let profiles = layout["legacyProfileDefaults"], case .array(let tables) = index.nodes[profiles] {
                for case .object(let table) in tables.map({ index.nodes[$0] }) {
                    for case .object(let chord) in table.values.map({ index.nodes[$0] }) {
                        try integerField(chord, "keyCode")
                        try integerField(chord, "modifiers")
                    }
                }
            }
        }
        // The declaration allows exact integer constants, not decimal or
        // exponent tokens that Codable might round to an integer. Count bounds
        // are deliberately real numbers.
        for case .object(let fields) in index.nodes {
            if fields["metrics"] != nil, let slot = fields["columns"] {
                guard case .number(let ordinal) = index.nodes[slot], Int(token(ordinal)) != nil else {
                    throw GamePackValidationError.invalidField("Pack workbench metric columns must be an integer token.")
                }
            }
            if let slot = fields["params"], case .object(let params) = index.nodes[slot] {
                for case .number(let ordinal) in params.values.map({ index.nodes[$0] }) {
                    guard Int(token(ordinal)) != nil else {
                        throw GamePackValidationError.invalidField("Pack workbench action constants must be integer tokens.")
                    }
                }
            }
        }
        var workbench: GamePackWorkbench
        do { workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: data) }
        catch { throw GamePackValidationError.invalidField("Pack workbench is malformed: \(error)") }
        workbench.usesSharedControlText = try workbench.check(commands: commands, prefix: prefix, texts: texts)
        return workbench
    }

    private func check(commands: Set<String>, prefix: String, texts: Set<String>) throws -> Bool {
        var shared = false
        func require(_ valid: Bool, _ message: @autoclosure () -> String) throws {
            if !valid { throw GamePackValidationError.invalidField("Pack workbench: " + message()) }
        }
        func text(_ key: String?) throws {
            guard let key else { return }
            if Self.hostTexts.contains(key) {
                shared = shared || Self.sharedControlTexts.contains(key)
                return
            }
            try require(!key.hasPrefix("host."), "\(key) is not a Host text that packs may use.")
            try require(key.hasPrefix(prefix), "\(key) is outside the pack's own keys.")
            try require(texts.contains(key), "\(key) is not in both string tables.")
        }
        func icon(_ name: String) throws {
            try require(TrainerSemanticIcon(rawValue: name) != nil, "unknown icon \(name).")
        }
        func action(_ action: Action, for id: String, hasValue: Bool, inputs: [Input] = []) throws {
            for request in [action.live, action.offline].compactMap({ $0 }) {
                try require(commands.contains(request.command), "\(id) uses the undeclared command \(request.command).")
                try require((request.valueParam != nil) == hasValue,
                            hasValue ? "\(id) needs a valueParam." : "\(id) has no value to send.")
                var sent = Set(request.params.keys)
                for name in inputs.map(\.param) + [request.valueParam].compactMap({ $0 }) {
                    try require(!name.isEmpty && sent.insert(name).inserted, "\(id) sends \(name) twice.")
                }
            }
            try require(action.offline != action.live, "\(id) sends the same request offline.")
        }
        func bounds(_ minimum: Double, _ maximum: Double, for id: String) throws {
            try require(minimum.isFinite && maximum.isFinite && minimum <= maximum, "\(id) has invalid bounds.")
        }
        func percent(_ percent: Percent, for id: String) throws {
            try bounds(percent.minimum, percent.maximum, for: id)
            try require(percent.step.map { $0.isFinite && $0 > 0 } != false, "\(id) has an invalid step.")
            try require(percent.reset?.isFinite != false, "\(id) has an invalid reset value.")
            try require(percent.meaning != .addedPoints || !percent.factor, "\(id) added points cannot be encoded as a factor.")
            guard let editor = percent.editor else {
                throw GamePackValidationError.invalidField("Pack workbench: \(id) has percentages that cannot be edited exactly.")
            }
            for bound in [editor.bounds.lowerBound, editor.bounds.upperBound] {
                try require((try? editor.parse("\(bound)", locale: Locale(identifier: "en_US_POSIX"))) != nil,
                            "\(id) has a bound that its editor refuses.")
            }
        }
        for (name, entry) in [("refresh", session.refresh), ("passiveRefresh", session.passiveRefresh), ("connect", session.connect),
                              ("disconnect", session.disconnect), ("launch", session.launch),
                              ("disableAll", session.disableAll), ("quit", session.quit),
                              ("localDisconnect", session.localDisconnect), ("localDisableAll", session.localDisableAll), ("localQuit", session.localQuit),
                              ("restore", session.restore), ("reacquire", session.reacquire), ("runtimeReset", session.runtimeReset)] {
            if let entry { try action(entry, for: "session." + name, hasValue: false) }
        }
        // It sends what a Worker reported, whose names a constant could replace, and always to a new Worker.
        if let restore = session.restore {
            try require(restore.live.params.isEmpty && restore.offline == nil, "session.restore has only a command.")
        }
        if let passive = session.passiveRefresh {
            try require(passive.offline == nil, "session.passiveRefresh has no offline alternative.")
        }
        let ordinarySessionCommands = Set([session.refresh, session.passiveRefresh, session.connect, session.disconnect,
                                           session.launch, session.disableAll, session.quit, session.restore,
                                           session.reacquire, session.runtimeReset].compactMap { $0 }
            .flatMap { [$0.live, $0.offline].compactMap { $0 }.map(\.command) })
        for (name, local, normal) in [("localDisconnect", session.localDisconnect, session.disconnect),
                                       ("localDisableAll", session.localDisableAll, session.disableAll),
                                       ("localQuit", session.localQuit, session.quit)] {
            if let local {
                try require(normal != nil && local.offline == nil && !ordinarySessionCommands.contains(local.live.command),
                            "session.\(name) must be a distinct local-only action.")
            }
        }
        if let reacquire = session.reacquire {
            try require(reacquire.live.params.isEmpty && reacquire.offline == nil, "session.reacquire has only a command.")
        }
        if let reset = session.runtimeReset {
            try require(reset.live.params.isEmpty && reset.offline == nil && session.connect != nil, "session.runtimeReset needs connect and is only a command.")
        }
        try require((session.connect == nil) == (session.disconnect == nil), "declare connect and disconnect together.")
        try require(session.launch == nil || session.connect != nil, "launch needs connect and disconnect.")
        try require(!session.observedReadiness || session.connect != nil, "observedReadiness needs connect and disconnect.")
        try require(session.deferAutomaticConnectUntilReady == nil || session.connect != nil, "deferAutomaticConnectUntilReady needs connect and disconnect.")
        func offers(_ name: String, _ needed: [String]) throws {
            let missing = needed.filter { !commands.contains($0) }
            try require(missing.isEmpty, "management.\(name) needs the commands \(missing.joined(separator: ", ")).")
        }
        if let profiles = management?.profiles {
            try text(profiles.help)
            try offers("profiles", Management.profileCommands)
        }
        if let diagnostics = management?.diagnostics {
            try text(diagnostics.help)
            try offers("diagnostics", ["diagnostics"])
            if let passive = diagnostics.passive {
                try action(passive, for: "management.diagnostics.passive", hasValue: false)
                try require(passive.offline == nil, "management.diagnostics.passive has no offline alternative.")
            }
        }
        if let tool = management?.legacyFileTransform {
            try offers("fileTransform", [tool.catalog, tool.export])
            try icon(tool.icon)
            try require(tool.labels.hasSuffix("."), "fileTransform labels needs a localization prefix ending in a dot.")
            for role in Management.LegacyFileTransform.roles { try text(tool.key(role)) }
            try require(!tool.categories.isEmpty && Set(tool.categories.map(\.id)).count == tool.categories.count,
                        "fileTransform needs distinct categories.")
            for category in tool.categories { try text(category.title); try icon(category.icon) }
            for name in tool.ruleIcons.values { try icon(name) }
        }
        if let editor = management?.saveEditor {
            try offers("saveEditor", Management.saveEditorCommands)
            if !commands.isDisjoint(with: Management.saveRecoveryCommands) {
                try offers("saveEditor", Management.saveRecoveryCommands)
            }
            for name in editor.icons.values { try icon(name) }
        }
        try require(!sections.isEmpty, "declare at least one section.")

        let identifier = "[A-Za-z][A-Za-z0-9_]{0,63}"
        var sectionIDs = Set<String>(), controlIDs = Set<String>()
        let toggleIDs = Set(toggles.map(\.id))
        var management = 0, speeds = 0, shortcuts = 0
        func control(_ id: String) throws {
            try require(MGTModuleManifestContract.matches(id, identifier), "invalid control ID \(id).")
            try require(controlIDs.insert(id).inserted, "duplicate control ID \(id).")
        }
        for entry in self.management?.maintenance ?? [] {
            try control(entry.id)
            try text(entry.title)
            try text(entry.confirm)
            try icon(entry.icon)
            try action(entry.action, for: entry.id, hasValue: false)
            try require(entry.action.offline == nil, "\(entry.id) only runs without the game and needs no offline request.")
        }
        func validateRow(_ row: Row, sharedInputs: Bool = false) throws {
            try control(row.id)
            try text(row.title)
            try text(row.help)
            for term in row.searchTerms { try text(term) }
            try icon(row.icon)
            try action(row.action, for: row.id, hasValue: row.kind.sendsValue, inputs: row.inputs)
            if case .action(let button, _) = row.kind { try text(button) }
            if row.repeatable || row.repeatableChoice != nil {
                try require(!row.destructive && row.confirmation == nil && row.action.offline == nil
                            && !(row.repeatable && row.repeatableChoice != nil),
                            "\(row.id) repeatable actions cannot be destructive, confirmed, offline or use both policies.")
                if let input = row.repeatableChoice {
                    try require(row.inputs.contains { $0.id == input && $0.kind == .choice && !$0.optional },
                                "\(row.id) repeatableChoice requires a declared required choice input.")
                }
            }
            if let confirmation = row.confirmation {
                try text(confirmation.title); try text(confirmation.message)
                try require((row.inputs.isEmpty || sharedInputs) && !row.shortcut, "\(row.id) confirmation requires an ordinary action without inputs or shortcut.")
                try require(row.confirmAdjustment == nil, "\(row.id) asks either for a confirmation or for a second press.")
            }
            if let speed = row.speedPercent {
                try percent(speed, for: row.id)
                guard let field = speed.editor, let reset = speed.reset else {
                    throw GamePackValidationError.invalidField("Pack workbench: \(row.id) needs a speed reset.")
                }
                try require(speed.factor && speed.meaning == .relativeScale && speed.minimum >= 0 && speed.minimum < speed.maximum,
                            "\(row.id) needs a nonnegative speed range in factors.")
                try require((try? field.parse(field.editable(reset), locale: Locale(identifier: "en_US_POSIX"))) == reset,
                            "\(row.id) has a speed reset outside its editable range.")
            }
            if let options = row.options {
                try require(row.multiplier == nil && (2...3).contains(options.count) &&
                            options.last?.kind == .select &&
                            options.dropLast().allSatisfy { $0.kind == .toggle } &&
                            options.allSatisfy { !$0.shortcut && $0.multiplier == nil && $0.options == nil },
                            "\(row.id) options need one or two ordinary switches and one picker.")
                for option in options { try validateRow(option) }
            }
            if let multiplier = row.multiplier {
                try control(multiplier.id)
                try text(multiplier.title); try text(multiplier.help)
                for term in multiplier.searchTerms { try text(term) }
                try require(multiplier.title != nil || (multiplier.help == nil && multiplier.searchTerms.isEmpty),
                            "\(multiplier.id) needs a title for independent search.")
                try action(multiplier.action, for: multiplier.id, hasValue: true)
                try percent(multiplier.percent, for: multiplier.id)
                try text(multiplier.resetTitle)
                let field = multiplier.percent.editor!
                if let reset = multiplier.percent.reset {
                    try require((try? field.parse(field.editable(reset), locale: Locale(identifier: "en_US_POSIX"))) == reset,
                                "\(multiplier.id) has an invalid multiplier reset.")
                } else {
                    try require(multiplier.resetTitle == nil, "\(multiplier.id) has a reset title but no reset.")
                }
                try require(!multiplier.percent.resetsToNative && multiplier.percent.meaning != .addedPoints &&
                            (try? field.parse(field.editable(multiplier.preset), locale: Locale(identifier: "en_US_POSIX"))) == multiplier.preset,
                            "\(multiplier.id) has an invalid multiplier preset.")
            }
            if case .percent(let declared) = row.kind {
                try percent(declared, for: row.id)
                try require(declared.meaning != .addedPoints, "\(row.id) added points need a metric card.")
                try require(declared.reset != nil || declared.resetsToNative, "\(row.id) needs a reset value.")
            }
            if !sharedInputs {
                for input in row.inputs {
                    try require(input.dependsOn == nil && !input.optional && input.preference == nil,
                                "Dependent inputs belong to a shared editor.")
                    try require(!input.retainChoice || input.kind == .choice &&
                        !row.inputs.prefix(while: { $0.id != input.id }).contains(where: { $0.kind == .choice }),
                                "\(input.id) can retain only a top-level choice.")
                    try control(input.id)
                    try text(input.title)
                    if case .number(let count) = input.kind { try bounds(count.minimum, count.maximum, for: input.id) }
                }
            }
            if let paired = row.pairedAction {
                try control(paired.id); try text(paired.button); try text(paired.help); try text(paired.shortcutTitle)
                try require(paired.shortcut || paired.shortcutTitle == nil, "\(paired.id) has a shortcut title without a shortcut.")
                try action(paired.action, for: paired.id, hasValue: false)
                if paired.shortcut {
                    shortcuts += 1
                    try require(ReservedShortcut(rawValue: paired.id) == nil, "\(paired.id) is the name of a shortcut of Core.")
                }
            }
            if row.shortcut {
                shortcuts += 1
                try require(ReservedShortcut(rawValue: row.id) == nil, "\(row.id) is the name of a shortcut of Core.")
            }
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
                case .metrics(let metrics, _, let columns):
                    try require((1...5).contains(columns), "section \(section.id) needs one to five metric columns.")
                    try require(!metrics.isEmpty, "section \(section.id) has an empty group.")
                    for metric in metrics {
                        try control(metric.id)
                        try text(metric.title)
                        try text(metric.help)
                        for term in metric.searchTerms { try text(term) }
                        try icon(metric.icon)
                        if let tint = metric.tint {
                            try require(TrainerMetricTint(rawValue: tint) != nil, "unknown tint \(tint).")
                        }
                        if let maximum = metric.maximumEdit {
                            try require(metric.style == .vital, "Only vital cards have a maximum.")
                            try control(maximum.id)
                            try text(maximum.title); try text(maximum.help)
                            for term in maximum.searchTerms { try text(term) }
                            try require(maximum.title != nil || (maximum.help == nil && maximum.searchTerms.isEmpty),
                                        "\(maximum.id) needs a title for independent search.")
                            try bounds(maximum.count.minimum, maximum.count.maximum, for: maximum.id)
                            try action(maximum.action, for: maximum.id, hasValue: true)
                        }
                        if let lock = metric.lock {
                            try require(metric.feature == nil, "A card cannot have two locks.")
                            try control(lock.id)
                            try action(lock.action, for: lock.id, hasValue: true)
                        }
                        if let feature = metric.feature {
                            try require(toggleIDs.contains(feature), "\(metric.id) names the unknown switch \(feature).")
                        }
                        var isPercent = false
                        if let edit = metric.edit {
                            switch edit.bounds {
                            case .count(let count): try bounds(count.minimum, count.maximum, for: metric.id)
                            case .percent(let declared):
                                isPercent = true
                                try percent(declared, for: metric.id)
                                try require(!declared.resetsToNative, "\(metric.id) cannot clear a numeric card to a missing reading.")
                            }
                            try action(edit.action, for: metric.id, hasValue: true)
                            if let feedback = edit.receiptFeedback {
                                try text(feedback.waiting); try text(feedback.saved); try text(feedback.applied)
                            }
                        }
                        try require(metric.style == .stat || isPercent == (metric.style == .percent),
                                    "\(metric.id) must use the percent style and percent bounds together.")
                        try require(metric.unit == nil || metric.style == .stat && !isPercent, "\(metric.id) has an incompatible stat unit.")
                        if metric.style == .clock {
                            guard case .count(let count)? = metric.edit?.bounds, count.whole, count.minimum >= 0,
                                  count.maximum <= 999_999, Int(exactly: count.maximum) != nil else {
                                throw GamePackValidationError.invalidField("Pack workbench: \(metric.id) needs whole clock seconds.")
                            }
                        }
                        if let resetTitle = metric.resetTitle {
                            guard (metric.style == .percent || metric.style == .stat), metric.relative == nil,
                                  case .percent(let percent)? = metric.edit?.bounds, let reset = percent.reset,
                                  let field = percent.editor,
                                  (try? field.parse(field.editable(reset), locale: Locale(identifier: "en_US_POSIX"))) == reset else {
                                throw GamePackValidationError.invalidField("Pack workbench: \(metric.id) needs an editable percent reset.")
                            }
                            try text(resetTitle)
                        }
                        if let relative = metric.relative {
                            guard metric.style == .stat, case .percent(let percent)? = metric.edit?.bounds, let reset = percent.reset,
                                  let field = percent.editor,
                                  (try? field.parse(field.editable(reset), locale: Locale(identifier: "en_US_POSIX"))) == reset else {
                                throw GamePackValidationError.invalidField("Pack workbench: \(metric.id) needs a resettable percent stat.")
                            }
                            try text(relative.measurement); try text(relative.resetTitle); try text(relative.clearTitle)
                            try control(relative.clear.id)
                            try action(relative.clear.action, for: relative.clear.id, hasValue: false)
                        }
                    }
                case .rows(let rows):
                    try require(!rows.isEmpty, "section \(section.id) has an empty group.")
                    for entry in rows {
                        try validateRow(entry)
                        try require(entry.inputs.count < 2 || entry.inputs.count == 2 && entry.inputs.first?.kind == .choice,
                                    "\(entry.id) may have one input, two choices, or a choice followed by a number.")
                        if entry.kind == .speed {
                            speeds += 1
                            try require(rows.count == 1, "\(entry.id) needs a group of its own.")
                        }
                    }
                case .resourceEditor(let editor):
                    try control(editor.id)
                    try text(editor.title); try icon(editor.icon); try text(editor.lockedText)
                    try bounds(editor.count.minimum, editor.count.maximum, for: editor.id)
                    try action(editor.action, for: editor.id, hasValue: true)
                    if let lock = editor.lock { try action(lock, for: editor.id, hasValue: true) }
                    try require(editor.lockedText == nil || editor.lock != nil, "\(editor.id) has locked text but no lock.")
                    try require(editor.catalog != nil || editor.refresh != nil, "\(editor.id) needs a resource catalog or a refresh command.")
                    if let refresh = editor.refresh {
                        try action(refresh, for: editor.id, hasValue: false)
                        let other = [session.refresh, session.passiveRefresh, session.connect, session.disconnect, session.launch, session.disableAll,
                                     session.localDisconnect, session.localDisableAll, session.localQuit,
                                     session.quit, session.restore, session.reacquire, session.runtimeReset,
                                     self.management?.diagnostics?.passive, editor.action, editor.lock].compactMap { $0 }
                        let refreshCommands = Set([refresh.live, refresh.offline].compactMap { $0 }.map(\.command))
                        let otherResources = resourceEditors.filter { $0.id != editor.id }.flatMap { [$0.action, $0.lock, $0.refresh].compactMap { $0 } }
                        let metricActions = sections.flatMap(\.groups).flatMap { group -> [Action] in
                            if case .metrics(let metrics, _, _) = group {
                                return metrics.flatMap { [$0.edit?.action, $0.maximumEdit?.action, $0.lock?.action, $0.relative?.clear.action].compactMap { $0 } }
                            }
                            return []
                        }
                        let maintenanceActions = self.management?.maintenance.map(\.action) ?? []
                        let rowActions = rows.flatMap { [$0.action, $0.multiplier?.action, $0.pairedAction?.action].compactMap { $0 } }
                        var others = Set((other + rowActions + otherResources + metricActions + maintenanceActions)
                            .flatMap { [$0.live, $0.offline].compactMap { $0 }.map(\.command) })
                        if self.management?.diagnostics != nil { others.insert("diagnostics") }
                        if self.management?.profiles != nil { others.formUnion(Management.profileCommands) }
                        if self.management?.saveEditor != nil { others.formUnion(Management.saveEditorCommands + Management.saveRecoveryCommands) }
                        if let transforms = self.management?.legacyFileTransform { others.formUnion([transforms.catalog, transforms.export]) }
                        try require(refreshCommands.isDisjoint(with: others), "\(editor.id) needs a distinct resource refresh command.")
                    }
                case .editor(let editor):
                    try control(editor.id); try text(editor.title); try icon(editor.icon)
                    for term in editor.searchTerms { try text(term) }
                    // A compound card may show several independent subjects; keep the original bound per subject.
                    let subjects = Dictionary(grouping: editor.actions, by: \.subject)
                    let boundedInputs = editor.layout.settingsSubject == nil ? (1...5).contains(editor.inputs.count)
                        : subjects.values.allSatisfy { (1...5).contains(Set($0.flatMap(\.inputIDs)).count) }
                    try require(boundedInputs && (1...6).contains(editor.actions.count),
                                "An editor requires one to five inputs and one to six actions.")
                    var prior: [String: Input] = [:]
                    for input in editor.inputs {
                        try control(input.id); try text(input.title)
                        if let parent = input.dependsOn {
                            try require(prior[parent]?.kind == .choice, "\(input.id) needs an earlier choice.")
                        }
                        try require(!input.retainChoice || input.kind == .choice,
                                    "\(input.id) can retain only a choice.")
                        if input.retainsOwnerChoice {
                            try require(input.preference == nil && !input.optional,
                                        "A retained top-level choice needs its own observed owner.")
                        }
                        if let key = input.preference {
                            try require(input.retainChoice && input.dependsOn != nil && MGTModuleManifestContract.matches(key, identifier),
                                        "Only a retained choice can share a preference.")
                        }
                        if case .number(let count) = input.kind {
                            try bounds(count.minimum, count.maximum, for: input.id)
                        }
                        prior[input.id] = input
                    }
                    if let search = editor.searchInput {
                        try require(prior[search]?.kind == .choice, "Editor search needs a choice input.")
                    }
                    var used = Set<String>()
                    for op in editor.actions {
                        let selected = Set(op.inputIDs)
                        try require(selected.count == op.inputIDs.count && selected.isSubset(of: Set(prior.keys)),
                                    "\(op.id) consumes unknown or duplicate inputs.")
                        try require(selected.contains(op.subject) && prior[op.subject]?.kind == .choice && prior[op.subject]?.optional == false,
                                    "\(op.id) needs a required selected subject.")
                        for id in selected {
                            if let parent = prior[id]?.dependsOn {
                                try require(selected.contains(parent), "\(op.id) omits a dependent input's owner.")
                            }
                        }
                        try require(Set(op.changes).count == op.changes.count && Set(op.changes).isSubset(of: selected.subtracting([op.subject])),
                                    "\(op.id) has invalid edited input IDs.")
                        try text(op.confirmAdjustment)
                        try require(op.confirmAdjustment == nil || editor.layout.confirmSettingsChange || selected.contains(where: { prior[$0]?.retainChoice == true && prior[$0]?.dependsOn != nil }),
                                    "Adjustment confirmation requires a retained choice.")
                        used.formUnion(selected)
                    }
                    try require(used == Set(prior.keys), "Every editor input must belong to an action.")
                    for operation in editor.rows { try validateRow(operation, sharedInputs: true) }
                    let layout = editor.layout, placed = layout.header + layout.rows.flatMap { $0 }
                    try require(!layout.confirmSettingsChange || (layout.settingsSubject != nil
                        && editor.actions.allSatisfy { $0.confirmAdjustment != nil }),
                        "Confirming shared settings needs a settings subject and confirmation labels.")
                    if let initial = layout.settingsSubject {
                        try require(subjects[initial] != nil && subjects.count > 1, "Shared editor settings need an initial operation subject.")
                        for operations in subjects.values {
                            let ids = Set(operations.flatMap(\.inputIDs))
                            let settings = layout.header.compactMap { ids.contains($0) ? prior[$0] : nil }
                            try require(Set(settings.map(\.param)).count == settings.count,
                                        "A shared editor header cannot repeat a parameter for one subject.")
                        }
                    }
                    let placeable = Set(prior.keys).union(editor.actions.map(\.id))
                    try require(!layout.rows.contains(where: \.isEmpty), "\(editor.id) layout has an empty row.")
                    for id in placed { try require(placeable.contains(id), "\(editor.id) layout names unknown \(id).") }
                    for id in layout.header { try require(prior[id] != nil, "\(editor.id) layout header takes inputs only, not \(id).") }
                    for id in placeable.sorted() {
                        try require(placed.filter { $0 == id }.count == 1, "\(editor.id) layout must place \(id) exactly once.")
                    }
                    for case .action(let row) in editor.lineParts.flatMap({ $0 }) {
                        try require(row.changedInputs?.count != 1, "\(row.id) must stand right after the input it edits.")
                    }
                case .acquisition(let entry):
                    try validateRow(entry)
                    try require((1...3).contains(entry.inputs.count) && entry.inputs.last?.kind == .choice,
                                "\(entry.id) needs up to two settings and then the item as a choice.")
                    try require(!entry.shortcut && !entry.destructive, "\(entry.id) cannot have a shortcut or be destructive.")
                }
            }
        }
        try require(speeds <= 1, "declare game speed once.")
        if let layout = self.shortcuts {
            var canonical = Set(rows.filter(\.shortcut).map(\.id))
            canonical.formUnion(rows.compactMap(\.pairedAction).filter(\.shortcut).map(\.id))
            if speeds == 1 { canonical.formUnion(["decreaseGameSpeed", "increaseGameSpeed"]) }
            if session.disableAll != nil { canonical.insert("disableAll") }
            let dedicated = Set(ReservedShortcut.allCases.map(\.rawValue))
            try require((layout.slots == nil) == (layout.storageVersion == nil) && (layout.slots != nil || layout.actionPrefix == nil),
                        "shortcut slots and storageVersion belong together.")
            if let slots = layout.slots {
                let actual = slots.compactMap { $0 }
                try require(Set(actual) == canonical && actual.count == canonical.count,
                            "shortcut slots must name every canonical action exactly once.")
                try require(slots.count - actual.filter(dedicated.contains).count <= 144,
                            "shortcut slots exceed physical capacity.")
            }
            try require(layout.storageVersion.map { $0 > 0 } ?? true, "invalid shortcut storage version.")
            try require(layout.speedPrecision == nil || speeds == 1, "shortcut speed precision needs a speed row.")
            try require([nil, "shortcut.", "shortcut.action."].contains(layout.actionPrefix), "invalid shortcut storage prefix.")
            let legacy = Array(layout.aliases.keys) + layout.retired
            try require(Set(legacy).count == legacy.count && Set(legacy).isDisjoint(with: canonical)
                        && legacy.allSatisfy { $0 != "layoutVersion" && MGTModuleManifestContract.matches($0, identifier) }
                        && layout.aliases.values.allSatisfy { canonical.contains($0) && !dedicated.contains($0) },
                        "invalid shortcut aliases or retired IDs.")
            let understood = canonical.union(layout.aliases.keys).union(layout.retired)
            for table in layout.legacyProfileDefaults {
                try require(!table.isEmpty && Set(table.keys).isSubset(of: understood)
                            && table.values.allSatisfy { chord in
                                chord.keyCode <= 65535 && chord.modifiers & ~UInt32(0x1B00) == 0
                                    && chord.modifiers != 0 && !chord.keyLabel.isEmpty && chord.keyLabel.count <= 16
                                    && chord.keyLabel.unicodeScalars.allSatisfy { $0.value >= 32 }
                            }, "invalid legacy Profile shortcut table.")
            }
        }

        // Core has 144 key combinations to assign.
        try require(shortcuts <= 100, "declare at most 100 shortcuts.")
        try require(management == 1, "declare the management group once.")
        return shared
    }
}

extension GamePackWorkbench.Row {
    var speedField: TrainerPercentField { speedPercent.map { $0.editor! } ?? .wholeGameSpeed }
    func speedGesture(_ coefficient: Double, rounding: Decimal.RoundingMode = .plain) -> Double? {
        let field = speedField, locale = Locale(identifier: "en_US_POSIX")
        guard let points = Decimal(string: field.editable(coefficient), locale: locale) else { return nil }
        let bounded = min(field.bounds.upperBound, max(field.bounds.lowerBound, points))
        guard let step = field.step else { return try? field.parse(bounded.description, locale: locale) }
        var ticks = (bounded - field.bounds.lowerBound) / step, integer = Decimal()
        NSDecimalRound(&integer, &ticks, 0, rounding)
        if field.bounds.lowerBound + integer * step > field.bounds.upperBound {
            NSDecimalRound(&integer, &ticks, 0, .down)
        }
        return try? field.parse((field.bounds.lowerBound + integer * step).description, locale: locale)
    }
}
