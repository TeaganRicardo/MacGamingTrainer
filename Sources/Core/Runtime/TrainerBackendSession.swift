import Foundation

package struct TrainerBackendStatus: Equatable {
    package var backendAvailable = false
    package var backendProtocolVersion: Int?
    package var backendModuleProtocolVersion: Int?
    package var protocolCompatible = true
    package var requiresTargetRestart = false
    /// Persistent business uncertainty, separate from current request feedback.
    package var unresolvedOutcome: TrainerTextToken?
    /// Retires old game readings and queued edits once for each new uncertainty.
    package var outcomeRevision: UInt64 = 0
    /// Why another Host instance owns this game's target, if one does.
    package var targetOwnershipIssue: TrainerTextToken?
    package var busy = false
    package fileprivate(set) var interaction: TrainerRequestInteraction = .barrier
    fileprivate var packBlockingRequests = 0
    fileprivate var packRepeatableRequests = 0
    /// Ordinary actions do not get to follow even a repeatable request queued
    /// behind a setting edit or observation.
    var hasRepeatableActions: Bool { packRepeatableRequests > 0 }
    var permitsRepeatableAction: Bool {
        TrainerRequestInteraction.permitsRepeatableAction(busy: busy, blockingRequests: packBlockingRequests,
            repeatableRequests: packRepeatableRequests, active: busy ? interaction : nil)
    }
    package var blocksFollowingAction: Bool {
        !TrainerRequestInteraction.permitsFollowingAction(busy: busy, blockingRequests: 0, active: busy ? interaction : nil)
    }
    /// Language-neutral operation identity shown while a request is in flight.
    package var operation = TrainerTextToken(key: "")
    package var errorCode: String?
    /// Error keys are stored with their arguments so the owning module can render
    /// the sentence in the Host's live language.
    package var error = ""
    package var errorArguments: [String] = []
    /// The action whose result is unknown, while `error` reports that.
    fileprivate(set) var errorOperation: TrainerTextToken?
    /// The error as a message, naming its action when the result is unknown.
    package var errorText: TrainerTextToken {
        TrainerTextToken(key: error, arguments: errorArguments).about(errorOperation)
    }
    package var notice = ""
    package var isStartFailure: Bool { errorCode == "backend_start_failed" }

    package init() {}

    package var admission: TrainerBackendAdmission {
        TrainerBackendAdmission(
            backendAvailable: backendAvailable,
            protocolCompatible: protocolCompatible,
            requiresTargetRestart: requiresTargetRestart,
            targetOwnershipIssue: targetOwnershipIssue
        )
    }

    /// Why the session would not run `command` now, or nil when it would. A
    /// control, its shortcut and its search result read this from the
    /// module's observed status, so they agree with each other and with
    /// `TrainerBackendSession.send`. The module adds its own request lane and
    /// game readiness.
    package func admissionIssue(
        for command: some TrainerCommandContract, connected: Bool
    ) -> TrainerTextToken? {
        admission.issue(for: command, connected: connected)
    }

    package func admissionIssue(
        forCommandName commandName: String,
        using table: TrainerCommandAdmissionTable,
        connected: Bool
    ) -> TrainerTextToken? {
        admission.issue(forCommandName: commandName, using: table, connected: connected)
    }
}

/// How a request affects admission to the existing serial queue, not execution order.
package enum TrainerRequestInteraction: Equatable {
    case barrier, queuedEdit, observation, repeatableAction

    package var blocksFollowingAction: Bool { self == .barrier || self == .repeatableAction }

    package static func permitsRepeatableAction(
        busy: Bool, blockingRequests: Int, repeatableRequests: Int, active: Self?
    ) -> Bool {
        if blockingRequests == 0 {
            return permitsFollowingAction(busy: busy, blockingRequests: 0, active: active)
        }
        guard repeatableRequests == blockingRequests else { return false }
        return !busy || active == .repeatableAction || active?.blocksFollowingAction == false
    }

    /// The module identifies which controls depend on an outstanding observation.
    /// An unrelated control may enqueue behind that read; it does not bypass it.
    package static func permitsFollowingAction(
        busy: Bool, blockingRequests: Int, active: Self?, waitingForObservation: Bool = false
    ) -> Bool {
        guard blockingRequests == 0, !waitingForObservation else { return false }
        if let active { return !active.blocksFollowingAction }
        return !busy
    }
}

/// The part of `TrainerBackendStatus` that decides command admission. A module
/// that keeps its controls off request churn (`busy`, `operation`, feedback)
/// stores this projection instead of the whole status.
package struct TrainerBackendAdmission: Equatable {
    package let backendAvailable: Bool
    package let protocolCompatible: Bool
    package let requiresTargetRestart: Bool
    package let targetOwnershipIssue: TrainerTextToken?

    package func issue(for command: some TrainerCommandContract, connected: Bool) -> TrainerTextToken? {
        guard protocolCompatible else { return TrainerTextToken(key: "host.backend.error.protocolMismatch") }
        guard backendAvailable else { return TrainerTextToken(key: "host.backend.error.unavailable") }
        let trusted = command.requiresTrustedTarget(connected: connected)
        if trusted || command.requiresTargetOwnership, let targetOwnershipIssue { return targetOwnershipIssue }
        if trusted && requiresTargetRestart { return TrainerTextToken(key: "host.backend.admission.targetRestartRequired") }
        return nil
    }

    package func issue(
        forCommandName commandName: String,
        using table: TrainerCommandAdmissionTable,
        connected: Bool
    ) -> TrainerTextToken? {
        guard let rule = table.rule(for: commandName) else {
            return TrainerTextToken(key: "host.backend.error.invalidRequest")
        }
        return issue(for: rule, connected: connected)
    }
}

/// Backend lifecycle recovery lives here instead of in a game module. An
/// unexpected worker exit gets a bounded restart attempt; once the worker is
/// back, the host-level target-process coordinator decides whether to reconnect
/// the active game. No window activation and no process polling are involved.
@MainActor
package final class TrainerBackendSession {
    private struct Configuration {
        let descriptor: GameModuleDescriptor
        /// Only a module that declares it is asked to settle a lost outcome.
        let recoversLostOutcomes: Bool
        let scriptURL: URL
        let applyPayload: ([String: Any]) -> Void
        let applyDecodedReply: ((BackendReply) -> Bool)?
        let applyStalePayload: (([String: Any], Bool) -> Void)?
        let targetPresence: (() -> (running: Bool, pid: Int?))?
        let resetGameState: () -> Void
        /// A lost outcome was proved, so the target no longer needs a restart.
        let outcomeRecovered: (() -> Void)?
        let log: (String) -> Void
        let backendLog: (String) -> Void
        let unscopedBackendLog: ((String) -> Void)?

        // Swift workers need no stderr output for the Host to settle a request.
        // Log the Host-generated correlation ID, the command, the wire outcome
        // and a failure's code. Commands and codes are fixed identifiers, but
        // a reply's code is decoded unchecked, so both pass `logIdentifier`.
        // The diagnostic, presentation arguments, recovery path and payloads
        // stay out: they can quote paths, save values or system-language text.
        func logOutcome(id: String, command: String, failure: BackendFailure?, scoped: Bool) {
            guard descriptor.swiftWorker else { return }
            // A refusal reporting an earlier record did not run this request.
            let outcome = failure.map { $0.outcomeUnknown && !$0.earlierAction ? "unknown" : "error" } ?? "success"
            var record = ["request_id": id, "command": Self.logIdentifier(command), "outcome": outcome]
            if let failure {
                record["code"] = Self.logIdentifier(failure.code)
                if failure.earlierAction { record["earlier_action"] = "true" }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) else { return }
            let write = scoped ? backendLog : (unscopedBackendLog ?? backendLog)
            write("RequestOutcome " + text)
        }

        // Client codes are Host constants. The detail may repeat the request
        // ID or quote an untrusted field from an invalid response.
        func logClientFailure(_ label: String, _ failure: BackendFailure) {
            let message = "\(label) [\(failure.code)]"
            backendLog(descriptor.swiftWorker ? message : "\(message): \(failure.diagnostic ?? failure.presentation)")
        }

        /// A command or failure code as written in the code base: 1 to 64
        /// lowercase ASCII letters, digits, `_` or `.`, starting with a letter.
        /// Anything else is replaced, never quoted.
        static func logIdentifier(_ value: String) -> String {
            let scalars = value.unicodeScalars
            guard (1...64).contains(scalars.count), let first = scalars.first, ("a"..."z").contains(first),
                  scalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "." })
            else { return "unrecognized" }
            return value
        }
    }

    #if MGT_DEVELOPMENT_WORKER
    private var client: BackendClient
    private var developmentWorker: DevelopmentWorker?
    private var previousWorker: (client: BackendClient, artifact: DevelopmentWorker?)?
    private(set) var preparingWorker = false
    private var replacingWorker = false
    private var startupFailed = false
    private var retiredWorker: CheckedContinuation<Void, Never>?
    #else
    private let client: BackendClient
    #endif
    private let packagedWorker: (id: String, executable: URL, manifest: URL)?
    private let standaloneContract: (descriptor: GameModuleDescriptor, admission: TrainerCommandAdmissionTable,
                                     recoversLostOutcomes: Bool)?
    private let acquireTargetOwnership: (() throws -> TrainerTargetOwnership.Acquisition)?
    private var targetOwnership: TrainerTargetOwnership?
    package private(set) var targetOwnershipIssue: TrainerTextToken? {
        didSet { if status.targetOwnershipIssue != targetOwnershipIssue { updateStatus { _ in } } }
    }
    package var hasTargetOwnership: Bool { targetOwnershipIssue == nil }
    private var status = TrainerBackendStatus()
    private var packBlockingRequests = 0
    private var packRepeatableRequests = 0
    private var startingInteraction: TrainerRequestInteraction = .barrier
    private var statusObservers: [(id: UUID, observer: (TrainerBackendStatus, TrainerBackendStatus) -> Void)] = []
    package private(set) var lifecycleID = UUID() {
        didSet { Array(lifecycleObservers.values).forEach { $0(lifecycleID) } }
    }
    private var lifecycleObservers: [UUID: (UUID) -> Void] = [:]
    private var configuration: Configuration?
    private var suppressTerminationError = false
    private var restartPending = false
    private var recoveryTask: Task<Void, Never>?
    private var automaticRecoveryAttempts = 0
    private let maximumAutomaticRecoveryAttempts = 2
    private var terminationRequested = false
    private struct LifecycleObservation {
        let request: BackendLifecycleRequest
        let event: (BackendLifecycleSignal) -> Void
        let availability: (Bool?) -> Void
        var lastSequence: UInt64 = 0
    }
    private var logLifecycle: LifecycleObservation?
    private var targetLifetimeID = UUID()
    private var activeRequestTargetLifetimeID: UUID?
    private var targetObservationID = UUID()
    var currentTargetObservationID: UUID { targetObservationID }
    private var activeRequestTargetObservationID: UUID?
    // Stderr and receipts use separate pipes. B can dispatch before A's
    // already-written lines reach the main queue. Keep a bounded window
    // of IDs from this observation, not just the most recent dispatch.
    private static let scopedLogRequestLimit = 128
    private var scopedLogRequestIDs: [String] = []
    private var activeRequestRequiresTrustedTarget = true
    private var activeRequestID: String?
    private var activeRequestOperation: TrainerTextToken?
    private var uncertainFailure: (failure: BackendFailure, operation: TrainerTextToken?)?
    private var completedUncertainty: (failure: BackendFailure, operation: TrainerTextToken?)?
    private var completedUncertaintyIDs = Set<Data>()
    private var completedUncertaintyWithoutID = false
    private var outcomeRevision: UInt64 = 0
    private var lastRecoveryAttempt: (worker: UUID, lifetime: UUID, request: String)?
    private var interruptedRecoveryID: String?
    private var untrustedTargetLifetimeID: UUID?
    /// The one request whose unknown outcome set the trust gate, while it is the
    /// only one. A restarted worker may prove that request's outcome from the
    /// game's own receipt; nothing else lifts the gate before a new target.
    private var unknownOutcomeRequestID: String?
    private static let outcomeRecoveryRetries = 2

    private init(
        client: BackendClient,
        packagedWorker: (id: String, executable: URL, manifest: URL)?,
        standaloneContract: (descriptor: GameModuleDescriptor, admission: TrainerCommandAdmissionTable,
                             recoversLostOutcomes: Bool)? = nil,
        acquireTargetOwnership: (() throws -> TrainerTargetOwnership.Acquisition)?
    ) {
        self.client = client
        self.packagedWorker = packagedWorker
        self.standaloneContract = standaloneContract
        self.acquireTargetOwnership = acquireTargetOwnership
        refreshTargetOwnership()
    }

    convenience init(client: BackendClient, acquireTargetOwnership: (() throws -> TrainerTargetOwnership.Acquisition)? = nil) {
        self.init(client: client, packagedWorker: nil, acquireTargetOwnership: acquireTargetOwnership)
    }

    /// An external pack is one verified contract: its Worker path, target
    /// ownership, descriptor, recovery and admission all come from its manifest.
    package convenience init(packLocation: GamePackLocation) throws {
        guard let manifest = packLocation.manifest else {
            throw GamePackValidationError.unreadableManifest("Standalone session requires a pack.json manifest.")
        }
        self.init(packLocation: packLocation, descriptor: try packLocation.makeDescriptor(),
                  admission: try packLocation.makeCommandAdmissionTable(),
                  recoversLostOutcomes: manifest.capabilities.recoversLostOutcomes)
    }

    /// The same contract, already read from the pack's manifest.
    convenience init(packLocation: GamePackLocation, descriptor: GameModuleDescriptor,
                     admission: TrainerCommandAdmissionTable, recoversLostOutcomes: Bool) {
        self.init(
            client: BackendClient(process: BackendProcess(executableURL: packLocation.workerExecutableURL)),
            packagedWorker: (packLocation.moduleID, packLocation.workerExecutableURL, packLocation.manifestURL),
            standaloneContract: (descriptor, admission, recoversLostOutcomes),
            acquireTargetOwnership: { try TrainerTargetOwnership.acquire(for: descriptor) }
        )
    }

    /// The generated binding chooses the executable once per context, including during recovery.
    convenience init(
        bundledFor descriptor: GameModuleDescriptor,
        contentsURL: URL = Bundle.main.bundleURL.appendingPathComponent("Contents"),
        acquireTargetOwnership: (() throws -> TrainerTargetOwnership.Acquisition)? = nil
    ) {
        let location = GamePackLocation.bundled(moduleID: descriptor.id, contentsURL: contentsURL)
        self.init(
            client: BackendClient(process: BackendProcess(executableURL: location.workerExecutableURL)),
            packagedWorker: (location.moduleID, location.workerExecutableURL, location.manifestURL),
            acquireTargetOwnership: acquireTargetOwnership
        )
    }

    func refreshTargetOwnership() {
        guard let acquireTargetOwnership, targetOwnership == nil else { return }
        do {
            switch try acquireTargetOwnership() {
            case .acquired(let ownership):
                targetOwnership = ownership
                targetOwnershipIssue = nil
                if status.errorCode == "target_ownership_unavailable" {
                    updateStatus {
                        $0.errorCode = nil
                        $0.error = ""
                        $0.errorArguments = []
                    }
                }
            case .occupied:
                targetOwnershipIssue = TrainerTextToken(key: "host.liveSession.occupied")
            }
        } catch {
            targetOwnershipIssue = TrainerTextToken(
                key: "host.liveSession.lockUnavailable", arguments: [error.localizedDescription]
            )
        }
    }

    /// Let the next session for this game own its target. The worker must have exited.
    func releaseTargetOwnership() { targetOwnership = nil }

    /// An unknown outcome locks the game process, not the session that lost it.
    /// A session that takes over the game starts with the same lock.
    func requireTargetRestart() {
        untrustedTargetLifetimeID = targetLifetimeID
        updateStatus { _ in }
    }

    package var isRunning: Bool { client.isRunning }
    package var isStarted: Bool { client.isStarted }
    package var negotiatedCapabilities: Set<String> { client.capabilities }
    package var currentStatus: TrainerBackendStatus { status }

    /// The same manifest admission used by the pack page, for an existing
    /// shared tool that needs to present a refused command.
    func packCommandIssue(_ command: String, connected: Bool) -> TrainerTextToken? {
        standaloneContract.flatMap {
            status.admissionIssue(forCommandName: command, using: $0.admission, connected: connected)
        }
    }

    /// Observers receive the previous and current snapshot after publication.
    /// A new observer can read `currentStatus` before the first transition.
    @discardableResult
    package func observeStatus(_ observer: @escaping (TrainerBackendStatus, TrainerBackendStatus) -> Void) -> UUID {
        let id = UUID()
        statusObservers.append((id: id, observer: observer))
        return id
    }

    package func removeStatusObserver(_ id: UUID) {
        statusObservers.removeAll { $0.id == id }
    }

    /// A target exit or module-observed native reset retires pending
    /// observations and queued runtime work, not the process trust gate.
    package func invalidateTargetObservation() {
        targetObservationID = UUID()
        scopedLogRequestIDs.removeAll(keepingCapacity: true)
    }

    private func rememberScopedLogRequest(admittedObservation: UUID) {
        guard configuration?.unscopedBackendLog != nil, admittedObservation == targetObservationID,
              let requestID = client.lastDispatchedRequestID else { return }
        if scopedLogRequestIDs.count == Self.scopedLogRequestLimit { scopedLogRequestIDs.removeFirst() }
        scopedLogRequestIDs.append(requestID)
    }

    /// True only when Core accepted the reply scope and its admission still
    /// belongs to the current target observation. A successful independent
    /// reply can settle without satisfying that freshness check.
    package func acceptsCurrentReply(_ reply: BackendReply) -> Bool {
        reply.targetAccepted && reply.admittedObservation == targetObservationID
    }

    /// Resource observations may queue behind an admitted operation but may
    /// not outlive the target or be initiated during termination.
    func canFollowUpObservation(admittedObservation: UUID?) -> Bool {
        !terminationRequested && admittedObservation == targetObservationID
    }

    /// During a reply callback, busy is already false. Do not queue a live
    /// edit behind another request that could change the just-verified owner.
    func canCommitEdit(after reply: BackendReply) -> Bool {
        hasNothingPending && reply.success && acceptsCurrentReply(reply)
    }

    /// No admitted request can still change what the last report says.
    var hasNothingPending: Bool {
        !terminationRequested && !client.hasInFlightRequest && client.queuedRequestCount == 0
    }

    /// `restart()` needs the configuration recorded by a `start()` that got
    /// past script resolution; before that, a restart request is a no-op.
    var canRestart: Bool {
        #if MGT_DEVELOPMENT_WORKER
        if replacingWorker || startupFailed { return false }
        #endif
        return !terminationRequested && configuration != nil
    }

    func start(
        descriptor: GameModuleDescriptor,
        recoversLostOutcomes: Bool = false,
        backendScriptURL: URL? = nil,
        applyPayload: @escaping ([String: Any]) -> Void,
        resetGameState: @escaping () -> Void,
        log: @escaping (String) -> Void,
        backendLog: ((String) -> Void)? = nil,
        unscopedBackendLog: ((String) -> Void)? = nil,
        targetPresence: (() -> (running: Bool, pid: Int?))? = nil,
        applyStalePayload: (([String: Any], Bool) -> Void)? = nil,
        applyDecodedReply: ((BackendReply) -> Bool)? = nil,
        outcomeRecovered: (() -> Void)? = nil
    ) throws {
        guard !terminationRequested, !client.isStarted else { return }
        let scriptURL: URL
        do {
            if let standaloneContract, standaloneContract.descriptor != descriptor {
                throw GamePackValidationError.invalidField("Standalone session descriptor does not match its pack manifest.")
            }
            scriptURL = try resolveScriptURL(descriptor, backendScriptURL)
        } catch {
            publishStartupFailure(error, log: log)
            throw error
        }
        configuration = Configuration(
            descriptor: descriptor,
            recoversLostOutcomes: standaloneContract?.recoversLostOutcomes ?? recoversLostOutcomes,
            scriptURL: scriptURL,
            applyPayload: applyPayload,
            applyDecodedReply: applyDecodedReply,
            applyStalePayload: applyStalePayload,
            targetPresence: targetPresence,
            resetGameState: resetGameState,
            outcomeRecovered: outcomeRecovered,
            log: log,
            backendLog: backendLog ?? log,
            unscopedBackendLog: unscopedBackendLog
        )
        automaticRecoveryAttempts = 0
        do {
            try startClient(clearStatus: true, recoveryNotice: nil)
        } catch {
            publishStartupFailure(error, log: log)
            throw error
        }
    }

    /// Sends a module command with the target trust and ownership its contract
    /// declares, the same rules `TrainerBackendStatus.admissionIssue` reports.
    package func send<Command: TrainerCommandContract>(
        _ command: Command,
        connected: Bool,
        params: [String: Any] = [:],
        operation: String,
        interaction: TrainerRequestInteraction = .barrier,
        operationArguments: [String] = [],
        coalesceKey: String? = nil,
        announceSuccess: Bool = true,
        requiresCurrentTargetObservationForDispatch: Bool = true,
        canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        failed: ((BackendFailure) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        send(
            command.rawValue,
            params: params,
            connected: connected,
            operation: operation,
            interaction: interaction,
            operationArguments: operationArguments,
            coalesceKey: coalesceKey,
            announceSuccess: announceSuccess,
            timeout: command.timeout,
            pureObservation: command.pureObservation,
            requiresTrustedTarget: command.requiresTrustedTarget(connected: connected),
            requiresCurrentTargetObservationForDispatch: requiresCurrentTargetObservationForDispatch,
            requiresTargetOwnership: command.requiresTargetOwnership,
            canDispatch: canDispatch,
            started: started,
            reply: reply,
            failed: failed,
            completion: completion
        )
    }

    /// Sends a pack command using validated manifest rules, failing closed on
    /// undeclared command names before any Worker dispatch.
    package func send(
        commandName: String,
        using table: TrainerCommandAdmissionTable? = nil,
        connected: Bool,
        params: [String: Any] = [:],
        operation: String,
        interaction: TrainerRequestInteraction = .barrier,
        operationArguments: [String] = [],
        coalesceKey: String? = nil,
        announceSuccess: Bool = true,
        requiresCurrentTargetObservationForDispatch: Bool = true,
        canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        failed: ((BackendFailure) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let bound = standaloneContract?.admission
        guard (bound == nil || table == nil || bound == table),
              let rule = (bound ?? table)?.rule(for: commandName) else {
            rejectPackCommand(commandName, failed: failed, completion: completion)
            return
        }
        send(
            rule,
            connected: connected,
            params: params,
            operation: operation,
            interaction: interaction,
            operationArguments: operationArguments,
            coalesceKey: coalesceKey,
            announceSuccess: announceSuccess,
            requiresCurrentTargetObservationForDispatch: requiresCurrentTargetObservationForDispatch,
            canDispatch: canDispatch,
            started: started,
            reply: reply,
            failed: failed,
            completion: completion
        )
    }

    private func rejectPackCommand(
        _ command: String, failed: ((BackendFailure) -> Void)?, completion: ((Bool) -> Void)?
    ) {
        failed?(BackendFailure(
            code: "invalid_request", presentation: "host.backend.error.invalidRequest",
            diagnostic: "Command does not match the active pack admission: \(command)",
            recoveryPath: nil, presentationArguments: []
        ))
        completion?(false)
    }

    package func send(
        _ command: String,
        params: [String: Any] = [:],
        connected: Bool = true,
        typedParameters: BackendTypedParameters? = nil,
        operation: String,
        interaction: TrainerRequestInteraction = .barrier,
        operationArguments: [String] = [],
        coalesceKey: String? = nil,
        announceSuccess: Bool = true,
        timeout: TimeInterval = 6.0,
        pureObservation: Bool = false,
        requiresTrustedTarget: Bool = true,
        requiresCurrentTargetObservationForDispatch: Bool = true,
        requiresTargetOwnership: Bool = false,
        canDispatch: (() -> Bool)? = nil,
        started: (() -> Void)? = nil,
        reply: ((BackendReply) -> Void)? = nil,
        failed: ((BackendFailure) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let packRule = standaloneContract?.admission.rule(for: command)
        if standaloneContract != nil && packRule == nil {
            rejectPackCommand(command, failed: failed, completion: completion)
            return
        }
        // The raw/typed shared Host entrypoints cannot weaken a standalone
        // pack's declaration. A caller may request offline intent only when
        // that command explicitly supports it.
        let timeout = packRule?.timeout ?? timeout
        let pureObservation = packRule?.pureObservation ?? pureObservation
        let requiresTrustedTarget = packRule?.requiresTrustedTarget(connected: connected)
            ?? requiresTrustedTarget
        let requiresTargetOwnership = packRule?.requiresTargetOwnership ?? requiresTargetOwnership
        #if MGT_DEVELOPMENT_WORKER
        if replacingWorker || startupFailed {
            failed?(BackendFailure(code: "backend_unavailable", presentation: "host.backend.error.unavailable",
                                   diagnostic: nil, recoveryPath: nil, presentationArguments: []))
            completion?(false)
            return
        }
        #endif
        if requiresTrustedTarget || requiresTargetOwnership, let issue = targetOwnershipIssue {
            configuration?.log("Target ownership unavailable for \(command): \(issue.key)")
            updateStatus {
                $0.errorCode = "target_ownership_unavailable"
                $0.error = issue.key
                $0.errorArguments = issue.arguments
            }
            failed?(BackendFailure(code: "target_ownership_unavailable", presentation: issue.key,
                diagnostic: nil, recoveryPath: nil, presentationArguments: issue.arguments))
            completion?(false)
            return
        }
        guard !requiresTrustedTarget || untrustedTargetLifetimeID != targetLifetimeID else {
            configuration?.log("The previous operation outcome is unknown. Wait for a new target before sending \(command).")
            failed?(BackendFailure(code: "backend_cancelled", presentation: "host.backend.error.targetRestartRequired",
                diagnostic: nil, recoveryPath: nil, presentationArguments: []))
            completion?(false)
            return
        }
        // Admission fixes both execution ownership and observation freshness.
        // Already-sent receipts settle; queued runtime work is checked again
        // before it can cross a target boundary.
        let admittedTargetLifetimeID = targetLifetimeID
        let admittedTargetObservationID = targetObservationID
        // The failure callback also runs for unsent cancellations. Capture the
        // ID at dispatch so these cannot settle a different request.
        var dispatchedID: String?
        let tracksBarrier = standaloneContract != nil && interaction.blocksFollowingAction
        if tracksBarrier {
            packBlockingRequests += 1
            if interaction == .repeatableAction { packRepeatableRequests += 1 }
            updateStatus { _ in }
        }
        client.send(
            command,
            body: typedParameters.map(BackendRequestBody.typed) ?? .legacy(params),
            operation: operation,
            operationArguments: operationArguments,
            coalesceKey: coalesceKey,
            announceSuccess: announceSuccess,
            timeout: timeout,
            pureObservation: pureObservation,
            canDispatch: { [weak self] in
                guard canDispatch?() != false else { return false }
                guard requiresTrustedTarget else { return true }
                guard let self, admittedTargetLifetimeID == self.targetLifetimeID,
                      self.untrustedTargetLifetimeID != self.targetLifetimeID else { return false }
                return !requiresCurrentTargetObservationForDispatch
                    || admittedTargetObservationID == self.targetObservationID
            },
            started: { [weak self] in
                if let self {
                    self.startingInteraction = interaction
                    dispatchedID = self.client.lastDispatchedRequestID
                    self.activeRequestID = dispatchedID
                    self.activeRequestOperation = TrainerTextToken(key: operation, arguments: operationArguments)
                    self.activeRequestTargetLifetimeID = admittedTargetLifetimeID
                    self.activeRequestTargetObservationID = admittedTargetObservationID
                    self.activeRequestRequiresTrustedTarget = requiresTrustedTarget
                    self.rememberScopedLogRequest(admittedObservation: admittedTargetObservationID)
                }
                started?()
            },
            awaitingGreeting: { [weak self] in
                self?.updateStatus {
                    $0.busy = true
                    $0.interaction = interaction
                    $0.operation = TrainerTextToken(key: operation, arguments: operationArguments)
                    $0.errorCode = nil
                    $0.error = ""
                    $0.errorArguments = []
                    if announceSuccess { $0.notice = "" }
                }
            },
            reply: reply,
            failed: { [weak self] failure in
                if let self, let dispatchedID {
                    self.configuration?.logOutcome(id: dispatchedID, command: command, failure: failure,
                        scoped: admittedTargetObservationID == self.targetObservationID)
                }
                failed?(failure)
            },
            completion: { [weak self] success in
                if tracksBarrier, let self {
                    self.packBlockingRequests -= 1
                    if interaction == .repeatableAction { self.packRepeatableRequests -= 1 }
                    self.updateStatus { _ in }
                }
                completion?(success)
            }
        )
    }

    /// Restarts the worker in one action even when it is currently running.
    /// The old process remains owned until its termination callback fires, so a
    /// replacement worker cannot race the old process output or target session.
    func restart() {
        guard canRestart else { return }
        cancelRecovery()
        restartPending = true
        suppressTerminationError = true
        updateStatus {
            $0.busy = true
            $0.interaction = .barrier
            $0.operation = TrainerTextToken(key: "host.restartBackend")
            $0.errorCode = nil
            $0.error = ""
            $0.errorArguments = []
            $0.notice = ""
        }
        if client.isStarted {
            client.stop()
        } else {
            restartPending = false
            suppressTerminationError = false
            scheduleRecovery(manual: true)
        }
    }

    /// Drain backend stderr already buffered by the process before exporting
    /// diagnostics. Backend restart/reconnect state is otherwise unchanged.
    package func flushDiagnostics() {
        client.flushStderr()
    }

    func stop(suppressTerminationError: Bool = true) {
        cancelRecovery()
        restartPending = false
        self.suppressTerminationError = suppressTerminationError
        client.stop()
        #if MGT_DEVELOPMENT_WORKER
        if terminationRequested {
            previousWorker = nil
            developmentWorker = nil
        }
        #endif
    }

    func beginTermination() {
        terminationRequested = true
        cancelRecovery()
        restartPending = false
        updateStatus {
            $0.busy = client.hasInFlightRequest
            if !$0.busy { $0.operation = TrainerTextToken(key: "") }
        }
    }

    package func observeLifecycle(_ observer: @escaping (UUID) -> Void) -> UUID {
        let id = UUID()
        lifecycleObservers[id] = observer
        return id
    }

    package func removeLifecycleObserver(_ id: UUID) {
        lifecycleObservers.removeValue(forKey: id)
    }

    /// The target generation is independent of ordinary result observation IDs:
    /// reset events retire runtime observations without changing this subscription.
    func configureLogLifecycle(running: Bool, pid: Int32?, preserveTargetPID: Bool = false,
                               event: @escaping (BackendLifecycleSignal) -> Void,
                               availability: @escaping (Bool?) -> Void) {
        // The PID lets a Worker recover what this process already logged. One
        // that replaced a running process may still share that process's log,
        // so withhold its PID, also from later Workers: only new lines count.
        // A process-bound event source does not recover shared log history;
        // it needs the real PID to match the exact live lease on discovery.
        let previous = logLifecycle?.request
        let replaced = running && previous?.running == true && previous?.pid != pid
        logLifecycle = .init(request: .init(subscription: UUID(), running: running, pid: replaced && !preserveTargetPID ? nil : pid),
                             event: event, availability: availability)
        availability(nil)
        if client.isRunning { sendLogLifecycleObservation() }
    }

    func stopLogLifecycle() {
        // Retire both ends immediately, without a business request or resume.
        logLifecycle = nil
        if client.isRunning {
            try? client.writeLifecycleObservation(.init(subscription: UUID(), running: false, pid: nil))
        }
    }

    private func sendLogLifecycleObservation() {
        guard let observation = logLifecycle, !terminationRequested else { return }
        if client.supportsLifecycleEvents == false { observation.availability(false); return }
        do {
            try client.writeLifecycleObservation(observation.request)
            // A recovered Worker may get no request that would greet it.
            client.greet()
        } catch {
            configuration?.log("Failed to update private Worker lifecycle observation.")
            observation.availability(false)
        }
    }

    private func renewLogLifecycle() {
        guard let previous = logLifecycle else { return }
        logLifecycle = .init(request: .init(subscription: UUID(), running: previous.request.running, pid: previous.request.pid),
                             event: previous.event, availability: previous.availability)
        previous.availability(nil)
        sendLogLifecycleObservation()
    }

    private func receiveLogLifecycle(_ message: BackendLifecycleEvent) {
        guard !terminationRequested, var observer = logLifecycle,
              observer.request.subscription == message.subscription,
              message.sequence > observer.lastSequence else { return }
        // The ordered pipe cannot legitimately skip a sequence. Never grant
        // readiness if a preceding reset could have been dropped.
        guard message.sequence == observer.lastSequence + 1 else {
            client.rejectLifecycleSequence()
            return
        }
        observer.lastSequence = message.sequence
        logLifecycle = observer
        switch message.signal {
        case .observationAvailable: observer.availability(true)
        case .observationUnavailable: observer.availability(false)
        default:
            guard observer.request.running else { return }
            observer.event(message.signal)
        }
    }

    /// Only definitive target-lifetime evidence releases a runtime trust gate.
    /// A new worker, activation, or the same PID does not establish that evidence.
    func targetLifetimeChanged() {
        invalidateTargetObservation()
        targetLifetimeID = UUID()
        untrustedTargetLifetimeID = nil
        unknownOutcomeRequestID = nil
        lastRecoveryAttempt = nil
        interruptedRecoveryID = nil
        let hadCompleted = completedUncertainty != nil
        completedUncertainty = nil
        completedUncertaintyIDs.removeAll()
        completedUncertaintyWithoutID = false
        if uncertainFailure != nil || hadCompleted {
            uncertainFailure = nil
            updateStatus {
                $0.errorCode = nil
                $0.error = ""
                $0.errorArguments = []
            }
        } else if status.requiresTargetRestart {
            // A lock taken over from an earlier session has no failure to clear.
            updateStatus { _ in }
        }
    }

    private func preserveUnknownOutcome(_ failure: BackendFailure) {
        guard activeRequestTargetLifetimeID == targetLifetimeID else { return }
        if failure.code == "restart_required", !failure.outcomeUnknown {
            // A truly unavailable native route can have a known operation
            // outcome. It blocks live route work, not independent local work.
            if untrustedTargetLifetimeID != targetLifetimeID {
                untrustedTargetLifetimeID = targetLifetimeID
                outcomeRevision &+= 1
                invalidateTargetObservation()
                updateStatus { _ in }
            }
            return
        }
        guard failure.outcomeUnknown,
              activeRequestRequiresTrustedTarget || failure.earlierAction else { return }
        let operation = failure.earlierAction
            ? TrainerTextToken(key: "host.backend.operation.earlier") : activeRequestOperation
        if failure.completedUnconfirmed {
            // A completed business result is uncertain, but not an execution
            // barrier. Keep its warning independent of unrelated receipts.
            let original = failure.earlierAction ? failure.earlierRequestID : activeRequestID
            let newlyObserved: Bool
            if let original {
                newlyObserved = completedUncertaintyIDs.insert(Data(original.utf8)).inserted
            } else {
                newlyObserved = !completedUncertaintyWithoutID
                completedUncertaintyWithoutID = true
            }
            if completedUncertainty == nil { completedUncertainty = (failure, operation) }
            if newlyObserved {
                outcomeRevision &+= 1
                invalidateTargetObservation()
                updateStatus { _ in }
            }
            return
        }

        let original = failure.earlierAction ? failure.earlierRequestID : activeRequestID
        let firstFence = untrustedTargetLifetimeID != targetLifetimeID
        let newlyIdentified = unknownOutcomeRequestID == nil && original != nil
        if firstFence || newlyIdentified { unknownOutcomeRequestID = original }
        // A later refusal says nothing about the action that held the route.
        untrustedTargetLifetimeID = targetLifetimeID
        if uncertainFailure == nil { uncertainFailure = (failure, operation) }
        if firstFence {
            outcomeRevision &+= 1
            invalidateTargetObservation()
            updateStatus { _ in }
        }
        if failure.earlierAction && (firstFence || newlyIdentified) && original != nil {
            // A fresh Host can discover the old request on its first status
            // or connect refusal. Its replacement worker is already running.
            let lifetime = targetLifetimeID, worker = lifecycleID
            DispatchQueue.main.async { [weak self] in
                guard let self, self.targetLifetimeID == lifetime, self.lifecycleID == worker else { return }
                self.recoverUnknownOutcome()
            }
        }
    }

    /// Ask a restarted worker to prove the fenced request's outcome from the
    /// game's retained receipt. It resends nothing. The gate lifts only when the
    /// worker settles that exact request ID on the same target lifetime, with
    /// no other unknown outcome since; any other answer leaves the restart required.
    /// A refusal does not trigger another query in the same worker lifetime.
    private func recoverUnknownOutcome(attempt: Int = 0) {
        guard !terminationRequested, configuration?.recoversLostOutcomes == true,
              let requestID = unknownOutcomeRequestID,
              interruptedRecoveryID?.utf8.elementsEqual(requestID.utf8) != true,
              untrustedTargetLifetimeID == targetLifetimeID else { return }
        let lockedTargetLifetimeID = targetLifetimeID
        let worker = lifecycleID
        if attempt == 0 {
            if let last = lastRecoveryAttempt, last.worker == worker,
               last.lifetime == lockedTargetLifetimeID, last.request.utf8.elementsEqual(requestID.utf8) { return }
            lastRecoveryAttempt = (worker, lockedTargetLifetimeID, requestID)
        }
        send(BackendOutcomeRecovery.command, params: ["requestId": requestID],
             operation: "host.backend.operation.recover", announceSuccess: false,
             timeout: BackendOutcomeRecovery.hostTimeout,
             pureObservation: true, requiresTrustedTarget: false, requiresTargetOwnership: true,
             reply: { [weak self] reply in
                 guard let self else { return }
                 let result = reply.result
                 let exact = reply.success && (result?["requestId"] as? String)?.utf8.elementsEqual(requestID.utf8) == true
                 let proven = exact && result?["settled"] as? Bool == true
                 let releasedUnconfirmed = exact && result?["releasedUnconfirmed"] as? Bool == true
                 let releasedNotStarted = exact && result?["releasedNotStarted"] as? Bool == true
                 let sameFence = self.untrustedTargetLifetimeID == lockedTargetLifetimeID
                     && self.targetLifetimeID == lockedTargetLifetimeID
                     && self.unknownOutcomeRequestID?.utf8.elementsEqual(requestID.utf8) == true
                 guard sameFence else {
                     self.configuration?.log("Outcome recovery for request \(requestID) ended after the target changed.")
                     return
                 }
                 if [proven, releasedUnconfirmed, releasedNotStarted].filter({ $0 }).count == 1 {
                     if releasedUnconfirmed, let uncertain = self.uncertainFailure, self.completedUncertainty == nil {
                         self.completedUncertainty = uncertain
                     }
                     self.untrustedTargetLifetimeID = nil
                     self.unknownOutcomeRequestID = nil
                     self.uncertainFailure = nil
                     if releasedUnconfirmed { self.completedUncertaintyIDs.insert(Data(requestID.utf8)) }
                     if releasedUnconfirmed || releasedNotStarted {
                         self.outcomeRevision &+= 1
                         self.invalidateTargetObservation()
                     }
                     self.updateStatus {
                         $0.errorCode = nil
                         $0.error = ""
                         $0.errorArguments = []
                     }
                     self.configuration?.log(proven
                         ? "Outcome recovery proved request \(requestID); the route is available."
                         : releasedNotStarted
                            ? "Outcome recovery proved request \(requestID) did not start; the route is available."
                            : "Outcome recovery released the completed request \(requestID); its effect remains unconfirmed.")
                     if proven { self.configuration?.outcomeRecovered?() }
                     return
                 }
                 self.configuration?.log("Outcome recovery did not prove request \(requestID); the target still requires a restart.")
                 guard reply.failure?.code == "waiting", attempt < Self.outcomeRecoveryRetries else { return }
                 let deadline = SuspendingClock.now + .seconds(0.5)
                 Task { @MainActor [weak self] in
                     do { try await Task.sleep(until: deadline, clock: .suspending) }
                     catch { return }
                     guard let self, self.lifecycleID == worker else { return }
                     self.recoverUnknownOutcome(attempt: attempt + 1)
                 }
             },
             failed: { [weak self] failure in
                 // Recovery itself only reads existing evidence. Do not turn
                 // an interrupted recovery into an endless Worker restart loop.
                 guard let self, ["backend_timeout", "backend_interrupted", "backend_protocol_error",
                                  "protocol_mismatch", "backend_send_failed"].contains(failure.code),
                       self.untrustedTargetLifetimeID == lockedTargetLifetimeID,
                       self.targetLifetimeID == lockedTargetLifetimeID,
                       self.unknownOutcomeRequestID?.utf8.elementsEqual(requestID.utf8) == true else { return }
                 self.interruptedRecoveryID = requestID
                 self.configuration?.log(
                     "Outcome recovery for request \(requestID) was lost with the worker; the game route remains unavailable.")
             })
    }

    private var activeRequestBelongsToCurrentTarget: Bool {
        !activeRequestRequiresTrustedTarget || activeRequestTargetLifetimeID == targetLifetimeID
    }

    private func publishStartupFailure(_ error: Error, log: (String) -> Void) {
        let failure = BackendFailure(
            code: "backend_start_failed",
            presentation: "host.backend.error.startFailed",
            diagnostic: BackendDiagnostic.detail(for: error),
            recoveryPath: nil,
            presentationArguments: []
        )
        var next = status
        next.backendAvailable = false
        next.busy = false
        next.errorCode = failure.code
        next.error = failure.presentation
        next.errorOperation = nil
        publishStatus(next)
        log("Backend startup failed [\(failure.code)]: \(failure.diagnostic ?? failure.presentation)")
    }

    private func resolveScriptURL(_ descriptor: GameModuleDescriptor, _ backendScriptURL: URL?) throws -> URL {
        let scriptURL: URL
        if let packagedWorker {
            guard descriptor.swiftWorker, packagedWorker.id == descriptor.id,
                  FileManager.default.isExecutableFile(atPath: packagedWorker.executable.path) else {
                throw BackendDiagnostic.fixedError(
                    "Packaged worker is unavailable for \(descriptor.id): \(packagedWorker.executable.path)",
                    domain: "TrainerBackendSession", code: 4)
            }
            scriptURL = packagedWorker.manifest
        } else if descriptor.swiftWorker {
            throw BackendDiagnostic.fixedError("No Swift worker configured for \(descriptor.id).",
                                               domain: "TrainerBackendSession", code: 4)
        } else if let backendScriptURL {
            scriptURL = backendScriptURL
        } else {
            throw BackendDiagnostic.fixedError("No worker entrypoint configured for \(descriptor.id).",
                                               domain: "TrainerBackendSession", code: 1)
        }
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw BackendDiagnostic.fixedError("Backend entrypoint is missing: \(scriptURL.path)",
                                               domain: "TrainerBackendSession", code: 2)
        }
        return scriptURL
    }

    private func startClient(clearStatus: Bool, recoveryNotice: String?) throws {
        guard let configuration else {
            throw BackendDiagnostic.fixedError("Backend session has no start configuration.", domain: "TrainerBackendSession", code: 3)
        }
        guard !terminationRequested, !client.isStarted else { return }
        suppressTerminationError = false
        if clearStatus { setStatus(TrainerBackendStatus()) }
        scopedLogRequestIDs.removeAll(keepingCapacity: true)

        let routeStderr: ((String, String?) -> Void)? = configuration.unscopedBackendLog.map { unscoped in
            { [weak self] text, requestID in
                if let requestID, self?.scopedLogRequestIDs.contains(requestID) == true {
                    configuration.backendLog(text)
                } else {
                    unscoped(text)
                }
            }
        }
        #if MGT_DEVELOPMENT_WORKER
        let entry = developmentWorker?.manifest ?? configuration.scriptURL
        #else
        let entry = configuration.scriptURL
        #endif
        try client.start(
            scriptURL: entry,
            requirement: configuration.descriptor.protocolRequirement,
            onRequestStarted: { [weak self] title, announceSuccess in
                guard let self else { return }
                let interaction = startingInteraction
                startingInteraction = .barrier
                updateStatus {
                    $0.busy = true
                    $0.interaction = interaction
                    $0.operation = title
                    $0.errorCode = nil
                    $0.error = ""
                    $0.errorArguments = []
                    if announceSuccess { $0.notice = "" }
                }
            },
            onReply: { [weak self] reply in
                guard let self else { return }
                #if MGT_DEVELOPMENT_WORKER
                if self.replacingWorker { return } // Private hello, not a module payload.
                #endif
                reply.admittedObservation = self.activeRequestTargetObservationID
                if reply.success { self.automaticRecoveryAttempts = 0 }
                self.updateStatus {
                    $0.backendProtocolVersion = reply.hostProtocolVersion
                    $0.backendModuleProtocolVersion = reply.moduleProtocolVersion
                    $0.protocolCompatible = true
                    $0.busy = false
                }
                let observationBeforeOutcome = self.targetObservationID
                let wasCurrent = reply.admittedObservation == observationBeforeOutcome
                if let failure = reply.failure { self.preserveUnknownOutcome(failure) }
                let epochMatches = reply.admittedObservation == self.targetObservationID
                let retiredByOutcome = wasCurrent && !epochMatches
                reply.retiredByOutcome = retiredByOutcome
                let presence = configuration.targetPresence?()
                switch reply.targetScope {
                case .independent: reply.targetAccepted = true
                case .observation: reply.targetAccepted = epochMatches
                case .process(let pid):
                    reply.targetAccepted = epochMatches && (presence.map {
                        $0.running && ($0.pid == nil || pid == $0.pid)
                    } ?? true)
                }
                let accepted = reply.targetAccepted
                let scopedProcess: Bool
                if case .process(let pid) = reply.targetScope {
                    scopedProcess = presence.map { $0.running && ($0.pid == nil || pid == $0.pid) } ?? true
                } else { scopedProcess = true }
                configuration.logOutcome(id: reply.requestID, command: reply.command, failure: reply.failure,
                    scoped: wasCurrent && scopedProcess)
                let isProcess = reply.targetScope.isProcess
                let requestID = reply.requestID
                let command = reply.command
                func apply(_ payload: [String: Any]) {
                    let started = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
                    if !accepted, let applyStale = configuration.applyStalePayload {
                        // The just-retired current operation already has one
                        // fresh read scheduled. Do not re-run a stale-report
                        // follow-up that may implicitly reconnect. Independent
                        // acknowledged settings/local teardown still apply.
                        if !retiredByOutcome { applyStale(payload, isProcess) }
                    } else {
                        configuration.applyPayload(payload)
                    }
                    BackendOperationProfile.emit("host.payload_apply", id: requestID, command: command,
                        seconds: BackendOperationProfile.now() - started, log: configuration.log)
                }
                let coreOwned = reply.command.hasPrefix("core.")
                if reply.success {
                    if !coreOwned, let result = reply.result {
                        let started = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
                        if configuration.applyDecodedReply?(reply) == true {
                            BackendOperationProfile.emit("host.payload_apply", id: requestID, command: command,
                                seconds: BackendOperationProfile.now() - started, log: configuration.log)
                        } else {
                            apply(result)
                        }
                    }
                    if reply.announceSuccess { self.updateStatus { $0.notice = "host.backend.notice.completed" } }
                } else {
                    if !coreOwned, let state = reply.state {
                        // Declared workbenches may carry a definitive semantic
                        // warning in a failed native receipt. Keep its full
                        // admission and the transport failure below.
                        if standaloneContract == nil || configuration.applyDecodedReply?(reply) != true {
                            apply(state)
                        }
                    }
                    let failure = reply.failure ?? BackendFailure(
                        code: "operation_failed",
                        presentation: "host.backend.error.operationFailed",
                        diagnostic: nil,
                        recoveryPath: nil,
                        presentationArguments: []
                    )
                    if self.activeRequestBelongsToCurrentTarget {
                        self.updateStatus {
                            $0.errorCode = failure.code
                            $0.error = coreOwned ? "host.backend.error.operationFailed" : failure.presentation
                            $0.errorArguments = coreOwned ? [] : failure.presentationArguments
                        }
                    }
                    if !configuration.descriptor.swiftWorker {
                        let diagnostic = failure.diagnostic ?? failure.presentation
                        let write = epochMatches && accepted ? configuration.backendLog
                            : (configuration.unscopedBackendLog ?? configuration.backendLog)
                        write("\(reply.operation.key) failed [\(failure.code)]: \(diagnostic)")
                    }
                }
            },
            onProtocolMismatch: { [weak self] failure in
                self?.preserveUnknownOutcome(failure)
                self?.cancelRecovery()
                self?.updateStatus {
                    $0.protocolCompatible = false
                    $0.backendAvailable = false
                    $0.busy = false
                    $0.errorCode = failure.code
                    $0.error = "host.backend.error.protocolMismatch"
                }
                configuration.logClientFailure("Protocol mismatch", failure)
            },
            onStderr: { clean in configuration.backendLog(clean) },
            onLog: configuration.log,
            onTermination: { [weak self] exitStatus, _ in
                self?.handleTermination(status: exitStatus)
            },
            onClientError: { [weak self] failure, terminal in
                guard let self else { return }
                self.preserveUnknownOutcome(failure)
                if terminal {
                    configuration.logClientFailure("Backend communication ended", failure)
                    let recoveryOwned = self.client.isStarted
                        || self.recoveryTask != nil
                        || self.restartPending
                    self.updateStatus {
                        if recoveryOwned {
                            $0.busy = true
                            $0.interaction = .barrier
                            $0.operation = TrainerTextToken(key: "host.backend.operation.recover")
                            $0.errorCode = nil
                            $0.error = ""
                            $0.errorArguments = []
                            $0.notice = "host.backend.notice.recovering"
                        } else {
                            $0.backendAvailable = false
                            $0.backendProtocolVersion = nil
                            $0.backendModuleProtocolVersion = nil
                            $0.busy = false
                            $0.operation = TrainerTextToken(key: "")
                            $0.errorCode = failure.code
                            $0.error = self.hostClientFailurePresentation(failure)
                            $0.errorArguments = []
                            $0.notice = ""
                        }
                    }
                } else {
                    configuration.logClientFailure("Backend communication error", failure)
                    self.updateStatus {
                        $0.busy = self.client.hasInFlightRequest
                        $0.errorCode = failure.code
                        $0.error = self.hostClientFailurePresentation(failure)
                    }
                }
            },
            onScopedStderr: routeStderr,
            onGreetingDrained: { [weak self] in
                self?.updateStatus {
                    $0.busy = false
                    $0.operation = TrainerTextToken(key: "")
                }
            },
            onLifecycleEvent: { [weak self] event in self?.receiveLogLifecycle(event) },
            onLifecycleCapability: { [weak self] supported in
                if !supported { self?.logLifecycle?.availability(false) }
            }
        )
        #if MGT_DEVELOPMENT_WORKER
        if replacingWorker { return } // Publish only after the replacement's own hello.
        #endif
        lifecycleID = UUID()
        updateStatus {
            $0.backendAvailable = true
            $0.busy = false
            $0.operation = TrainerTextToken(key: "")
            $0.errorCode = nil
            $0.error = ""
            $0.errorArguments = []
            if let recoveryNotice { $0.notice = recoveryNotice }
        }
        renewLogLifecycle()
        recoverUnknownOutcome()
    }

    private func handleTermination(status exitStatus: Int32) {
        guard let configuration else { return }
        lifecycleID = UUID()
        if let previous = logLifecycle {
            logLifecycle = .init(request: .init(subscription: UUID(), running: previous.request.running, pid: previous.request.pid),
                                 event: previous.event, availability: previous.availability)
            previous.availability(nil)
        }
        #if MGT_DEVELOPMENT_WORKER
        if replacingWorker {
            configuration.resetGameState()
            retiredWorker?.resume()
            retiredWorker = nil
            return
        }
        #endif
        let mismatch = !status.protocolCompatible
        let manualRestart = restartPending
        restartPending = false
        let automaticRecovery = !manualRestart
            && !suppressTerminationError
            && !mismatch
            && automaticRecoveryAttempts < maximumAutomaticRecoveryAttempts
        let willRecover = !terminationRequested && (manualRestart || automaticRecovery)

        updateStatus {
            $0.backendAvailable = false
            $0.backendProtocolVersion = nil
            $0.backendModuleProtocolVersion = nil
            if !mismatch { $0.protocolCompatible = true }
            $0.busy = willRecover
            $0.operation = TrainerTextToken(key: willRecover ? "host.backend.operation.recover" : "")
            if !willRecover && !suppressTerminationError && !mismatch {
                $0.errorCode = "backend_terminated"
                $0.error = "host.backend.error.terminated"
            }
        }
        configuration.resetGameState()
        configuration.backendLog(
            "Backend exited status=\(exitStatus) recovery=\(willRecover)"
        )

        suppressTerminationError = false
        if willRecover {
            scheduleRecovery(manual: manualRestart)
        }
    }

    private func scheduleRecovery(manual: Bool) {
        guard !terminationRequested, configuration != nil else { return }
        cancelRecovery()
        if !manual { automaticRecoveryAttempts += 1 }
        let attempt = automaticRecoveryAttempts
        let delay: TimeInterval = manual ? 0.05 : (attempt <= 1 ? 0.25 : 0.8)
        let deadline = SuspendingClock.now + .seconds(delay)
        recoveryTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .suspending) }
            catch { return }
            guard !Task.isCancelled, let self, !self.terminationRequested else { return }
            self.recoveryTask = nil
            do {
                try self.startClient(clearStatus: false, recoveryNotice: manual ? "host.backend.notice.restarted" : "host.backend.notice.recovered")
            } catch {
                self.configuration?.log("Backend recovery startup failed: \(BackendDiagnostic.detail(for: error))")
                if !manual && self.automaticRecoveryAttempts < self.maximumAutomaticRecoveryAttempts {
                    self.scheduleRecovery(manual: false)
                } else {
                    self.updateStatus {
                        $0.backendAvailable = false
                        $0.busy = false
                        $0.operation = TrainerTextToken(key: "")
                        $0.errorCode = "backend_recovery_failed"
                        $0.error = "host.backend.error.recoveryFailed"
                    }
                }
            }
        }
    }

    private func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    private func hostClientFailurePresentation(_ failure: BackendFailure) -> String {
        switch failure.code {
        case "backend_unavailable":
            return "host.backend.error.unavailable"
        case "backend_queue_full":
            return "host.backend.error.queueFull"
        case "backend_send_failed":
            return "host.backend.error.sendFailed"
        case "protocol_mismatch":
            return "host.backend.error.protocolMismatch"
        case "backend_timeout":
            return "host.backend.error.timeout"
        case "backend_protocol_error":
            return "host.backend.error.protocolError"
        default:
            return "host.backend.error.operationFailed"
        }
    }

    private func updateStatus(_ change: (inout TrainerBackendStatus) -> Void) {
        var next = status
        change(&next)
        setStatus(next)
    }

    private func setStatus(_ value: TrainerBackendStatus) {
        var next = value
        if !next.busy { next.interaction = .barrier }
        next.packBlockingRequests = packBlockingRequests
        next.packRepeatableRequests = packRepeatableRequests
        next.requiresTargetRestart = untrustedTargetLifetimeID == targetLifetimeID
        next.targetOwnershipIssue = targetOwnershipIssue
        next.outcomeRevision = outcomeRevision
        let unresolved = uncertainFailure ?? completedUncertainty
        next.unresolvedOutcome = unresolved.map { entry in
            let failure = entry.failure
            let key = failure.code == "outcome_unknown" ? failure.presentation : "host.backend.error.outcomeUnknown"
            return TrainerTextToken(key: key, arguments: failure.presentationArguments).about(entry.operation)
        }
        next.errorOperation = next.errorCode == "outcome_unknown" ? unresolved?.operation : nil
        publishStatus(next)
    }

    private func publishStatus(_ next: TrainerBackendStatus) {
        let previous = status
        status = next
        statusObservers.forEach { $0.observer(previous, next) }
    }
}

#if MGT_DEVELOPMENT_WORKER
extension TrainerBackendSession {
    private func retireDevelopmentWorker() async {
        guard client.isStarted else { return }
        await withCheckedContinuation { continuation in
            retiredWorker = continuation
            stop()
        }
    }

    /// All decisions about the live session stay on its owning actor. Building
    /// and preflighting can take time; repeat admission before retiring anything.
    func replaceDevelopmentWorker(
        rollback: Bool, workspaceOpen: () -> Bool, willRestart: () -> Void
    ) async throws -> [String: Double] {
        typealias Failure = DevelopmentWorker.Failure
        // The legacy candidate's module.json snapshot cannot authorize a
        // standalone declared workbench. The normal pack lifecycle does.
        guard standaloneContract == nil else { throw Failure.standalonePack }
        guard !preparingWorker, let configuration else { throw Failure.busy }
        let generation = lifecycleID
        func admit() throws {
            guard !terminationRequested, !restartPending, recoveryTask == nil, generation == lifecycleID,
                  hasTargetOwnership,
                  client.canHandOff, !status.busy, (client.isRunning || (rollback && startupFailed)) else {
                throw Failure.busy
            }
            guard !workspaceOpen() else { throw Failure.workspace }
        }
        try admit()
        preparingWorker = true
        defer { preparingWorker = false }
        let now = BackendOperationProfile.now
        let started = now()
        let next: (client: BackendClient, artifact: DevelopmentWorker?)
        if rollback {
            guard let previousWorker else { throw Failure.missing }
            next = previousWorker
        } else {
            let candidate = try await DevelopmentWorker.build(gameID: configuration.descriptor.id)
            next = (BackendClient(process: BackendProcess(executableURL: candidate.executable,
                                                         argumentsPrefix: [])), candidate)
        }
        let built = now()
        try await next.artifact?.verify(configuration.descriptor)
        try admit()

        let handingOff = now()
        replacingWorker = true
        defer { replacingWorker = false }
        // A user-initiated rollback can fail too. Protect the outgoing working
        // build, but never replace it with a worker that failed to start.
        if !startupFailed { previousWorker = (client, developmentWorker) }
        willRestart()
        invalidateTargetObservation()
        updateStatus {
            $0.backendAvailable = false
            $0.backendProtocolVersion = nil
            $0.backendModuleProtocolVersion = nil
            $0.busy = true
            $0.interaction = .barrier
            $0.operation = TrainerTextToken(key: "host.restartBackend")
        }
        await retireDevelopmentWorker()
        let retired = now()
        guard !terminationRequested else { throw Failure.busy }
        client = next.client
        developmentWorker = next.artifact
        activeRequestRequiresTrustedTarget = false
        activeRequestID = nil
        activeRequestOperation = nil
        activeRequestTargetLifetimeID = nil
        activeRequestTargetObservationID = nil
        do {
            try startClient(clearStatus: false, recoveryNotice: nil)
            let ok = await withCheckedContinuation { continuation in
                client.sendHello { continuation.resume(returning: $0) }
            }
            guard ok, client.isRunning, !terminationRequested else { throw Failure.startup }
        } catch {
            await retireDevelopmentWorker()
            startupFailed = true
            publishStartupFailure(error, log: configuration.log)
            throw Failure.startup
        }
        let greeted = now()
        startupFailed = false
        automaticRecoveryAttempts = 0
        if rollback { previousWorker = nil }
        lifecycleID = UUID()
        replacingWorker = false
        updateStatus {
            $0.backendAvailable = true
            $0.backendProtocolVersion = client.negotiatedHostProtocolVersion ?? configuration.descriptor.expectedHostProtocolVersion
            $0.backendModuleProtocolVersion = client.negotiatedModuleProtocolVersion ?? configuration.descriptor.requiredModuleProtocolVersion
            $0.protocolCompatible = true
            $0.busy = false
            $0.operation = TrainerTextToken(key: "")
            $0.errorCode = nil
            $0.error = ""
            $0.errorArguments = []
            $0.notice = "host.backend.notice.restarted"
        }
        renewLogLifecycle()
        return ["build_seconds": built - started, "preflight_seconds": handingOff - built,
                "handoff_seconds": retired - handingOff, "hello_seconds": greeted - retired]
    }
}
#endif


/// A game presentation consumes the same lifecycle vocabulary regardless of
/// whether an event comes from a built-in or future installed Worker.
@MainActor
package protocol TrainerLifecycleSource: AnyObject {
    var canObserveLifecycle: Bool? { get }
    var onEvent: ((BackendLifecycleSignal) -> Void)? { get set }
    var onAvailability: ((Bool?) -> Void)? { get set }
    func targetLifetimeChanged(running: Bool, pid: Int32?)
    func start()
    func stop()
}

@MainActor
package final class TrainerWorkerLifecycleSource: TrainerLifecycleSource {
    private let session: TrainerBackendSession
    private let preserveTargetPID: Bool
    private var target: (running: Bool, pid: Int32?)?
    package private(set) var canObserveLifecycle: Bool?
    package var onEvent: ((BackendLifecycleSignal) -> Void)?
    package var onAvailability: ((Bool?) -> Void)?

    package init(session: TrainerBackendSession, preserveTargetPID: Bool = false) {
        self.session = session
        self.preserveTargetPID = preserveTargetPID
    }

    package func targetLifetimeChanged(running: Bool, pid: Int32?) {
        target = (running, pid)
        session.configureLogLifecycle(running: running, pid: pid, preserveTargetPID: preserveTargetPID,
            event: { [weak self] event in self?.onEvent?(event) },
            availability: { [weak self] available in
                self?.canObserveLifecycle = available
                self?.onAvailability?(available)
            })
    }

    package func start() {
        if let target, canObserveLifecycle == false {
            targetLifetimeChanged(running: target.running, pid: target.pid)
        } else if target == nil { targetLifetimeChanged(running: false, pid: nil) }
    }

    package func stop() {
        target = nil
        session.stopLogLifecycle()
        canObserveLifecycle = nil
    }
}
