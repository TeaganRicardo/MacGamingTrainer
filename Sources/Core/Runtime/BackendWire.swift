import CoreFoundation
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An ephemeral, Worker-issued scope for a local metric draft. Neither
/// phase supplies a command or replaces the control's native owner binding.
struct MetricPreEntry: Codable, Equatable {
    enum Phase: String, Codable { case awaitingOwner, eligibleOwner }
    var token: UUID
    var phase: Phase
    var reportValue: BackendValue { .object(["token": .string(token.uuidString), "phase": .string(phase.rawValue)]) }
}

/// Where a game's data is, and the one file in it that the Host looks for before a
/// worker runs. The Host and every worker compile this, so it belongs to the Host
/// protocol: changing it needs a new `hostProtocolVersion`.
enum BackendDataLayout {
    /// The worker inherits the Host's HOME, so both find the same folder.
    static var home: URL {
        ProcessInfo.processInfo.environment["HOME"]
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    static func root(home: URL = home) -> URL {
        home.appendingPathComponent("Library/Application Support/MacGamingTrainer", isDirectory: true)
    }

    static func directory(gameID: String, home: URL = home) -> URL {
        root(home: home).appendingPathComponent(gameID, isDirectory: true)
    }

    static func saves(in dataDirectory: URL) -> URL { dataDirectory.appendingPathComponent("saves", isDirectory: true) }

    /// A restore that waits until the game has exited.
    static func stagedRestore(in dataDirectory: URL) -> URL {
        saves(in: dataDirectory).appendingPathComponent("staged-restore.json")
    }
}

/// Inclusive range of Host JSONL protocol versions supported by an endpoint.
/// Two endpoints are compatible when their ranges overlap; they negotiate the
/// highest version in the intersection.
package struct BackendHostProtocolRange: Codable, Hashable, Sendable {
    package let minimum: Int
    package let maximum: Int

    package init(minimum: Int, maximum: Int) {
        self.minimum = minimum
        self.maximum = maximum
    }

    package init(exact version: Int) {
        minimum = version
        maximum = version
    }

    package var isValid: Bool { minimum >= 1 && minimum <= maximum }

    package func contains(_ version: Int) -> Bool {
        isValid && version >= minimum && version <= maximum
    }

    /// Highest version supported by both ranges, or nil when disjoint or invalid.
    package func negotiated(with other: BackendHostProtocolRange) -> Int? {
        guard isValid, other.isValid else { return nil }
        let low = max(minimum, other.minimum)
        let high = min(maximum, other.maximum)
        return low <= high ? high : nil
    }
}

package enum BackendProtocolCapability {
    package static let fileChannelV1 = "file_channel_v1"
    package static let lifecycleEventsV1 = "lifecycle_events_v1"
    package static let outcomeRecoveryV1 = "outcome_recovery_v1"

    package static let hostSupported: [String] = [
        fileChannelV1,
        lifecycleEventsV1,
        outcomeRecoveryV1,
    ]
}

struct BackendProtocolExpectation: Hashable, Sendable {
    let gameID: String
    let hostProtocolVersion: Int
    let moduleProtocolVersion: Int
    let hostProtocolRange: BackendHostProtocolRange

    init(
        gameID: String,
        hostProtocolVersion: Int,
        moduleProtocolVersion: Int,
        hostProtocolRange: BackendHostProtocolRange? = nil
    ) {
        self.gameID = gameID
        self.hostProtocolVersion = hostProtocolVersion
        self.moduleProtocolVersion = moduleProtocolVersion
        self.hostProtocolRange = hostProtocolRange ?? BackendHostProtocolRange(exact: hostProtocolVersion)
    }
}

package struct BackendProtocolRequirement: Hashable, Sendable {
    package let gameID: String
    package let hostProtocolRange: BackendHostProtocolRange
    /// When nil, Core accepts any positive integer moduleProtocolVersion from
    /// the Worker's validated `hello` and locks all subsequent replies in this
    /// session to that negotiated version.
    package let moduleProtocolVersion: Int?
    package let requiredCapabilities: Set<String>

    package init(
        gameID: String,
        hostProtocolRange: BackendHostProtocolRange,
        moduleProtocolVersion: Int? = nil,
        requiredCapabilities: Set<String> = []
    ) {
        self.gameID = gameID
        self.hostProtocolRange = hostProtocolRange
        self.moduleProtocolVersion = moduleProtocolVersion
        self.requiredCapabilities = requiredCapabilities
    }
}

/// Profile names use a stable Unicode whitespace boundary before hashing.
/// Foundation also trims U+200B and can redirect a save to a different file.
enum BackendProfileName {
    static func trimmed(_ name: String) -> String {
        func isContent(_ scalar: Unicode.Scalar) -> Bool {
            !scalar.properties.isWhitespace && !(0x1c...0x1f).contains(scalar.value)
        }
        let scalars = name.unicodeScalars
        guard let start = scalars.firstIndex(where: isContent),
              let end = scalars.lastIndex(where: isContent) else { return "" }
        return String(scalars[start...end])
    }
}

package struct BackendFailure: Equatable {
    package let code: String
    package let presentation: String
    let diagnostic: String?
    package let recoveryPath: String?
    /// Optional positional arguments for a presentation key. A game module
    /// sends the bare key and the values it needs; Core carries them without
    /// knowing the wording, and the owning module renders the sentence.
    package let presentationArguments: [String]
    package var outcomeUnknown = false
    /// The unknown result belongs to an action before this request, which was
    /// refused or only read it. A warning must not name this request then.
    package var earlierAction = false
    /// Original journaled request, not a later connect or observation's ID.
    package var earlierRequestID: String?
    /// Business uncertainty after authenticated terminal execution. The route
    /// need not be restarted, but the module must require current owner evidence.
    package var completedUnconfirmed = false
    var terminal = false
}

enum BackendTargetScope {
    case independent, observation, process(Int?)

    var isProcess: Bool {
        if case .process = self { return true }
        return false
    }
}

/// The Host's deadline for a request, on a clock that both processes on this
/// Mac read alike and that, like the Host's SuspendingClock timer, stops while
/// the system sleeps. The Host starts the deadline when it dispatches; a
/// worker reads the request later and must finish before the same instant.
enum BackendRequestDeadline {
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func after(_ seconds: TimeInterval) -> UInt64 {
        now() &+ UInt64(max(0, seconds) * 1e9)
    }
}

/// The two endpoints compile the same envelope. A module owns its body type.
/// `deadline` is optional: older requests omit it and workers may ignore it.
struct BackendRequest<Parameters: Codable>: Codable {
    let id: String
    let command: String
    let params: Parameters
    let deadline: UInt64?

    init(id: String, command: String, params: Parameters, deadline: UInt64? = nil) {
        self.id = id
        self.command = command
        self.params = params
        self.deadline = deadline
    }
}

/// Keep enough of a malformed request to send an error for its valid ID.
/// Unknown members still count toward the request's replay identity.
struct BackendInboundRequest {
    let fields: BackendFields

    private enum Key: String { case id, command, params, deadline }

    var id: String? { name(.id) }
    var command: String? { name(.command) }
    /// The Host's `BackendRequestDeadline`, if it sent one.
    var deadline: UInt64? {
        switch fields[Key.deadline.rawValue] {
        case .integer(let value) where value > 0: return UInt64(value)
        case .unsigned(let value): return value
        default: return nil
        }
    }
    var parameters: BackendFields? {
        guard case .object(let value) = fields[Key.params.rawValue] ?? .object([:]) else { return nil }
        return value
    }

    private func name(_ key: Key) -> String? {
        guard case .string(let value) = fields[key.rawValue] else { return nil }
        return Self.validatedName(value)
    }

    static func validatedName(_ value: String?) -> String? {
        guard let value, (1...128).contains(value.unicodeScalars.count) else { return nil }
        return value
    }

    static func parse(_ data: Data) throws -> BackendInboundRequest? {
        // JSONDecoder alone would accept 1.0 as Int. Keep the token kinds.
        let index = try TrainerJSON.indexRequest(data)
        var values = [BackendValue](repeating: .null, count: index.nodes.count)
        for slot in index.nodes.indices.reversed() {
            switch index.nodes[slot] {
            case .scalar: break   // JSON null on the request path
            case .bool(let flag): values[slot] = .bool(flag)
            case .string(let text): values[slot] = .string(text)
            case .array(let children): values[slot] = .array(children.map { values[$0] })
            case .object(let children): values[slot] = .object(children.mapValues { values[$0] })
            case .number(let token):
                switch index.numbers[token] {
                case .integer(let value): values[slot] = .integer(value)
                case .unsigned(let value): values[slot] = .unsigned(value)
                case .real(let value): values[slot] = .real(value)
                case .wide(let digits): values[slot] = .wide(digits)
                }
            }
        }
        guard case .object(let fields) = values[0] else { return nil }
        return BackendInboundRequest(fields: fields)
    }
}

/// Encodes typed parameters in the existing JSON request envelope.
/// Core Save fields are strings, booleans and exact integers. Generic JSONEncoder
/// does not preserve the floating spelling of integral Doubles; use the
/// BackendFields encoder when the wire must distinguish 1.0 from 1.
package struct BackendTypedParameters: Sendable {
    let encode: @Sendable (String, String, UInt64?) throws -> Data

    init<Fields: Codable & Sendable>(_ fields: Fields) {
        encode = { id, command, deadline in
            try JSONEncoder().encode(BackendRequest(id: id, command: command, params: fields, deadline: deadline))
        }
    }
}

/// A queued request owns one wire representation; typed Core requests never
/// carry or snapshot a compatibility dictionary on their way to the writer.
enum BackendRequestBody {
    case typed(BackendTypedParameters)
    case legacy([String: Any])
}

/// V1 startup record shared by the separate Host and worker processes.
struct BackendSessionConfiguration: Codable {
    static let currentVersion = 1
    static let supportedInlineBytes = 4_096...1_048_576

    let version: Int
    let inlineBytes: Int
    let hostPID: Int32
    var hostProtocolRange: BackendHostProtocolRange?
    var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case version, inlineBytes, hostPID, hostProtocolRange, capabilities
    }

    init(
        inlineBytes: Int,
        hostPID: Int32,
        hostProtocolRange: BackendHostProtocolRange? = nil,
        capabilities: [String]? = nil
    ) {
        version = Self.currentVersion
        self.inlineBytes = inlineBytes
        self.hostPID = hostPID
        self.hostProtocolRange = hostProtocolRange
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        inlineBytes = try fields.decode(Int.self, forKey: .inlineBytes)
        hostPID = try fields.decode(Int32.self, forKey: .hostPID)
        hostProtocolRange = try fields.optional(BackendHostProtocolRange.self, .hostProtocolRange)
        capabilities = try fields.optional([String].self, .capabilities)
    }

    func matches(parentPID: Int32) -> Bool {
        version == Self.currentVersion
            && Self.supportedInlineBytes.contains(inlineBytes)
            && hostPID == parentPID
            && (hostProtocolRange.map(\.isValid) ?? true)
    }

    func negotiatedHostProtocolVersion(workerRange: BackendHostProtocolRange) -> Int? {
        guard workerRange.isValid else { return nil }
        guard let hostProtocolRange else { return workerRange.maximum }
        return hostProtocolRange.negotiated(with: workerRange)
    }
}

struct BackendHello: Codable {
    struct Parameters: Codable, Sendable {}

    let backendVersion: String
    let hostProtocolVersion: Int
    let game: BackendFields
    var lifecycleEventsVersion: Int?
    var hostProtocolRange: BackendHostProtocolRange?
    var capabilities: [String]?

    private enum CodingKeys: String, CodingKey {
        case backendVersion, hostProtocolVersion, game
        case lifecycleEventsVersion, hostProtocolRange, capabilities
    }

    init(
        backendVersion: String,
        hostProtocolVersion: Int,
        game: BackendFields,
        lifecycleEventsVersion: Int? = nil,
        hostProtocolRange: BackendHostProtocolRange? = nil,
        capabilities: [String]? = nil
    ) {
        self.backendVersion = backendVersion
        self.hostProtocolVersion = hostProtocolVersion
        self.game = game
        self.lifecycleEventsVersion = lifecycleEventsVersion
        self.hostProtocolRange = hostProtocolRange
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        backendVersion = try fields.decode(String.self, forKey: .backendVersion)
        hostProtocolVersion = try fields.decode(Int.self, forKey: .hostProtocolVersion)
        game = try fields.decode(BackendFields.self, forKey: .game)
        lifecycleEventsVersion = try fields.optional(Int.self, .lifecycleEventsVersion)
        hostProtocolRange = try fields.optional(BackendHostProtocolRange.self, .hostProtocolRange)
        capabilities = try fields.optional([String].self, .capabilities)
    }

    var effectiveHostProtocolRange: BackendHostProtocolRange {
        hostProtocolRange ?? BackendHostProtocolRange(exact: hostProtocolVersion)
    }

    var effectiveCapabilities: Set<String> {
        var result = Set(capabilities ?? [])
        if lifecycleEventsVersion == 1 {
            result.insert(BackendProtocolCapability.lifecycleEventsV1)
        }
        return result
    }

    func matches(gameID: String, protocolVersion: Int) -> Bool {
        !backendVersion.isEmpty
            && hostProtocolVersion == protocolVersion
            && game["id"] == .string(gameID)
            && (hostProtocolRange?.contains(protocolVersion) ?? true)
    }

    struct Read: Decodable {
        let result: BackendHello
    }
}

/// A Core runtime command. After a worker is lost with a request's outcome
/// unknown, its replacement may settle that one request from the game's own
/// retained receipt and its journal. It never sends the request again. A
/// module that cannot prove it answers `settled: false`.
enum BackendOutcomeRecovery {
    static let command = "core.runtime.recover_outcome"
    /// How long the Host waits for the answer before it treats the worker as lost.
    static let hostTimeout: TimeInterval = 20
    /// The worker's own deadline for the proof. It stays well inside the Host's
    /// so that a Host timeout never kills a worker in the middle of a proof.
    static let workerDeadline: TimeInterval = hostTimeout - 5

    enum Resolution { case settled, unconfirmed, notStarted }

    /// Only a single, explicitly typed disposition for this exact request
    /// can release the fence. Foundation also bridges numeric 0/1 to Bool.
    static func resolution(_ result: [String: Any]?, for requestID: String) -> Resolution? {
        guard let result, let id = result["requestId"] as? String, id.utf8.elementsEqual(requestID.utf8),
              let fields = try? result.mapValues(BackendValue.init) else { return nil }
        switch (fields["settled"], fields["releasedUnconfirmed"] ?? .bool(false), fields["releasedNotStarted"] ?? .bool(false)) {
        case (.bool(true), .bool(false), .bool(false)): return .settled
        case (.bool(false), .bool(true), .bool(false)): return .unconfirmed
        case (.bool(false), .bool(false), .bool(true)): return .notStarted
        default: return nil
        }
    }

    struct Reply: Codable {
        let requestId: String
        let settled: Bool
        /// The original action ended and released its slot; no claim of success.
        var releasedUnconfirmed: Bool? = nil
        /// The original action never executed, established by its exact native refusal.
        var releasedNotStarted: Bool? = nil
    }
}

/// Open module data retains signed and unsigned 64-bit integers without a Double round trip.
/// The request tokenizer also distinguishes integer tokens from 1.0 and 1e0.
typealias BackendFields = [String: BackendValue]
enum BackendValue: Codable, Equatable {
    case null, bool(Bool), integer(Int64), unsigned(UInt64), real(Double)
    case decimal(Decimal)
    /// The digits of a request integer beyond 64 bits.
    case wide(String)
    case string(String), object(BackendFields), array([Self])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let flag = try? value.decode(Bool.self) { self = .bool(flag) }
        else if let number = try? value.decode(Int64.self) { self = .integer(number) }
        else if let number = try? value.decode(UInt64.self) { self = .unsigned(number) }
        else if let number = try? value.decode(Double.self) { self = .real(number) }
        else if let text = try? value.decode(String.self) { self = .string(text) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode(BackendFields.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var field = encoder.singleValueContainer()
        switch self {
        case .null: try field.encodeNil()
        case .bool(let flag): try field.encode(flag)
        case .integer(let number): try field.encode(number)
        case .unsigned(let number): try field.encode(number)
        case .real(let number): try field.encode(number)
        case .decimal(let number): try field.encode(number)
        case .wide(let digits): try field.encode(Double(digits)!)
        case .string(let text): try field.encode(text)
        case .array(let items): try field.encode(items)
        case .object(let fields): try field.encode(fields)
        }
    }

    /// Temporary bridge for modules still exposing Foundation payloads.
    init(_ field: Any) throws {
        switch field {
        case is NSNull: self = .null
        case let decimal as NSDecimalNumber:
            let token = decimal.stringValue
            if let value = Int64(token) { self = .integer(value) }
            else if let value = UInt64(token) { self = .unsigned(value) }
            // Keep Foundation decimals exact across the compatibility
            // boundary. The owning Save codec decides whether a wide integer
            // is admissible, not the Host's transport encoder.
            else if !decimal.decimalValue.isNaN { self = .decimal(decimal.decimalValue) }
            else { throw CocoaError(.propertyListWriteInvalid) }
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else if CFNumberIsFloatType(unsafeBitCast(number, to: CFNumber.self)) { self = .real(number.doubleValue) }
            else if let value = Int64(exactly: number) { self = .integer(value) }
            else if let value = UInt64(exactly: number) { self = .unsigned(value) }
            else { throw CocoaError(.propertyListWriteInvalid) }
        case let text as String: self = .string(text)
        case let fields as [String: Any]: self = .object(try fields.mapValues(Self.init))
        case let items as [Any]: self = .array(try items.map(Self.init))
        case Optional<Any>.none: self = .null
        default: throw CocoaError(.propertyListWriteInvalid)
        }
    }

    /// Compare opaque receipt/selection identifiers, not presentation values.
    /// Swift String equality deliberately normalizes equivalent Unicode; wire IDs do not.
    func sameWireIdentity(as other: Self) -> Bool {
        switch (self, other) {
        case (.real(let a), .real(let b)): return a.bitPattern == b.bitPattern
        case (.string(let a), .string(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.array(let a), .array(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0.sameWireIdentity(as: $0.1) }
        case (.object(let a), .object(let b)):
            guard a.count == b.count else { return false }
            return a.allSatisfy { key, value in
                guard let index = b.index(forKey: key) else { return false }
                let entry = b[index]
                return key.utf8.elementsEqual(entry.key.utf8) && value.sameWireIdentity(as: entry.value)
            }
        default: return self == other
        }
    }

    var foundation: Any { foundation(exactIntegers: false) }

    /// With `exactIntegers`, an integer that neither 64 bits nor a Double can
    /// hold stays a BackendValue, so no module can read it as a rounded number.
    func foundation(exactIntegers: Bool) -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let flag): return NSNumber(value: flag)
        case .integer(let value): return NSNumber(value: value)
        case .unsigned(let value): return NSNumber(value: value)
        case .real(let value): return NSNumber(value: value)
        case .decimal(let value): return NSDecimalNumber(decimal: value)
        case .wide(let digits):
            let rounded = Double(digits)!
            return exactIntegers && TrainerJSON.exactIntegerDecimal(rounded) != digits ? self : NSNumber(value: rounded)
        case .string(let text): return text
        case .array(let array): return array.map { $0.foundation(exactIntegers: exactIntegers) }
        case .object(let fields): return fields.mapValues { $0.foundation(exactIntegers: exactIntegers) }
        }
    }
}

extension BackendRequest where Parameters == BackendFields {
    /// JSONEncoder can write integral doubles as JSON integers. Mark only
    /// those tokens, preserving the encoded key order and all string bytes.
    func encoded() throws -> Data {
        let bytes = try JSONEncoder().encode(self)
        func needsKind(_ value: BackendValue) -> Bool {
            switch value {
            case .real(let n): return n.rounded() == n
            case .array(let items): return items.contains(where: needsKind)
            case .object(let fields): return fields.values.contains(where: needsKind)
            default: return false
            }
        }
        guard params.values.contains(where: needsKind) else { return bytes }

        let index = try TrainerJSON.indexEncodedNumbers(bytes)
        func indexMismatch() -> NSError { BackendFileChannel.failure("Encoded request did not match its number index.") }
        guard case .object(let envelope) = index.root.nodes[0], let parameters = envelope["params"] else {
            throw indexMismatch()
        }
        var offsets = [Int]()
        var pending: [(BackendValue, Int)] = [(.object(params), parameters)]
        while let (value, node) = pending.popLast() {
            let field = index.root.nodes[node]
            switch value {
            case .real:
                guard case .number(let slot) = field, index.ranges.indices.contains(slot) else { throw indexMismatch() }
                let range = index.ranges[slot]
                if !bytes[range].contains(where: { $0 == 46 || $0 == 69 || $0 == 101 }) {
                    offsets.append(range.upperBound)
                }
            case .array(let items):
                guard case .array(let slots) = field, slots.count == items.count else { throw indexMismatch() }
                pending.append(contentsOf: zip(items, slots))
            case .object(let fields):
                guard case .object(let slots) = field, slots.count == fields.count else { throw indexMismatch() }
                for (key, item) in fields {
                    guard let child = slots[key] else { throw indexMismatch() }
                    pending.append((item, child))
                }
            default: break
            }
        }
        guard !offsets.isEmpty else { return bytes }
        var output = Data()
        var start = 0
        for end in offsets.sorted() {
            output.append(bytes[start..<end])
            output.append(contentsOf: ".0".utf8)
            start = end
        }
        output.append(bytes[start...])
        return output
    }
}

private extension KeyedDecodingContainer {
    // A missing optional is legal. An explicitly null or mistyped field is not.
    func optional<T: Decodable>(_ kind: T.Type, _ key: Key) throws -> T? {
        contains(key) ? try decode(kind, forKey: key) : nil
    }
}

extension BackendFailure: Codable {
    private enum Keys: String, CodingKey {
        case code, presentation, diagnostic, arguments, recoveryPath, outcomeUnknown, earlierAction, earlierRequestID, completedUnconfirmed, terminal
    }

    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        code = try fields.decode(String.self, forKey: .code)
        presentation = try fields.decode(String.self, forKey: .presentation)
        diagnostic = try fields.optional(String.self, .diagnostic)
        recoveryPath = try fields.optional(String.self, .recoveryPath)
        presentationArguments = try fields.optional([String].self, .arguments) ?? []
        outcomeUnknown = try fields.optional(Bool.self, .outcomeUnknown) ?? (code == "outcome_unknown")
        earlierAction = try fields.optional(Bool.self, .earlierAction) ?? false
        earlierRequestID = try fields.optional(String.self, .earlierRequestID)
        completedUnconfirmed = try fields.optional(Bool.self, .completedUnconfirmed) ?? false
        terminal = try fields.optional(Bool.self, .terminal) ?? false
        if (code == "outcome_unknown" || completedUnconfirmed || earlierAction) && !outcomeUnknown
            || earlierRequestID != nil && !earlierAction {
            throw DecodingError.dataCorruptedError(forKey: .outcomeUnknown, in: fields,
                                                   debugDescription: "Contradictory outcome.")
        }
    }

    package func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(code, forKey: .code)
        try fields.encode(presentation, forKey: .presentation)
        try fields.encodeIfPresent(diagnostic, forKey: .diagnostic)
        try fields.encodeIfPresent(recoveryPath, forKey: .recoveryPath)
        if !presentationArguments.isEmpty { try fields.encode(presentationArguments, forKey: .arguments) }
        if outcomeUnknown && (terminal || code != "outcome_unknown") {
            try fields.encode(true, forKey: .outcomeUnknown)
        }
        if outcomeUnknown && earlierAction {
            try fields.encode(true, forKey: .earlierAction)
            try fields.encodeIfPresent(earlierRequestID, forKey: .earlierRequestID)
        }
        if outcomeUnknown && completedUnconfirmed { try fields.encode(true, forKey: .completedUnconfirmed) }
        if terminal { try fields.encode(true, forKey: .terminal) }
    }
}

extension BackendTargetScope: Codable {
    private enum Keys: String, CodingKey { case kind, pid }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        switch try fields.decode(String.self, forKey: .kind) {
        case "independent": self = .independent
        case "process": self = .process(try? fields.decode(Int.self, forKey: .pid))
        default: self = .observation
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        switch self {
        case .independent: try fields.encode("independent", forKey: .kind)
        case .observation: try fields.encode("observation", forKey: .kind)
        case .process(let pid):
            try fields.encode("process", forKey: .kind)
            try fields.encode(pid, forKey: .pid)
        }
    }
}

/// Metadata validated from the worker's original receipt bytes. Module-owned
/// result/state objects retain the numeric kinds read by TrainerJSON.
struct BackendReceiptEnvelope: Decodable {
    let id: String?
    let type: String?
    let gameID: String?
    let protocolVersion: Int?
    let moduleProtocolVersion: Int?
    let targetScope: BackendTargetScope
    let outcome: Outcome?

    enum Outcome {
        case success
        case failure(BackendFailure)
    }

    private struct Object: Decodable {
        init(from decoder: Decoder) throws {
            _ = try decoder.container(keyedBy: BackendResultKey.self)
        }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: BackendResultKey.self)
        id = try? fields.decode(String.self, forKey: .id)
        type = try? fields.decode(String.self, forKey: .type)
        gameID = try? fields.decode(String.self, forKey: .gameID)
        protocolVersion = try? fields.decode(Int.self, forKey: .protocolVersion)
        moduleProtocolVersion = try? fields.decode(Int.self, forKey: .moduleProtocolVersion)
        targetScope = (try? fields.decode(BackendTargetScope.self, forKey: .targetScope)) ?? .observation
        guard let ok = try? fields.decode(Bool.self, forKey: .ok),
              fields.contains(.result) == ok, fields.contains(.error) != ok,
              !fields.contains(.state) || (try? fields.decode(Object.self, forKey: .state)) != nil else {
            outcome = nil
            return
        }
        if ok { outcome = (try? fields.decode(Object.self, forKey: .result)).map { _ in .success } }
        else { outcome = (try? fields.decode(BackendFailure.self, forKey: .error)).map(Outcome.failure) }
    }
}

private enum BackendResultKey: String, CodingKey {
    case type, id, ok, gameID, protocolVersion, moduleProtocolVersion, targetScope, result, state, error
}

struct BackendResult<Body: Codable>: Codable {
    let id: String?
    let identity: BackendProtocolExpectation
    let targetScope: BackendTargetScope?
    let state: BackendFields?
    let outcome: Outcome

    enum Outcome {
        case success(Body)
        case failure(BackendFailure)
    }

    private typealias Keys = BackendResultKey

    init(id: String?, identity: BackendProtocolExpectation, targetScope: BackendTargetScope?,
         state: BackendFields? = nil, outcome: Outcome) {
        self.id = id
        self.identity = identity
        self.targetScope = targetScope
        self.state = state
        self.outcome = outcome
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        id = try fields.decode(String?.self, forKey: .id)
        guard try fields.decode(String.self, forKey: .type) == "result" else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: fields, debugDescription: "Expected result.")
        }
        identity = try BackendProtocolExpectation(gameID: fields.decode(String.self, forKey: .gameID),
            hostProtocolVersion: fields.decode(Int.self, forKey: .protocolVersion),
            moduleProtocolVersion: fields.decode(Int.self, forKey: .moduleProtocolVersion))
        targetScope = try fields.optional(BackendTargetScope.self, .targetScope)
        state = try fields.optional(BackendFields.self, .state)
        let success = try fields.decode(Bool.self, forKey: .ok)
        guard fields.contains(.result) == success, fields.contains(.error) != success else {
            throw DecodingError.dataCorruptedError(forKey: .ok, in: fields, debugDescription: "Inconsistent result.")
        }
        if success { outcome = .success(try fields.decode(Body.self, forKey: .result)) }
        else { outcome = .failure(try fields.decode(BackendFailure.self, forKey: .error)) }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode("result", forKey: .type)
        try fields.encode(identity.gameID, forKey: .gameID)
        try fields.encode(identity.hostProtocolVersion, forKey: .protocolVersion)
        try fields.encode(identity.moduleProtocolVersion, forKey: .moduleProtocolVersion)
        try fields.encodeIfPresent(targetScope, forKey: .targetScope)
        try fields.encodeIfPresent(state, forKey: .state)
        switch outcome {
        case .success(let body):
            try fields.encode(true, forKey: .ok)
            try fields.encode(body, forKey: .result)
        case .failure(let error):
            try fields.encode(false, forKey: .ok)
            try fields.encode(error, forKey: .error)
        }
    }
}

/// Shared Core Save reply shape. Snapshot rows and operation details can
/// contain older storage metadata and provider-owned fields; keep them opaque.
struct BackendSaveReply: Codable {
    enum CodingKeys: String, CodingKey {
        case snapshots, retention, storageUsage, pendingRestore, pendingRestoreSnapshotIds
        case recoveryPaths, leftovers, namingWarning, stateRefreshFailed, folder, operation
    }

    var snapshots: [BackendFields]?
    var retention: BackendFields?
    var storageUsage: BackendFields?
    var pendingRestore: BackendValue?
    var pendingRestoreSnapshotIds: [String]?
    var recoveryPaths: [String]?
    var leftovers: [BackendFields]?
    var namingWarning: String?
    var stateRefreshFailed: Bool?
    var folder: String?
    var operation: BackendFields?

    // Keep the receipt and legacy omissions usable. Invalid inventory
    // metadata must not be mistaken for an absent optional field.
    private(set) var malformedInventoryMetadata = false

    init() {}

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // An invalid optional observation field must not erase other valid
        // fields in the receipt or change a confirmed write into a failure.
        snapshots = try? fields.decode([BackendFields].self, forKey: .snapshots)
        retention = try? fields.decode(BackendFields.self, forKey: .retention)
        storageUsage = try? fields.decode(BackendFields.self, forKey: .storageUsage)
        pendingRestore = try? fields.decode(BackendValue.self, forKey: .pendingRestore)
        do {
            pendingRestoreSnapshotIds = try fields.decodeIfPresent([String].self, forKey: .pendingRestoreSnapshotIds)
        } catch { malformedInventoryMetadata = true }
        recoveryPaths = try? fields.decode([String].self, forKey: .recoveryPaths)
        leftovers = try? fields.decode([BackendFields].self, forKey: .leftovers)
        namingWarning = try? fields.decode(String.self, forKey: .namingWarning)
        do {
            stateRefreshFailed = try fields.decodeIfPresent(Bool.self, forKey: .stateRefreshFailed)
        } catch { malformedInventoryMetadata = true }
        folder = try? fields.decode(String.self, forKey: .folder)
        operation = try? fields.decode(BackendFields.self, forKey: .operation)
    }

    struct Read: Decodable {
        let result: BackendSaveReply
    }
}

/// The Host creates the private directory. The selected worker opens that same
/// directory. Both endpoints use identical atomic publication and consumption.
final class BackendFileChannel: Sendable {
    let directory: URL
    let inlineBytes: Int
    private let descriptor: Int32

    init(directory: URL, inlineBytes: Int) throws {
        self.directory = directory
        self.inlineBytes = inlineBytes
        descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.posixError() }
    }

    deinit { close(descriptor) }

    #if canImport(Darwin)
    /// The folder this channel already holds open. Opening it by path again
    /// could fail or find another folder. The caller closes the result.
    func duplicateDescriptor() -> Int32 { fcntl(descriptor, F_DUPFD_CLOEXEC, 0) }
    #endif

    static func failure(_ message: String) -> NSError {
        BackendDiagnostic.fixedError(message, domain: "BackendProcess", code: 1)
    }

    static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    func writeLifecycleObservation(_ observation: BackendLifecycleRequest) throws {
        guard observation.valid else { throw Self.failure("Invalid lifecycle target.") }
        let data = try JSONEncoder().encode(observation)
        let temporary = ".lifecycle-" + UUID().uuidString
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close(); _ = unlinkat(descriptor, temporary, 0) }
        try handle.write(contentsOf: data)
        try handle.close()
        guard renameat(descriptor, temporary, descriptor, BackendLifecycleRequest.fileName) == 0 else {
            throw Self.posixError()
        }
    }

    func readLifecycleObservation() throws -> BackendLifecycleRequest? {
        let file = openat(descriptor, BackendLifecycleRequest.fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if file < 0 && errno == ENOENT { return nil }
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(file, &metadata) == 0 else { throw Self.posixError() }
        #if canImport(Glibc)
        let regular = (metadata.st_mode & Glibc.S_IFMT) == Glibc.S_IFREG
        #else
        let regular = (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        #endif
        guard regular, metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0,
              metadata.st_size > 0, metadata.st_size <= 4096,
              let data = try Self.readPayload(expectedBytes: Int(metadata.st_size), using: handle.read(upToCount:)),
              let value = try? JSONDecoder().decode(BackendLifecycleRequest.self, from: data), value.valid else {
            throw Self.failure("Invalid private lifecycle observation.")
        }
        return value
    }

    func encode(_ object: [String: Any]) throws -> Data {
        if object.count == 3, let id = object["id"] as? String, let command = object["command"] as? String,
           let params = object["params"] as? [String: Any] {
            return try encode(BackendRequest(id: id, command: command, params: params.mapValues(BackendValue.init)))
        }
        return try frame(JSONEncoder().encode(object.mapValues(BackendValue.init)), id: object["id"] as? String)
    }

    func encode(_ request: BackendRequest<BackendFields>) throws -> Data {
        try frame(request.encoded(), id: request.id)
    }

    static let controlType = "mgt.file"

    struct ControlLine {
        let id: String?
        var payloadBytes: Int? { descriptor?.bytes }
        fileprivate let descriptor: FileControl?
    }

    /// An exact v1 descriptor travels through Codable on both endpoints.
    fileprivate struct FileControl: Codable {
        enum CodingKeys: String, CodingKey, CaseIterable { case id, type, file, bytes }

        let id: String
        let type: String
        let file: String
        let bytes: Int

        init(id: String, file: String, bytes: Int) {
            self.id = id
            type = BackendFileChannel.controlType
            self.file = file
            self.bytes = bytes
        }
    }

    private struct ControlHeader: Decodable {
        struct Key: CodingKey {
            let stringValue: String
            let intValue: Int? = nil
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        let type: String?
        let id: String?
        let keys: Set<String>

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            type = try? fields.decode(String.self, forKey: Key(stringValue: FileControl.CodingKeys.type.rawValue))
            if type == BackendFileChannel.controlType {
                id = try? fields.decode(String.self, forKey: Key(stringValue: FileControl.CodingKeys.id.rawValue))
                keys = Set(fields.allKeys.map(\.stringValue))
            } else {
                id = nil
                keys = []
            }
        }
    }

    func inspectControl(_ line: Data, request: Bool) throws -> ControlLine? {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(ControlHeader.self, from: line), header.type == Self.controlType else { return nil }
        // No Foundation object bridge for a control line. JSONDecoder allows
        // integral floating literals to decode as Int, so check the sole JSON
        // number token before installing the typed descriptor.
        let tokens = try TrainerJSON.numberTokens(with: line, rejectTrailingCommas: request)
        let id = BackendInboundRequest.validatedName(header.id)
        guard header.keys == Set(FileControl.CodingKeys.allCases.map(\.rawValue)), let id,
              let control = try? decoder.decode(FileControl.self, from: line),
              control.id.utf8.elementsEqual(id.utf8),
              control.file.range(of: #"^payload-[0-9a-f]{32}\.json\z"#, options: .regularExpression) != nil,
              tokens.count == 1, let length = Int(tokens[0]), length == control.bytes, length >= inlineBytes else {
            return ControlLine(id: id, descriptor: nil)
        }
        return ControlLine(id: id, descriptor: control)
    }

    /// Duplicate replies reuse their frozen JSON, never a consumed payload file.
    func frame(_ payload: Data, id: String?) throws -> Data {
        if payload.count + 1 <= inlineBytes {
            var data = payload
            data.append(10)
            return data
        }
        guard let id else { throw Self.failure("Missing payload ID.") }
        let name = "payload-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".json"
        let temporary = "." + name
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = unlinkat(descriptor, temporary, 0)
        }
        try handle.write(contentsOf: payload)
        try handle.close()
        guard renameat(descriptor, temporary, descriptor, name) == 0 else { throw Self.posixError() }
        do {
            var control = try JSONEncoder().encode(FileControl(id: id, file: name, bytes: payload.count))
            control.append(10)
            return control
        } catch {
            _ = unlinkat(descriptor, name, 0)
            throw error
        }
    }

    /// Read no more than the declared payload and one EOF probe. File reads
    /// may return a partial chunk, even if the complete payload is available.
    private static func readPayload(expectedBytes: Int, using read: (Int) throws -> Data?) rethrows -> Data? {
        var payload = Data()
        while payload.count < expectedBytes {
            guard let chunk = try read(expectedBytes - payload.count), !chunk.isEmpty else { break }
            payload.append(chunk)
        }
        guard payload.count == expectedBytes, try read(1)?.isEmpty != false else { return nil }
        return payload
    }

    func readControl<T>(_ line: ControlLine, parse: (Data) throws -> T?, id: (T) -> String?) throws -> T {
        guard let control = line.descriptor else { throw Self.failure("Invalid private message descriptor.") }
        let name = control.file, bytes = control.bytes
        let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Self.posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer {
            try? handle.close()
            _ = unlinkat(descriptor, name, 0)
        }
        var metadata = stat()
        guard fstat(file, &metadata) == 0 else { throw Self.posixError() }
        #if canImport(Glibc)
        let regularFile = (metadata.st_mode & Glibc.S_IFMT) == Glibc.S_IFREG
        #else
        let regularFile = (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        #endif
        guard regularFile, metadata.st_size == off_t(bytes) else {
            throw Self.failure("Invalid private message file type or length.")
        }
        guard let payload = try Self.readPayload(expectedBytes: bytes, using: handle.read(upToCount:)),
              let object = try parse(payload),
              let actual = id(object), actual.utf8.elementsEqual(control.id.utf8) else {
            throw Self.failure("Invalid private message body or request ID.")
        }
        return object
    }
}


package enum BackendManagementCommand: String {
    case listProfiles = "list_profiles", saveProfile = "save_profile"
    case loadProfile = "load_profile", deleteProfile = "delete_profile"
    case manageNewerProfile = "manage_newer_profile"
    case diagnostics
}

/// Game-neutral metadata. The shortcut layout belongs to its own versioned
/// contract; transporting it must not discard a future layout's fields.
package struct BackendProfileEntry: Codable {
    package let id: String
    package let name: String
    package let updatedAt: String
    package let newerSchemaVersion: String?
    package let newerPayloadVersion: String?
    let shortcuts: BackendFields?
}

package struct BackendProfileInventory: Codable {
    package let profiles: [BackendProfileEntry]
}

/// Metadata a profile load can return alongside an opaque observation.
package struct BackendProfileLoadMetadata: Decodable {
    package let profiles: [BackendProfileEntry]?
    private let shortcuts: ShortcutObject?

    private struct ShortcutObject: Decodable {
        private enum Member: String, CodingKey { case layoutVersion }
        init(from decoder: Decoder) throws { _ = try decoder.container(keyedBy: Member.self) }
    }

    /// Read the opaque layout from the original token-aware projection.
    /// JSONDecoder would turn an integral float (including -0.0) into Int.
    package func shortcutPayload(from result: [String: Any]) -> [String: Any]? {
        guard shortcuts != nil else { return nil }
        return result["shortcuts"] as? [String: Any]
    }
}

/// A diagnostic presentation can carry typed arguments without altering the
/// raw evidence fields that support exports and older readers.
package struct BackendDiagnosticPresentation: Codable, Equatable {
    package struct Argument: Codable, Equatable {
        package let kind: String
        package let text: String?
        package let number: Double?
        package init(kind: String, text: String? = nil, number: Double? = nil) {
            self.kind = kind
            self.text = text
            self.number = number
        }
    }
    package let key: String
    package let arguments: [Argument]
    package init(key: String, arguments: [Argument]) {
        self.key = key
        self.arguments = arguments
    }
}

package struct BackendDiagnosticCheck: Codable {
    package let id: String
    package let name: String
    package let nameArguments: [String]?
    package let ok: Bool
    package let detail: String
    package let detailArguments: [String]?
    package let status: String?
    package var namePresentation: BackendDiagnosticPresentation? = nil
    package var detailPresentation: BackendDiagnosticPresentation? = nil
}

extension BackendDiagnosticCheck {
    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try fields.decode(String.self, forKey: .name)
        nameArguments = try fields.decodeIfPresent([String].self, forKey: .nameArguments)
        ok = try fields.decode(Bool.self, forKey: .ok)
        detail = try fields.decode(String.self, forKey: .detail)
        detailArguments = try fields.decodeIfPresent([String].self, forKey: .detailArguments)
        status = try fields.decodeIfPresent(String.self, forKey: .status)
        // Presentation is additive and advisory. An old or newer Worker
        // with an unrecognized presentation must not erase raw check evidence.
        namePresentation = try? fields.decode(BackendDiagnosticPresentation.self, forKey: .namePresentation)
        detailPresentation = try? fields.decode(BackendDiagnosticPresentation.self, forKey: .detailPresentation)
    }
}

/// Display-only part of an existing diagnostics result. The rest of the
/// report belongs to the module and stays opaque, including exported fields.
package struct BackendDiagnosticSummary: Codable {
    package let checks: [BackendDiagnosticCheck]

    private enum Key: String, CodingKey { case checks, diagnostics }
    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        if fields.contains(.diagnostics) {
            checks = try fields.decode(Self.self, forKey: .diagnostics).checks
        } else { checks = try fields.decode([BackendDiagnosticCheck].self, forKey: .checks) }
    }
    package func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(checks, forKey: .checks)
    }

    package struct Nested: Decodable {
        package let diagnostics: BackendDiagnosticSummary
    }
}

/// Unsolicited lifecycle messages carry no game log lines, request receipts,
/// or mutation authority. The Host chooses a fresh subscription for each
/// target lifetime and accepts only increasing events from its current Worker.
package enum BackendLifecycleSignal: String, Codable, Sendable {
    case observationAvailable, observationUnavailable
    case initialMenu, initialLoading, bootReady, mainMenu, runtimeReset
    case roomTransitionStarted, roomLoaded, runtimeReady
}

struct BackendLifecycleRequest: Codable, Sendable, Equatable {
    static let fileName = "lifecycle-v1.json"
    let subscription: UUID
    let running: Bool
    let pid: Int32?

    var valid: Bool { (running || pid == nil) && (pid.map { $0 > 0 } ?? true) }
}

struct BackendLifecycleEvent: Codable, Sendable {
    let type: String
    let gameID: String
    let protocolVersion: Int
    let moduleProtocolVersion: Int
    let subscription: UUID
    let sequence: UInt64
    let signal: BackendLifecycleSignal

    init(identity: BackendProtocolExpectation, subscription: UUID, sequence: UInt64, signal: BackendLifecycleSignal) {
        type = "lifecycle"
        gameID = identity.gameID
        protocolVersion = identity.hostProtocolVersion
        moduleProtocolVersion = identity.moduleProtocolVersion
        self.subscription = subscription
        self.sequence = sequence
        self.signal = signal
    }

    static func parse(_ data: Data) -> Self? {
        guard let event = try? JSONDecoder().decode(Self.self, from: data),
              let index = try? TrainerJSON.indexEncodedNumbers(data),
              case .object(let root) = index.root.nodes[0],
              Set(root.keys) == Set(["type", "gameID", "protocolVersion", "moduleProtocolVersion", "subscription", "sequence", "signal"]) else { return nil }
        let bytes = Array(data)
        func exact(_ key: String, _ value: String) -> Bool {
            guard let node = root[key], case .number(let ordinal) = index.root.nodes[node], index.ranges.indices.contains(ordinal) else { return false }
            return String(decoding: bytes[index.ranges[ordinal]], as: UTF8.self) == value
        }
        guard exact("protocolVersion", String(event.protocolVersion)),
              exact("moduleProtocolVersion", String(event.moduleProtocolVersion)),
              exact("sequence", String(event.sequence)) else { return nil }
        return event
    }

    func matches(_ expectation: BackendProtocolExpectation) -> Bool {
        type == "lifecycle" && sequence > 0 && gameID == expectation.gameID
            && protocolVersion == expectation.hostProtocolVersion
            && moduleProtocolVersion == expectation.moduleProtocolVersion
    }
}
