import Foundation

/// A module's Host command contract, declaring timeout, target trust, and
/// ownership requirements before a request may be admitted to the session.
public protocol TrainerCommandContract: RawRepresentable where RawValue == String {
    var timeout: TimeInterval { get }
    /// Only the Host that owns the target may send it.
    var requiresTargetOwnership: Bool { get }
    /// Never submits a game mutation or user-requested durable edit.
    var pureObservation: Bool { get }
    func requiresTrustedTarget(connected: Bool) -> Bool
}

public extension TrainerCommandContract {
    var pureObservation: Bool { false }
}

/// Admission rule for a single command carried by a pack manifest instead of
/// being compiled into frontend Swift code.
public struct TrainerCommandRule: TrainerCommandContract, Codable, Hashable, Sendable {
    public let name: String
    public let timeoutSeconds: TimeInterval
    public let requiresTrustedTarget: Bool
    public let requiresTargetOwnership: Bool
    public let supportsOfflineIntent: Bool
    public let pureObservation: Bool

    public var rawValue: String { name }
    public init?(rawValue: String) { nil }
    public var timeout: TimeInterval { timeoutSeconds }

    public func offlineIntent(connected: Bool) -> Bool {
        !connected && supportsOfflineIntent
    }

    public func requiresTrustedTarget(connected: Bool) -> Bool {
        requiresTrustedTarget && !offlineIntent(connected: connected)
    }

    public var isValid: Bool {
        Self.isValidCommandName(name)
            && MGTModuleManifestContract.isValidCommandTimeout(timeoutSeconds)
            && (!supportsOfflineIntent || (requiresTrustedTarget && requiresTargetOwnership))
            && !(pureObservation && supportsOfflineIntent)
    }

    public static func isValidCommandName(_ name: String) -> Bool {
        name.range(of: #"\A[a-z][a-z0-9]*(?:_[a-z0-9]+)*\z"#, options: .regularExpression) != nil
    }

    public init(
        name: String,
        timeoutSeconds: TimeInterval,
        requiresTrustedTarget: Bool,
        requiresTargetOwnership: Bool,
        supportsOfflineIntent: Bool,
        pureObservation: Bool = false
    ) {
        self.name = name
        self.timeoutSeconds = timeoutSeconds
        self.requiresTrustedTarget = requiresTrustedTarget
        self.requiresTargetOwnership = requiresTargetOwnership
        self.supportsOfflineIntent = supportsOfflineIntent
        self.pureObservation = pureObservation
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case name, timeoutSeconds, requiresTrustedTarget, requiresTargetOwnership, supportsOfflineIntent, pureObservation
    }

    private struct AnyCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AnyCodingKey.self)
        let allowed = Set(CodingKeys.allCases.map(\.rawValue))
        let actual = Set(raw.allKeys.map(\.stringValue))
        if let unknown = actual.subtracting(allowed).sorted().first {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unknown command rule field: \(unknown)")
            )
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        timeoutSeconds = try fields.decode(TimeInterval.self, forKey: .timeoutSeconds)
        requiresTrustedTarget = try fields.decode(Bool.self, forKey: .requiresTrustedTarget)
        requiresTargetOwnership = try fields.decode(Bool.self, forKey: .requiresTargetOwnership)
        supportsOfflineIntent = try fields.decode(Bool.self, forKey: .supportsOfflineIntent)
        pureObservation = fields.contains(.pureObservation) ? try fields.decode(Bool.self, forKey: .pureObservation) : false
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(name, forKey: .name)
        try fields.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try fields.encode(requiresTrustedTarget, forKey: .requiresTrustedTarget)
        try fields.encode(requiresTargetOwnership, forKey: .requiresTargetOwnership)
        try fields.encode(supportsOfflineIntent, forKey: .supportsOfflineIntent)
        if pureObservation { try fields.encode(true, forKey: .pureObservation) }
    }
}

public enum TrainerCommandAdmissionError: Error, Equatable, CustomStringConvertible {
    case invalidCommandName(String)
    case reservedCommand(String)
    case duplicateCommand(String)
    case invalidTimeout(String)
    case offlineIntentRequiresTrustedTarget(String)
    case offlineIntentRequiresTargetOwnership(String)
    case observationCannotEditIntent(String)

    public var description: String {
        switch self {
        case .invalidCommandName(let name):
            return "Invalid pack command name: \(name)"
        case .reservedCommand(let name):
            return "Pack cannot declare Core-reserved command: \(name)"
        case .duplicateCommand(let name):
            return "Duplicate command declaration: \(name)"
        case .invalidTimeout(let name):
            return "Command timeoutSeconds must be between 1 nanosecond and 24 hours: \(name)"
        case .offlineIntentRequiresTrustedTarget(let name):
            return "Command supporting offline intent must require a trusted target: \(name)"
        case .offlineIntentRequiresTargetOwnership(let name):
            return "Command supporting offline intent must require target ownership: \(name)"
        case .observationCannotEditIntent(let name):
            return "Pure observation cannot support offline edits: \(name)"
        }
    }
}

/// Fail-closed Host admission lookup combining Core-owned wire/save commands
/// with a pack's validated command declarations.
public struct TrainerCommandAdmissionTable: Hashable, Sendable {
    public static let coreRules: [String: TrainerCommandRule] = {
        var entries: [String: TrainerCommandRule] = [
            "hello": TrainerCommandRule(
                name: "hello",
                timeoutSeconds: 6.0,
                requiresTrustedTarget: false,
                requiresTargetOwnership: false,
                supportsOfflineIntent: false
            ),
            "core.runtime.recover_outcome": TrainerCommandRule(
                name: "core.runtime.recover_outcome",
                timeoutSeconds: 20.0,
                requiresTrustedTarget: false,
                requiresTargetOwnership: true,
                supportsOfflineIntent: false,
                pureObservation: true
            ),
        ]
        for command in [
            "core.save.list",
            "core.save.backup",
            "core.save.rename",
            "core.save.set_retention",
            "core.save.protect",
            "core.save.delete",
            "core.save.delete_leftover",
            "core.save.open_folder",
            "core.save.restore",
            "core.save.cancel_staged",
            "core.save.apply_staged",
        ] {
            entries[command] = TrainerCommandRule(
                name: command,
                timeoutSeconds: 15.0,
                requiresTrustedTarget: false,
                requiresTargetOwnership: false,
                supportsOfflineIntent: false,
                pureObservation: command == "core.save.list" || command == "core.save.open_folder"
            )
        }
        return entries
    }()

    public static let sharedDefaultRules: [String: TrainerCommandRule] = {
        var entries: [String: TrainerCommandRule] = [:]
        for command in ["diagnostics", "list_profiles", "save_profile", "delete_profile", "manage_newer_profile"] {
            entries[command] = TrainerCommandRule(
                name: command,
                timeoutSeconds: 6.0,
                requiresTrustedTarget: false,
                requiresTargetOwnership: false,
                supportsOfflineIntent: false
            )
        }
        entries["load_profile"] = TrainerCommandRule(
            name: "load_profile",
            timeoutSeconds: 6.0,
            requiresTrustedTarget: true,
            requiresTargetOwnership: true,
            supportsOfflineIntent: true
        )
        for command in [
            "save_editor_inventory",
            "save_editor_target",
            "save_editor_query",
            "save_editor_detail",
            "save_editor_stage",
            "save_editor_unstage",
            "save_editor_review",
            "save_editor_cancel",
            "save_editor_apply",
            "save_editor_preview_recovery",
            "save_editor_confirm_recovery",
        ] {
            entries[command] = TrainerCommandRule(
                name: command,
                timeoutSeconds: 30.0,
                requiresTrustedTarget: false,
                requiresTargetOwnership: false,
                supportsOfflineIntent: false
            )
        }
        entries["save_editor_open"] = TrainerCommandRule(
            name: "save_editor_open",
            timeoutSeconds: 35.0,
            requiresTrustedTarget: false,
            requiresTargetOwnership: false,
            supportsOfflineIntent: false
        )
        entries["save_editor_close"] = TrainerCommandRule(
            name: "save_editor_close",
            timeoutSeconds: 10.0,
            requiresTrustedTarget: false,
            requiresTargetOwnership: false,
            supportsOfflineIntent: false
        )
        return entries
    }()

    private let rulesByName: [String: TrainerCommandRule]
    public let packCommands: [TrainerCommandRule]

    public init(packCommands: [TrainerCommandRule], includeSharedDefaults: Bool = false) throws {
        var seenPack = Set<String>()
        var merged = includeSharedDefaults ? Self.sharedDefaultRules : [:]
        var validatedPack: [TrainerCommandRule] = []
        validatedPack.reserveCapacity(packCommands.count)

        for rule in packCommands {
            if rule.name == "hello" || rule.name.hasPrefix("core.") {
                throw TrainerCommandAdmissionError.reservedCommand(rule.name)
            }
            guard TrainerCommandRule.isValidCommandName(rule.name) else {
                throw TrainerCommandAdmissionError.invalidCommandName(rule.name)
            }
            guard seenPack.insert(rule.name).inserted else {
                throw TrainerCommandAdmissionError.duplicateCommand(rule.name)
            }
            guard MGTModuleManifestContract.isValidCommandTimeout(rule.timeoutSeconds) else {
                throw TrainerCommandAdmissionError.invalidTimeout(rule.name)
            }
            guard !rule.supportsOfflineIntent || rule.requiresTrustedTarget else {
                throw TrainerCommandAdmissionError.offlineIntentRequiresTrustedTarget(rule.name)
            }
            guard !rule.supportsOfflineIntent || rule.requiresTargetOwnership else {
                throw TrainerCommandAdmissionError.offlineIntentRequiresTargetOwnership(rule.name)
            }
            guard !rule.pureObservation || !rule.supportsOfflineIntent else {
                throw TrainerCommandAdmissionError.observationCannotEditIntent(rule.name)
            }
            merged[rule.name] = rule
            validatedPack.append(rule)
        }
        for (name, coreRule) in Self.coreRules {
            merged[name] = coreRule
        }
        self.rulesByName = merged
        self.packCommands = validatedPack
    }

    public func rule(for command: String) -> TrainerCommandRule? {
        rulesByName[command]
    }

    public var declaredCommands: [TrainerCommandRule] {
        rulesByName.values.sorted { $0.name < $1.name }
    }
}
