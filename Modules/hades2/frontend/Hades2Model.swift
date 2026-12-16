import Combine
import Foundation
import Observation
import AppKit
import TrainerCore

struct Hades2RuntimeIssuePresentation: Hashable {
    let featureID: String
    let token: TrainerTextToken
}

enum Hades2RuntimeTextEdit {
    case vital(String, field: String), resource(String), rerolls, element(String)
    case stat(String), counter(String), biomeTime, multiplier(String), gameSpeed
    case gathering(Hades2GatheringFamily), chaosGate
}

// Resident generation tokens are opaque. Swift String equality would merge
// canonically equivalent spellings which the worker treats as different owners.
private struct Hades2CatalogGeneration: Equatable {
    let rawValue: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }
}

@Observable
final class Hades2TrainerModel: TrainerHostModel {
    private static let expectedHostProtocolVersion = Hades2GameModule.descriptor.expectedHostProtocolVersion
    private static let expectedModuleProtocolVersion = Hades2GameModule.descriptor.expectedModuleProtocolVersion
    private struct StatRule {
        let min: Double
        let max: Double
        let integer: Bool
    }
    static let gameSpeedInputRange = Hades2MultiplierKey.gameSpeed.range
    private static let statRules: [String: StatRule] = [
        "grasp": .init(min: 0, max: 999, integer: true),
        "dodge": .init(min: 0, max: 100, integer: false),
        "crit": .init(min: 0, max: 100, integer: false),
        "chargeSpeed": .init(min: 10, max: 1000, integer: false),
        "moveSpeed": .init(min: 10, max: 1000, integer: false),
        "sprintSpeed": .init(min: 10, max: 1000, integer: false),
        "dashSpeed": .init(min: 10, max: 1000, integer: false),
        "attackSpeed": .init(min: 10, max: 1000, integer: false),
        "castRadius": .init(min: 10, max: 1000, integer: false),
        "castDuration": .init(min: 0.3, max: 30, integer: false),
        "attackRange": .init(min: 10, max: 1000, integer: false),
        "specialRange": .init(min: 10, max: 1000, integer: false),
        "dashInterval": .init(min: 0.05, max: 5, integer: false),
        "manaCost": .init(min: 0, max: 1000, integer: false),
        "enemyProjectileSpeed": .init(min: 10, max: 1000, integer: false),
        "manaRegen": .init(min: 0, max: 1000, integer: false),
        "enemyDamage": .init(min: 0, max: 1000, integer: false),
        "enemyHealth": .init(min: 10, max: 1000, integer: false),
    ]
    var connected = false { didSet { projectRequests() } }
    private(set) var editGeneration: UInt64 = 0
    private var activeEditRequest: UUID?
    private var pendingBlockingRequests = 0
    @ObservationIgnored private var pendingSettings = 0
    @ObservationIgnored private var pendingOtherRequests = 0
    let settingPause = TrainerActionPause()
    let idlePause = TrainerActionPause()
    private var activeMaterialStatusRequestID: UUID?
    private var pendingRepeatableSpawns = 0
    private struct BoonRarityIntent: Equatable {
        var target: String
        var forceLegendary: Bool
        var forceDuo: Bool

        mutating func apply(_ observed: Hades2BoonRaritySnapshot) {
            target = observed.target ?? target
            forceLegendary = observed.forceLegendary ?? forceLegendary
            forceDuo = observed.forceDuo ?? forceDuo
        }
    }
    private var pendingFeatureIntents: [Hades2FeatureKey: TrainerDesiredIntents<Bool>] = [:]
    @ObservationIgnored private var pendingBoonRarity: TrainerDesiredIntents<BoonRarityIntent>?
    private struct PendingGameSpeedIntent {
        let requestID: UUID
        let value: Double
        let requiresTrustedTarget: Bool
    }
    private var pendingGameSpeedIntents: [PendingGameSpeedIntent] = []
    private let services: TrainerModuleServices
    private let saveRecovery = TrainerSaveRecoveryState()
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    private let runLogDirectoryURL: URL?
    private var backendSession: TrainerBackendSession { services.session }
    private var logSink: TrainerLogSink { services.logSink }
    @ObservationIgnored private lazy var api = Hades2API(session: backendSession)
    // Offline controls need Core's command admission, while the Host shows
    // transport activity. A request changing busy, operation or feedback must
    // leave offline controls alone.
    private struct BackendAccess: Equatable {
        let admission: TrainerBackendAdmission
        let isStartFailure: Bool

        init(_ status: TrainerBackendStatus) {
            admission = status.admission
            isStartFailure = status.isStartFailure
        }
    }

    private var backendAccess: BackendAccess
    private(set) var backendStatus: TrainerBackendStatus
    private(set) var busy: Bool
    var backendAvailable: Bool { backendAccess.admission.backendAvailable }
    var backendProtocolVersion: Int? { backendStatus.backendProtocolVersion }
    var backendModuleProtocolVersion: Int? { backendStatus.backendModuleProtocolVersion }
    var protocolCompatible: Bool { backendAccess.admission.protocolCompatible }
    // Completed edits retain FIFO order and may be followed by an explicit
    // action. A queued lifecycle/action request closes admission immediately;
    // backend busy remains the Host's truthful transport/lifecycle observation.
    private var canAcceptActionRequest: Bool {
        !terminationRequestedFromHost && pendingBlockingRequests == 0 && (!busy || activeEditRequest != nil)
    }
    var canAcceptRuntimeAction: Bool {
        !backendAccess.admission.requiresTargetRestart && canAcceptActionRequest
    }
    var hostActionPause: TrainerActionPause? { settingPause }

    // Edits that permit a following FIFO action still reserve idle-only
    // controls (e.g. the material editor). A mixed queue is real busy work.
    private func projectRequests() {
        let settingsOnly = pendingSettings > 0 && pendingOtherRequests == 0 && canEditDesired
            && !backendAccess.admission.requiresTargetRestart && !terminationRequestedFromHost
        settingPause.update(settingsOnly: settingsOnly, blocked: !canAcceptRuntimeAction)
        idlePause.update(settingsOnly: settingsOnly, blocked: busy || pendingBlockingRequests > 0)
    }

    enum Availability { case admission, presentation }

    private func permitsAction(_ use: Availability, repeatable: Bool = false) -> Bool {
        guard use == .presentation else { return repeatable ? canQueueAnotherSpawn : canAcceptRuntimeAction }
        return !settingPause.visiblyBlocked || (repeatable && canQueueAnotherSpawn)
    }

    var operation: TrainerTextToken { backendStatus.operation }
    /// Version plus PID as one token. An undetected version is its own key so
    /// the awaiting-detection state survives a language switch.
    var connectionDetailText: Hades2Presentation.Text {
        guard !version.isEmpty else {
            return Hades2Presentation.token("hades2.status.awaitingDetect")
        }
        guard let pid else {
            return Hades2Presentation.token("hades2.status.versionDetail", arguments: [version])
        }
        return Hades2Presentation.token("hades2.status.detailWithPID", arguments: [version, String(pid)])
    }
    var hostActionsEnabled: Bool { canAcceptRuntimeAction && !exiting && protocolCompatible }
    private(set) var runtimeImageRequired = false
    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        guard runtimeImageRequired, !connected, services.targetObservation.isRunning else { return nil }
        return .unavailable(title: TrainerTextToken(key: "host.connectGame"), reason: runtimeImageRequirement)
    }
    var runtimeImageRequirement: TrainerTextToken {
        TrainerTextToken(key: "hades2.status.runtimeImageRequired")
    }
    var canRefreshFromHost: Bool {
        if backendAccess.admission.requiresTargetRestart || status == "restart_required" {
            return !busy && pendingBlockingRequests == 0 && !terminationRequestedFromHost && !exiting && protocolCompatible
        }
        return hostActionsEnabled
    }
    var canAcceptManagementActionsFromHost: Bool { !exiting }
    var canUseLocalManagement: Bool { backendAvailable && protocolCompatible && !exiting }
    var launchActionFromHost: (@MainActor () -> Void)? { { [weak self] in self?.launchGame() } }
    var workbenchSearch = ""
    var numericControlsExpanded = false

    func showWorkbenchSection(_ section: Hades2WorkbenchSection) {
        if section == .values { numericControlsExpanded = true }
        workbenchSearch = ""
    }
    // Hades-owned notice/error are language-neutral tokens. Core-owned failures
    // still arrive as backendStatus strings, which the Host resolves; anything
    // Hades produces itself is a token so it can be re-resolved live.
    private var noticeToken: TrainerTextToken? {
        didSet { if let noticeToken { presentFeedback(noticeToken, tone: .success) } }
    }
    @ObservationIgnored private var transientFailureReceiptID: String?
    private var errorToken: TrainerTextToken? {
        didSet {
            if let errorToken {
                presentFeedback(errorToken, tone: .warning)
            } else {
                transientFailureReceiptID = nil
            }
        }
    }
    /// Host-owned feedback and diagnostics state forwarded from `TrainerModuleServices`.
    var feedbackCenter: TrainerFeedbackCenter { services.feedback }
    var diagnosticsService: TrainerDiagnosticsService { services.diagnostics }
    var feedbackNotice: TrainerFeedbackNotice? { services.feedback.notice }
    var feedbackDetailsPresented: Bool { services.feedback.detailsPresented }
    var feedbackDetailsNoticeID: UUID? { services.feedback.detailsNoticeID }
    var currentIssues: [TrainerCurrentIssue] { services.feedback.currentIssues }
    @ObservationIgnored private var receiptPresentedDuringReply = false
    @ObservationIgnored private var presentedDataMigrationWarning = false
    private(set) var receivedActionResultText: TrainerTextToken?
    private enum RecoveryOutcome: String { case unknown, confirmed, unavailable }
    private var recoveryOutcome: RecoveryOutcome?
    var recoveryText: TrainerTextToken? {
        switch recoveryOutcome {
        case .unknown: TrainerTextToken(key: "hades2.error.restartRequired")
        case .confirmed: TrainerTextToken(key: "hades2.recovery.confirmed")
        case .unavailable: TrainerTextToken(key: "hades2.error.recoveryFailed")
        case nil: nil
        }
    }
    @ObservationIgnored private var recoveryTargetPID: Int?
    private(set) var runtimeIssuePresentations: [Hades2RuntimeIssuePresentation] = []
    @ObservationIgnored private var runtimeFeatureErrors: [String: String] = [:]
    @ObservationIgnored private var runtimeFeaturePresentationTokens: [String: TrainerTextToken] = [:]

    private var localError: String?
    private var localNotice: String?
    var localErrorToken: TrainerTextToken? {
        guard let localError, !localError.isEmpty else { return nil }
        return TrainerTextToken(key: localError)
    }

    /// Host-keyed messages from local actions share the existing banner.
    var error: String {
        get { localError ?? backendStatus.error }
        set {
            // A Core-owned error is newer than anything the model has presented,
            // so a stale Hades-owned token must not keep winning the banner.
            if !newValue.isEmpty {
                errorToken = nil
                if newValue != error {
                    presentFeedback(TrainerTextToken(key: newValue), tone: .warning)
                }
            }
            localError = newValue
        }
    }

    var notice: String {
        get { localNotice ?? backendStatus.notice }
        set {
            if !newValue.isEmpty {
                noticeToken = nil
                if newValue != notice {
                    presentFeedback(TrainerTextToken(key: newValue), tone: .success)
                }
            }
            localNotice = newValue
        }
    }

    var backendErrorText: TrainerTextToken {
        TrainerTextToken(key: error, arguments: localError == nil ? backendStatus.errorArguments : [])
    }
    /// Latest user-facing notice, resolved by the module's presentation layer.
    var noticeText: TrainerTextToken { noticeToken ?? TrainerTextToken(key: "") }
    /// Latest user-facing error, resolved by the module's presentation layer.
    var errorText: TrainerTextToken { errorToken ?? TrainerTextToken(key: "") }
    var pid: Int?
    var version = ""
    var status = "disconnected"
    var scene = "unknown"
    var capabilities: [String: Bool] = [:]
    var activeFeatures: [String: Bool] = [:]
    var dormantFeatures: [String: Bool] = [:]
    var featureSupport: [String: Bool] = [:]
    var invincibility = false
    var infiniteHealth = false
    var infiniteMana = false
    var infiniteMoney = false
    var infiniteRerolls = false
    var instantCastCooldown = false
    var hexAlwaysReady = false
    var infiniteAmmo = false
    var autoMiniGames = false
    private(set) var gardenScopeToken: String?
    var boonRarityEnabled = false
    var forceEnableRerolls = false
    var damageMultiplier = Hades2MultiplierKey.damageMultiplier.defaultValue
    // The backend reports the durable desired speed, not a live speed observation.
    private var acknowledgedGameSpeed = Hades2MultiplierKey.gameSpeed.defaultValue
    var gameSpeed: Double { pendingGameSpeedIntents.last?.value ?? acknowledgedGameSpeed }
    var boonRarityTarget = "Heroic"
    // These wire keys now mean force one currently eligible special boon
    // into the native three-choice pool.
    var boonForceLegendary = false
    var boonForceDuo = false
    var occurrenceTargets: [Hades2OccurrenceTarget] = []
    private(set) var worldActionExits: [Hades2WorldExit] = []
    private(set) var worldOccurrence: Hades2WorldOccurrenceLease?
    var selectedWorldExitToken = ""
    var selectedWorldExitTarget = ""
    var health: Double?
    var maxHealth: Double?
    var healthLocked = false
    var mana: Double?
    var maxMana: Double?
    var manaLocked = false
    var armor: Double?
    var armorLocked = false
    var spellCharge: Double?
    var biomeTime: Double?
    var biomeTimeLocked = false
    var spellChargeCost: Double?
    var money: Double?
    @ObservationIgnored var runCount: Int?
    var warning = ""
    private(set) var warningArguments: [String: [String]] = [:]
    var runtimeIssue = ""
    var moneyLocked = false
    var moneyMultiplier = Hades2MultiplierKey.moneyMultiplier.defaultValue
    var moneyMultiplierEnabled = false
    var resourceMultiplier = Hades2MultiplierKey.resourceMultiplier.defaultValue
    var resourceMultiplierEnabled = false
    var rerolls: Double?
    var rerollsLocked = false
    private(set) var chaosGateProbability: Double?
    private(set) var gatheringProbabilities: [Hades2GatheringFamily: Double] = [:]
    private(set) var gatheringTargets: [Hades2GatheringFamily: Hades2GatheringTarget] = [:]
    private(set) var chaosGateTarget: Hades2GatheringTarget?
    private(set) var facilityOptions: [Hades2ChamberFacility] = []
    private(set) var facilityReason: String?
    var selectedFacilityID = ""
    var boons: [BoonOption] = []
    private var cachedBoonDefinitions: [BoonOption] = []
    @ObservationIgnored private var observedCatalogGeneration: Hades2CatalogGeneration?
    @ObservationIgnored private var loadedCatalogGeneration: Hades2CatalogGeneration?
    @ObservationIgnored private var requestedCatalogGeneration: Hades2CatalogGeneration?
    var selectedOlympianReward = ""
    var selectedPickupReward = ""
    var selectedSpecialReward = ""
    var selectedExactBoon = ""
    var exactBoonSearch = ""
    var selectedChaosBlessing = ""
    var selectedChaosCurse = ""
    /// Session-held exact-acquisition settings; never persisted with desired
    /// natural-offer boon rarity, Preferences or Profiles.
    var acquisitionRarity = "Heroic"
    var acquisitionLevel = "1"
    private(set) var acquisitionTarget: Hades2AcquisitionTarget = .exact
    private(set) var acquisitionRarityAdjustment: TrainerOrderedOptionResolution.Adjustment = .none
    private(set) var acquisitionReviewAction: AcquisitionAction?
    private(set) var nativeRarityOrder: [String] = []
    @ObservationIgnored private var resolvedAcquisitionSignature: String?
    @ObservationIgnored private var acquisitionLevelIdentity: String?
    var selectedNextOccurrenceTarget = ""
    var statSupport: [String: Bool] = [:]
    var statAvailable: [String: Bool] = [:]
    private(set) var desiredLocks = Hades2DesiredLocksSnapshot()
    private(set) var observedStatTargets: [String: Double] = [:]
    var graspValue: Double?
    var dodgeValue: Double?
    var critValue: Double?
    var chargeSpeedValue: Double?
    var moveSpeedValue: Double?
    var sprintSpeedValue: Double?
    var dashSpeedValue: Double?
    var attackSpeedValue: Double?
    private(set) var boonStats: [Hades2BoonStat: Hades2StatSnapshot] = [:]
    var manaRegenValue: Double?
    var enemyDamageValue: Double?
    var enemyHealthValue: Double?
    var graspLocked = false
    var dodgeLocked = false
    var critLocked = false
    var chargeSpeedLocked = false
    var moveSpeedLocked = false
    var sprintSpeedLocked = false
    var dashSpeedLocked = false
    var attackSpeedLocked = false
    var manaRegenLocked = false
    var enemyDamageLocked = false
    var enemyHealthLocked = false
    /// Current-run trait/buff inventory, projected from live runtime state.
    var currentRunTraits: [CurrentRunTrait] = []
    var selectedManagedTraitID = ""
    var selectedManagedTrait: CurrentRunTrait? {
        currentRunTraits.first { $0.id == selectedManagedTraitID }
    }
    /// The identity scope the runtime reported, so the UI never implies a
    /// durable identifier the runtime has not proven.
    var currentRunTraitScope: CurrentRunTraitScope = .currentRun
    private(set) var elements = ElementCount.inDisplayOrder([])
    var profiles: [TrainerProfileEntry] = []
    var diagnostics: [TrainerDiagnosticCheck] = []
    var resources: [MaterialResource] = []
    // Only a versioned native snapshot provides definitions for detached browsing.
    private var cachedMaterialDefinitions: [MaterialResource.Definition] = []
    @ObservationIgnored private var materialDefinitionsVersion: String?
    @ObservationIgnored private var materialObservationVersion: String?
    var materialDefinitions: [MaterialResource.Definition] {
        if connected && !resources.isEmpty { return resources.map(\.definition) }
        return cachedMaterialDefinitions
    }
    private var shortcutStore: Hades2ShortcutStore
    private(set) var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    private(set) var profileShortcutWarning: TrainerTextToken?
    var exiting = false { didSet { projectRequests() } }
    var shortcutSettingsPresented = false
    var profilesPresented = false
    var diagnosticsPresented = false

    @ObservationIgnored private lazy var runLogWatcher = Hades2RunLogWatcher(directoryURL: runLogDirectoryURL) { [weak self] event in
        self?.handleRunLogEvent(event)
    }
    @ObservationIgnored private var pendingRunReadySignal = false
    @ObservationIgnored private var launchAttachGate = Hades2LaunchAttachGate()
    @ObservationIgnored private var hotkeys: GlobalHotkeys?
    @ObservationIgnored private var presentedActionReceipt: Hades2ActionReceipt?
    var canSetFeature: Bool { connected && capabilities["setFeature"] == true && !exiting }
    private var worldActionsSupported: Bool {
        connected && capabilities["worldActions"] == true && !exiting && protocolCompatible
    }
    var canApplyWorldAction: Bool {
        worldActionsSupported && canAcceptRuntimeAction
    }
    var activeWorldOccurrenceTarget: String? { worldOccurrence?.target }
    var canApplyWorldExit: Bool {
        canApplyWorldAction && selectedWorldExit != nil
    }
    var selectedWorldExit: Hades2WorldExit? {
        worldActionExits.first { $0.doorToken == selectedWorldExitToken }
    }
    var selectedWorldExitLease: Hades2WorldActionLease? { selectedWorldExit?.activeLease }
    var selectedWorldExitWillUndo: Bool {
        guard let lease = selectedWorldExitLease else { return false }
        return selectedWorldExitChoice == lease.choice
    }
    var canSelectWorldExitTarget: Bool {
        guard canSelectWorldExit, let exit = selectedWorldExit else { return false }
        return exit.defaultChoice != nil
    }
    /// The Target menu's current room type + reward choice.
    var selectedWorldExitChoice: Hades2WorldExitChoice? { Hades2WorldExitChoice(id: selectedWorldExitTarget) }
    var canSelectWorldExit: Bool {
        worldActionsSupported && !worldActionExits.isEmpty
    }
    var canSelectWorldOccurrence: Bool {
        worldActionsSupported && (!occurrenceTargets.isEmpty || activeWorldOccurrenceTarget != nil)
    }
    var canSelectWorldOccurrenceTarget: Bool {
        worldActionsSupported && activeWorldOccurrenceTarget == nil && !occurrenceTargets.isEmpty
    }
    var selectedWorldExitActionUnavailable: TrainerTextToken? { selectedWorldExitActionUnavailable(for: .admission) }
    func selectedWorldExitActionUnavailable(for use: Availability) -> TrainerTextToken? {
        guard worldActionsSupported else { return presentation("hades2.error.worldActionUnavailable") }
        guard let exit = selectedWorldExit else { return presentation("hades2.worldActions.noExit") }
        guard permitsAction(use) else { return presentation("hades2.workbench.unavailable") }
        if selectedWorldExitWillUndo || selectedWorldExitChoice.map(exit.isEnabled) == true { return nil }
        return presentation("hades2.worldActions.noTarget")
    }
    var selectedWorldExitActionAvailable: Bool { selectedWorldExitActionUnavailable == nil }

    var occurrenceActionUnavailable: TrainerTextToken? { occurrenceActionUnavailable(for: .admission) }
    func occurrenceActionUnavailable(for use: Availability) -> TrainerTextToken? {
        guard worldActionsSupported else { return presentation("hades2.error.worldActionUnavailable") }
        guard permitsAction(use) else { return presentation("hades2.workbench.unavailable") }
        if activeWorldOccurrenceTarget != nil || occurrenceTargets.contains(where: { $0.id == selectedNextOccurrenceTarget }) {
            return nil
        }
        return presentation("hades2.worldActions.noTarget")
    }
    var occurrenceActionAvailable: Bool { occurrenceActionUnavailable == nil }
    /// Core admits a desired edit from the command contract: backend,
    /// protocol, target ownership, and target trust only while connected.
    var desiredEditUnavailableReason: TrainerTextToken? {
        backendAccess.admission.issue(for: Hades2Command.setDesired, connected: connected)
    }
    var canEditDesired: Bool { !exiting && desiredEditUnavailableReason == nil }
    func canSetVital(_ vital: String) -> Bool {
        let key: String
        switch vital {
        case "health": key = "setHealth"
        case "mana": key = "setMana"
        case "armor": key = "setArmor"
        default: return false
        }
        return connected && capabilities[key] == true && !exiting
    }
    var canSetRerolls: Bool { connected && capabilities["setRerolls"] == true && !exiting }
    var canSetSpellCharge: Bool { connected && capabilities["setSpellCharge"] == true && !exiting }
    var canSetBiomeTime: Bool { connected && capabilities["setBiomeTime"] == true && !exiting }
    var resourceEditUnavailableReason: TrainerTextToken? {
        guard connected else { return nil }
        return backendAccess.admission.issue(for: Hades2Command.setResource, connected: connected)
    }
    var canSetResource: Bool {
        connected && capabilities["setResource"] == true && !exiting && resourceEditUnavailableReason == nil
    }
    func canEditVital(_ vital: String, field: String) -> Bool {
        canSetVital(vital) && vitalValue(vital, field: field) != nil
    }
    // Materials follow the loaded save.
    var canMutateMaterials: Bool { canSetResource && !terminationRequestedFromHost }
    var canUseMaterialEditor: Bool {
        canMutateMaterials && !busy && pendingBlockingRequests == 0
    }
    var presentsMaterialEditor: Bool { canMutateMaterials && !idlePause.visiblyBlocked }
    // Keep a suspended amount draft while ready or during an actual status
    // read, not during a write that can return a new balance.
    var preservesMaterialDraft: Bool {
        canMutateMaterials && (canUseMaterialEditor || activeMaterialStatusRequestID != nil)
    }
    var canEditRunGold: Bool { canSetResource && money != nil }
    var canEditRerolls: Bool { canSetRerolls && rerolls != nil }
    var canEditSpellCharge: Bool { canSetSpellCharge && spellCharge != nil }
    var canEditBiomeTime: Bool { canSetBiomeTime && biomeTime != nil }
    func canChangeBiomeTimeLock(_ locked: Bool) -> Bool {
        connected && !exiting && (!locked || (canEditBiomeTime && (biomeTime ?? 0) > 0))
    }
    // Consecutive drop requests remain individually queued while unrelated
    // modal/lifecycle actions retain the existing single-flight barrier.
    private var canQueueAnotherSpawn: Bool {
        canAcceptRuntimeAction || (
            pendingRepeatableSpawns > 0 && pendingRepeatableSpawns == pendingBlockingRequests
        )
    }
    var canSpawnReward: Bool { canSpawnReward(for: .admission) }
    func canSpawnReward(for use: Availability) -> Bool {
        connected && capabilities["spawnReward"] == true && permitsAction(use, repeatable: true) && !exiting
    }
    var canAcquireExactReward: Bool { canAcquireExactReward(for: .admission) }
    func canAcquireExactReward(for use: Availability) -> Bool {
        connected && capabilities["acquireExactReward"] == true && permitsAction(use, repeatable: true) && !exiting
    }
    var canAcquireChaosPair: Bool { canAcquireChaosPair(for: .admission) }
    func canAcquireChaosPair(for use: Availability) -> Bool {
        connected && capabilities["acquireChaosPair"] == true && permitsAction(use) && !exiting
    }
    var canMutateTraits: Bool { canMutateTraits(for: .admission) }
    func canMutateTraits(for use: Availability) -> Bool {
        connected && capabilities["traitMutation"] == true && permitsAction(use) && !exiting
    }
    var openSellTraitsUnavailable: TrainerTextToken? { openSellTraitsUnavailable(for: .admission) }
    func openSellTraitsUnavailable(for use: Availability) -> TrainerTextToken? {
        guard connected, !exiting else { return presentation("hades2.workbench.unavailable") }
        guard capabilities["sellTraits"] == true else { return presentation("hades2.error.sellNeedsTraitOwner") }
        return permitsAction(use) ? nil : presentation("hades2.workbench.unavailable")
    }
    var canOpenSellTraits: Bool { openSellTraitsUnavailable == nil }
    var canOpenSpecialChoice: Bool { canOpenSpecialChoice(for: .admission) }
    func canOpenSpecialChoice(for use: Availability) -> Bool {
        connected && capabilities["specialChoice"] == true && permitsAction(use) && !exiting
    }
    // A validated snapshot also supplies build definitions for navigation
    // when the runtime owner goes away. All execution uses the live catalog.
    var browsableBoons: [BoonOption] {
        if boons.isEmpty { return cachedBoonDefinitions }
        return connected ? boons : boons.filter(\.browsableWithoutRuntime)
    }

    var exactBoonOptions: [BoonOption] {
        browsableBoons.filter { $0.group == "exact" }
    }

    func canSpawnBoon(_ id: String, for use: Availability = .admission) -> Bool {
        canSpawnReward(for: use) && boons.contains { $0.id == id }
    }

    var canAcquireSelectedExactBoon: Bool { canAcquireSelectedExactBoon(for: .admission) }
    func canAcquireSelectedExactBoon(for use: Availability) -> Bool {
        canAcquireExactReward(for: use) && liveExactBoon != nil
    }

    var canAcquireSelectedChaosPair: Bool { canAcquireSelectedChaosPair(for: .admission) }
    func canAcquireSelectedChaosPair(for use: Availability) -> Bool {
        canAcquireChaosPair(for: use) && liveChaosPair != nil
    }

    private var liveExactBoon: BoonOption? { selectedExactBoon(in: boons) }

    private var liveChaosPair: (blessing: BoonOption, curse: BoonOption)? {
        guard let blessing = boons.first(where: {
            $0.id == selectedChaosBlessing && $0.group == "exact"
                && $0.acquisitionMode == "chaosBlessing" && !$0.targetID.isEmpty
        }), let curse = boons.first(where: {
            $0.id == selectedChaosCurse && $0.group == "exact"
                && $0.acquisitionMode == "chaosCurse" && !$0.targetID.isEmpty
        }) else { return nil }
        return (blessing, curse)
    }

    var genericExactBoonOptions: [BoonOption] {
        exactBoonOptions.filter(Self.isGenericExactBoon).catalogOrdered()
    }

    var filteredExactBoonOptions: [BoonOption] { exactBoonMatches(in: genericExactBoonOptions) }

    var visibleExactBoon: BoonOption? { selectedExactBoon(in: browsableBoons) }

    private func selectedExactBoon(in catalog: [BoonOption]) -> BoonOption? {
        guard let option = catalog.first(where: {
            $0.id == selectedExactBoon && $0.group == "exact" && Self.isGenericExactBoon($0)
        }) else { return nil }
        return exactBoonMatches(in: [option]).first
    }

    private static func isGenericExactBoon(_ option: BoonOption) -> Bool {
        option.acquisitionMode != "chaosBlessing" && option.acquisitionMode != "chaosCurse"
    }

    private func exactBoonMatches(in options: [BoonOption]) -> [BoonOption] {
        if exactBoonSearch.allSatisfy(\.isWhitespace) { return options }
        return TrainerWorkbenchSearch.matches(exactBoonSearch, entries: options) { option in
            [
                option.name, option.englishName, option.targetID, option.id,
                option.sourceId, option.sourceName, option.sourceEnglishName,
                option.sectionTitle, option.englishSectionTitle, option.category, option.englishCategory,
                option.sourceGroup?.title ?? "", option.sourceGroup?.englishTitle ?? "",
            ]
        }
    }

    var specialRewardOptions: [BoonOption] {
        Self.specialRewards(in: browsableBoons)
    }

    private static func specialRewards(in boons: [BoonOption]) -> [BoonOption] {
        let specials = boons.filter { $0.group == "special" }
        var seenSources = Set<String>()
        var nativeActions: [BoonOption] = []
        // Individual exact traits have moved out of Character Rewards, but the
        // same source rows still carry the authoritative native-choice support
        // bit. Synthesize each source entry once without reintroducing the
        // individual exact targets into the mixed list.
        for option in boons where option.nativeChoice && !option.sourceId.isEmpty {
            guard seenSources.insert(option.sourceId).inserted else { continue }
            nativeActions.append(BoonOption(
                id: "native-choice:\(option.sourceId)",
                name: option.nativeChoiceTitle.isEmpty ? option.sectionTitle : option.nativeChoiceTitle,
                englishName: option.nativeChoiceEnglishTitle.isEmpty ? option.englishSectionTitle : option.nativeChoiceEnglishTitle,
                category: option.category,
                englishCategory: option.englishCategory,
                kind: "native_choice",
                group: "special",
                targetID: "",
                officialName: true,
                sectionTitle: option.sectionTitle,
                englishSectionTitle: option.englishSectionTitle,
                sourceId: option.sourceId,
                sourceName: option.sourceName,
                sourceEnglishName: option.sourceEnglishName,
                nativeChoice: true,
                nativeChoiceTitle: option.nativeChoiceTitle,
                nativeChoiceEnglishTitle: option.nativeChoiceEnglishTitle,
                acquisitionMode: "",
                rarities: [],
                supportsLevel: false,
                sortSection: option.sortSection,
                sortGroup: option.sortGroup,
                sortOrder: Int.min
            ))
        }
        return specials + nativeActions
    }
    private var selectedSpecialBoon: BoonOption? {
        Self.specialRewards(in: boons).first { $0.id == selectedSpecialReward }
    }
    var canPerformSelectedSpecialReward: Bool { canPerformSelectedSpecialReward(for: .admission) }
    func canPerformSelectedSpecialReward(for use: Availability) -> Bool {
        guard let option = selectedSpecialBoon else { return false }
        return option.kind == "native_choice" ? canOpenSpecialChoice(for: use) : canSpawnReward(for: use)
    }
    var canSetStats: Bool { connected && capabilities["setStats"] == true && !exiting }
    func isStatLocked(_ stat: String) -> Bool {
        switch stat {
        case "grasp": graspLocked
        case "dodge": dodgeLocked
        case "crit": critLocked
        case "chargeSpeed": chargeSpeedLocked
        case "moveSpeed": moveSpeedLocked
        case "sprintSpeed": sprintSpeedLocked
        case "dashSpeed": dashSpeedLocked
        case "attackSpeed": attackSpeedLocked
        case "manaRegen": manaRegenLocked
        case "enemyDamage": enemyDamageLocked
        case "enemyHealth": enemyHealthLocked
        default: Hades2BoonStat(rawValue: stat).flatMap { boonStats[$0]?.locked } ?? false
        }
    }
    func statValue(_ stat: String) -> Double? {
        switch stat {
        case "grasp": graspValue
        case "dodge": dodgeValue
        case "crit": critValue
        case "chargeSpeed": chargeSpeedValue
        case "moveSpeed": moveSpeedValue
        case "sprintSpeed": sprintSpeedValue
        case "dashSpeed": dashSpeedValue
        case "attackSpeed": attackSpeedValue
        case "manaRegen": manaRegenValue
        case "enemyDamage": enemyDamageValue
        case "enemyHealth": enemyHealthValue
        default: Hades2BoonStat(rawValue: stat).flatMap { boonStats[$0]?.value }
        }
    }
    func canEditStat(_ stat: String) -> Bool {
        guard canSetStats else { return false }
        if Hades2BoonStat(rawValue: stat) != nil {
            return statSupport[stat] == true && statAvailable[stat] == true
        }
        return statSupport[stat] != false && statAvailable[stat] != false
    }
    func canLockStat(_ stat: String) -> Bool {
        canEditStat(stat) && (isStatLocked(stat) || statValue(stat) != nil)
    }
    var canSetElements: Bool { connected && capabilities["setElements"] == true && !exiting }
    func supportsFeature(_ key: Hades2FeatureKey) -> Bool { featureSupport[key.rawValue] ?? true }
    func isFeatureActivationPending(_ key: Hades2FeatureKey) -> Bool { pendingFeatureIntents[key] != nil }
    var ready: Bool { canSetFeature }
    /// Language-neutral status key. The Host renders it, so switching language
    /// updates the connection card without a backend round trip.
    var statusTitle: Hades2Presentation.Text {
        if exiting { return Hades2Presentation.token("hades2.manage.exiting") }
        if backendAccess.isStartFailure {
            return Hades2Presentation.token("hades2.status.backendStopped")
        }
        switch status {
        case "ready":
            if scene == "crossroads" { return Hades2Presentation.token("hades2.status.crossroads") }
            if scene == "run" { return Hades2Presentation.token("hades2.status.run") }
            return Hades2Presentation.token("hades2.status.operable")
        case "waiting":
            if scene == "loading" { return Hades2Presentation.token("hades2.status.loading") }
            if scene == "main_menu" { return Hades2Presentation.token("hades2.status.mainMenu") }
            return Hades2Presentation.token("hades2.status.awaitingScene")
        case "not_running": return Hades2Presentation.token("hades2.status.notRunning")
        case "not_installed": return Hades2Presentation.token("hades2.status.notInstalled")
        case "incompatible": return Hades2Presentation.token("hades2.status.incompatible")
        case "restart_required": return Hades2Presentation.token("hades2.status.restartRequired")
        case "backend_stopped": return Hades2Presentation.token("hades2.status.backendStopped")
        case "disconnected": return Hades2Presentation.token("hades2.status.disconnected")
        // An unknown status is backend-owned machine identity, not copy, so it
        // is reported as-is instead of being looked up as a presentation key.
        default: return TrainerTextToken(key: status)
        }
    }

    init(services: TrainerModuleServices, runLogDirectoryURL: URL? = nil,
         shortcutDefaults: UserDefaults = .standard) {
        self.services = services
        self.runLogDirectoryURL = runLogDirectoryURL
        self.shortcutStore = Hades2ShortcutStore(defaults: shortcutDefaults)
        self.backendStatus = services.backendStatus
        self.busy = services.backendStatus.busy
        self.backendAccess = BackendAccess(services.backendStatus)
        projectRequests()
        services.backendStatusTransitions
            .sink { [weak self] _, current in
                guard let self else { return }
                self.applyBackendStatus(current)
                if !current.busy {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.consumeDeferredLaunchAttachIfPossible()
                        self.consumeRunLogReadySignalIfPossible()
                    }
                }
            }
            .store(in: &subscriptions)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.installHotkeys()
        }
    }

    func makeSaveEditorModel(snapshotID: String? = nil) -> Hades2SaveEditorModel {
        Hades2SaveEditorModel(session: backendSession, snapshotID: snapshotID, repairState: saveRecovery)
    }

    func connectFromHost(reason: TrainerHostConnectReason) {
        guard !connected, backendAvailable, hostActionsEnabled, !runtimeImageRequired else { return }
        switch reason {
        case .manual:
            launchAttachGate.cancel()
            connect(recoverLostAttach: true)
        case .automatic(let targetJustLaunched):
            connectAutomatically(targetJustLaunched: targetJustLaunched)
        }
    }

    func disconnectFromHost() {
        guard connected, backendAvailable, hostActionsEnabled else { return }
        launchAttachGate.cancel()
        invalidateTextEdits()
        let targetAtRequest = services.targetObservation
        send(.disconnect, title: "host.disconnectGame", onReply: { [weak self] reply in
            // A verified detach still settles for this process after a Lua reset.
            guard let self, self.connected, self.services.targetObservation == targetAtRequest,
                  reply.success, let result = reply.result, result["connected"] as? Bool == false else { return }
            if let detachedPID = result["pid"] as? Int,
               let expectedPID = targetAtRequest.processIdentifier, detachedPID != Int(expectedPID) { return }
            self.applyBackendPayload(result)
        })
    }

    private func connectAutomatically(targetJustLaunched: Bool) {
        if launchAttachGate.deferUntilReady(
            targetJustLaunched: targetJustLaunched,
            canObserveLifecycle: runLogWatcher.canObserveLifecycle
        ) {
            runLogWatcher.start()
            status = "waiting"
            scene = "loading"
            // The gate retains native readiness independently of the Backend
            // worker, including events observed before this Host request.
            consumeDeferredLaunchAttachIfPossible()
            return
        }
        connect()
    }

    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {
        diagnostics = []
        retireTargetBoundSpeedIntents()
        if connected || pid != nil || recoveryText != nil {
            resetTargetObservation()
            status = observation.isRunning ? "disconnected" : "not_running"
        }
        recoveryOutcome = nil
        recoveryTargetPID = nil
        launchAttachGate.targetLifetimeChanged()
        pendingRunReadySignal = false
        runLogWatcher.targetLifetimeChanged(running: observation.isRunning)
    }

    func refreshFromHost() {
        if backendAccess.admission.requiresTargetRestart || status == "restart_required" {
            send(.observeStatus, title: "host.refreshStatus", announceSuccess: false)
        } else {
            send(connected ? .status : .scan, title: "host.refreshStatus")
        }
    }

    func targetOwnershipAcquiredFromHost() {
        backendAccess = BackendAccess(services.backendStatus)
        send(.reloadPreferences, title: "host.refreshStatus", announceSuccess: false)
    }

    func hostDidBecomeActive() {
        // The game can consume a one-shot without resetting its Lua runtime.
        guard connected,
              status == "waiting" || worldOccurrence != nil,
              backendAvailable,
              !busy,
              !exiting, !terminationRequestedFromHost else { return }
        send(.status, title: "hades2.op.probeScene", announceSuccess: false)
    }

    private var terminationRequestedFromHost = false { didSet { projectRequests() } }
    @ObservationIgnored private var terminationTargetObservation: TrainerTargetObservation?

    func beginTerminationFromHost() {
        guard !terminationRequestedFromHost else { return }
        terminationRequestedFromHost = true
        terminationTargetObservation = services.targetObservation
        launchAttachGate.cancel()
    }

    private func handleRunLogEvent(_ event: Hades2RunLogEvent) {
        guard !exiting, !terminationRequestedFromHost else { return }
        let runtimeEventName: String
        switch event {
        case .mainMenu:
            runtimeEventName = "main_menu"
        case .runtimeReset:
            runtimeEventName = "runtime_reset"
        case .runtimeReady:
            runtimeEventName = "runtime_ready"
        }
        appendLog("runtime event=\(runtimeEventName)", source: "RUNTIME")
        switch event {
        case .mainMenu, .runtimeReset:
            // The native log watcher still owns generation evidence while
            // detached, so stale readiness cannot leak into a newer launch.
            pendingRunReadySignal = false
            launchAttachGate.observeRuntimeReset()
            guard connected else { return }
            // Entering the menu retires the observed owner even if the
            // resident does not emit a separate Lua reset for this process.
            backendSession.invalidateTargetObservation()
            if event == .runtimeReset {
                retireTargetBoundSpeedIntents()
            }
            // The native event, not the reset acknowledgement, ends this
            // catalog's live owner. Static definitions remain browseable.
            retireLiveBoonCatalog()
            invalidateTextEdits()
            diagnostics = []
            status = "waiting"
            scene = event == .mainMenu ? "main_menu" : "loading"
            activeFeatures = [:]
            dormantFeatures = Dictionary(uniqueKeysWithValues:
                Hades2FeatureKey.allCases.filter { desiredFeatureEnabled($0) }.map { ($0.rawValue, true) }
            )
            capabilities = capabilities.mapValues { _ in false }
            capabilities["diagnostics"] = true
            statAvailable = statAvailable.mapValues { _ in false }
            if event == .runtimeReset {
                send(.runtimeReset, title: "hades2.op.recordRuntimeReset", announceSuccess: false)
            }
        case .runtimeReady:
            // Remember readiness even before Host/backend has delivered the
            // deferred launch intent. This signal is reset by the next native
            // main-menu/runtime-reset event or by a fresh manual connection.
            pendingRunReadySignal = true
            launchAttachGate.observeRuntimeReady()
            if launchAttachGate.isPending {
                consumeDeferredLaunchAttachIfPossible()
                return
            }
            guard connected else { return }
            consumeRunLogReadySignalIfPossible()
        }
    }

    private func consumeDeferredLaunchAttachIfPossible() {
        guard !terminationRequestedFromHost, !backendAccess.admission.requiresTargetRestart else { return }
        guard launchAttachGate.consumeIfEligible(
            backendAvailable: backendAvailable,
            busy: busy,
            connected: connected,
            exiting: exiting
        ) else { return }
        // The game has finished an observed boot/reset load cycle, so the
        // initial debugger attach and first runtime probe can now run together.
        connect()
    }

    private func consumeRunLogReadySignalIfPossible() {
        guard !terminationRequestedFromHost, !backendAccess.admission.requiresTargetRestart else { return }
        guard Hades2RunLogRefreshGate.shouldConsume(
            pending: pendingRunReadySignal,
            connected: connected,
            backendAvailable: backendAvailable,
            busy: busy,
            exiting: exiting
        ) else { return }
        pendingRunReadySignal = false
        send(.status, title: "hades2.op.probeScene", announceSuccess: false,
             completion: { [weak self] _ in
                 self?.consumeRunLogReadySignalIfPossible()
             })
    }

    private func connect(recoverLostAttach: Bool = false) {
        pendingRunReadySignal = false
        runLogWatcher.start()
        send(.connect(probeRuntime: true, recoverLostAttach: recoverLostAttach),
             title: "host.connectGame",
             completion: { [weak self] _ in
                 guard let self else { return }
                 self.runLogWatcher.start()
                 self.consumeRunLogReadySignalIfPossible()
             })
    }

    func launchGame() { send(.launch, title: "host.launchGame") }
    func prepareDebugging() { send(.prepare, title: "hades2.manage.prepareSigning") }
    func restoreOriginalSignature() { send(.restore, title: "hades2.manage.restoreSigning") }
    var canDisableAll: Bool {
        !exiting && backendAccess.admission.issue(
            for: connected ? Hades2Command.disableAll : .resetDesired, connected: connected
        ) == nil && canAcceptActionRequest
    }

    func disableAll(completion: ((Bool) -> Void)? = nil) {
        guard canDisableAll else {
            completion?(false)
            return
        }
        if connected {
            sendBarrier(.disableAll, title: "host.disableAll", completion: completion)
        } else {
            sendBarrier(.resetDesired, title: "host.disableAll", announceSuccess: false) { [weak self] success in
                if let self, success {
                    self.noticeToken = self.presentation("hades2.disableAllPending")
                }
                completion?(success)
            }
        }
    }

    func backendWillRestart() {
        invalidateTextEdits()
        activeMaterialStatusRequestID = nil
        error = ""
        errorToken = nil
        notice = ""
        noticeToken = nil
    }

    func backendDidStart() {
        send(.scan, title: "hades2.op.detectGame")
    }

    func backendDidStop() {
        resetTargetObservation()
        services.feedback.clearNotice()
        for (key, intents) in pendingFeatureIntents {
            self[keyPath: key.modelKeyPath] = intents.acknowledged
        }
        pendingFeatureIntents.removeAll()
        if let pendingBoonRarity { boonRarityIntent = pendingBoonRarity.acknowledged }
        pendingBoonRarity = nil
        pendingGameSpeedIntents.removeAll()
        pendingRunReadySignal = false
        noticeToken = nil
        errorToken = nil
        presentedActionReceipt = nil
        receivedActionResultText = nil
        diagnostics = []
        notice = ""
        status = "backend_stopped"
    }

    private func resetTargetObservation() {
        selectedManagedTraitID = ""
        runtimeImageRequired = false
        connected = false
        scene = "unknown"
        capabilities = [:]
        featureSupport = [:]
        statSupport = [:]
        statAvailable = [:]
        // Observable state, so it cannot outlive the backend that produced it.
        // The next payload repopulates it; until then an empty list means
        // "not observed yet" rather than the previous run's traits.
        currentRunTraits = []
        currentRunTraitScope = .currentRun
        retireRoomActionTargets()
        invalidateTextEdits()
        pid = nil
        // Empty means "not detected yet"; the connection detail resolves that as
        // its own key, so a restart returns to the awaiting-detection state.
        version = ""
        warning = ""
        warningArguments = [:]
        runtimeIssue = ""
        runtimeIssuePresentations = []
        runtimeFeatureErrors = [:]
        runtimeFeaturePresentationTokens = [:]
        materialObservationVersion = nil
        retireLiveBoonCatalog()
        retireObservedValues()
    }

    // A lost reply invalidates the pre-action values, not the connection
    // or the saved targets. A confirmed result with a lost ACK stays valid.
    private func retireObservedValues() {
        activeFeatures = [:]
        dormantFeatures = [:]
        health = nil
        maxHealth = nil
        mana = nil
        maxMana = nil
        armor = nil
        money = nil
        rerolls = nil
        healthLocked = false
        manaLocked = false
        armorLocked = false
        moneyLocked = false
        rerollsLocked = false
        biomeTimeLocked = false
        observedStatTargets = [:]
        biomeTime = nil
        graspValue = nil
        graspLocked = false
        dodgeValue = nil
        dodgeLocked = false
        critValue = nil
        critLocked = false
        chargeSpeedValue = nil
        chargeSpeedLocked = false
        moveSpeedValue = nil
        moveSpeedLocked = false
        sprintSpeedValue = nil
        sprintSpeedLocked = false
        dashSpeedValue = nil
        dashSpeedLocked = false
        attackSpeedValue = nil
        attackSpeedLocked = false
        boonStats = [:]
        manaRegenValue = nil
        manaRegenLocked = false
        enemyDamageValue = nil
        enemyDamageLocked = false
        enemyHealthValue = nil
        enemyHealthLocked = false
        spellCharge = nil
        spellChargeCost = nil
        runCount = nil
        elements = ElementCount.inDisplayOrder([])
        resources = []
    }

    private func retireRoomActionTargets() {
        gatheringTargets = [:]
        chaosGateTarget = nil
        facilityOptions = []
        facilityReason = nil
        selectedFacilityID = ""
        gardenScopeToken = nil
        worldActionExits = []
        worldOccurrence = nil
        selectedWorldExitToken = ""
        selectedWorldExitTarget = ""
        occurrenceTargets = []
        selectedNextOccurrenceTarget = ""
    }

    private func retireLiveBoonCatalog() {
        if !boons.isEmpty { boons = [] }
        observedCatalogGeneration = nil
        loadedCatalogGeneration = nil
        requestedCatalogGeneration = nil
        acquisitionReviewAction = nil
    }

   func applyStaleBackendPayload(_ payload: [String: Any]) {
        let patch = Hades2StatePatch(payload)
        applyDesiredPatch(patch)
        if let receipt = patch.lastAction { presentActionReceipt(receipt) }
        applyManagementPatch(patch)
    }

    private func applyRecoveryPatch(_ value: Any?) {
        guard let recovery = value as? [String: Any] else {
            recoveryOutcome = nil
            recoveryTargetPID = nil
            return
        }
        let recoveryPID = recovery["pid"] as? Int
        let observedPID = services.targetObservation.processIdentifier.map(Int.init) ?? pid
        if let observedPID, let recoveryPID, observedPID != recoveryPID { return }
        recoveryTargetPID = recoveryPID ?? observedPID
        recoveryOutcome = (recovery["outcome"] as? String).flatMap(RecoveryOutcome.init) ?? .unavailable
        if recoveryOutcome == .unknown { retireObservedValues() }
    }

    func applyBackendPayload(_ payload: [String: Any]) {
        if let checks = payload["checks"] as? [[String: Any]] {
            diagnostics = checks.compactMap(TrainerDiagnosticCheck.decode)
            return
        }
        let generation = (payload["catalogGeneration"] as? String).map(Hades2CatalogGeneration.init)
        let isCatalog = generation != nil && payload["boons"] != nil
        if isCatalog, generation != observedCatalogGeneration { return }
        let patch = Hades2StatePatch(payload)
        // A partial resident update need not repeat connection state. Explicit
        // withdrawal, not the model's previous connection state, rejects echoes.
        let observesRuntime = patch.connected != false && patch.hasCurrentRuntimeObservations != false
        if patch.hasCurrentRuntimeObservations == false { resetTargetObservation() }
        let runtimeDiagnostics = payload["runtimeDiagnostics"] as? [String: Any]
        logSink.updateCurrentSessionRuntimeIdentity(
            gameVersion: patch.version,
            runtimeRevision: runtimeDiagnostics?["revision"] as? String
                ?? (runtimeDiagnostics?["revision"] as? NSNumber)?.stringValue
        )
        let wasConnected = connected
        let oldPID = pid
        let targetChanged = patch.pid.isPresent && oldPID != patch.pid.value

        if patch.connected == false || targetChanged {
            // A sparse report from a replacement process cannot verify an old trait row.
            currentRunTraits = []
            currentRunTraitScope = .currentRun
            selectedManagedTraitID = ""
        }
        if let value = patch.connected, wasConnected && !value { invalidateTextEdits() }
        if targetChanged { invalidateTextEdits() }
        if let value = patch.connected { connected = value }
        if patch.pid.isPresent { pid = patch.pid.value }
        if patch.connected == false || targetChanged {
            resources = []
            materialObservationVersion = nil
            retireRoomActionTargets()
            retireLiveBoonCatalog()
        } else if !connected {
            observedCatalogGeneration = nil
            loadedCatalogGeneration = nil
        }
        if isCatalog {
            loadedCatalogGeneration = generation
        } else if payload.keys.contains("catalogGeneration") {
            if observedCatalogGeneration != generation {
                // A ready status can precede its separately requested catalog.
                // Its new capabilities do not verify the previous reward rows.
                retireLiveBoonCatalog()
            }
            observedCatalogGeneration = connected ? generation : nil
            if let generation = observedCatalogGeneration { requestCatalog(generation) }
        }
        // Recovery belongs to the game lifetime and survives backend stops.
        // Sparse replies preserve it; an explicit null or new PID retires it.
        if let pid, let recoveryTargetPID, pid != recoveryTargetPID {
            recoveryOutcome = nil
            self.recoveryTargetPID = nil
        }
        if payload.keys.contains("recovery") { applyRecoveryPatch(payload["recovery"]) }
        if let value = patch.version {
            if connected && !value.isEmpty { materialObservationVersion = value }
            if !value.isEmpty, let cached = materialDefinitionsVersion, cached != value {
                cachedMaterialDefinitions = []
                materialDefinitionsVersion = nil
                resources = []
            }
            version = value
        }
        // Disconnect replies may echo decoded rows; those are not current observations.
        if observesRuntime {
            if let value = patch.currentRunTraits { currentRunTraits = value }
            if let value = patch.currentRunTraitIdentityScope {
                // Keep the identity scope reported by the current runtime.
                currentRunTraitScope = CurrentRunTraitScope(
                    identityScope: value,
                    isPersistent: patch.currentRunTraitIdentityPersistent ?? false
                )
            }
        }
        if let value = patch.status { status = value }
        if let value = patch.runtimeImageRequired { runtimeImageRequired = value }
        if let value = patch.scene { scene = value }
        if let value = patch.capabilities { capabilities = value }
        if let value = patch.featureSupport { featureSupport = value }
        if patch.featureErrors.isPresent {
            runtimeFeatureErrors = patch.featureErrors.value ?? [:]
        }
        if patch.featureErrorPresentations.isPresent {
            runtimeFeaturePresentationTokens = (patch.featureErrorPresentations.value ?? [:]).reduce(
                into: [String: TrainerTextToken]()
            ) { result, entry in
                result[entry.key] = TrainerTextToken(
                    key: entry.value.key,
                    arguments: entry.value.arguments
                )
            }
        }
        if patch.featureErrors.isPresent || patch.featureErrorPresentations.isPresent {
            rebuildRuntimeIssuePresentations()
        }

        applyDesiredPatch(patch)
        // A disconnected snapshot can still echo the last room's action leases.
        if observesRuntime {
            if let value = patch.occurrenceTargets {
                occurrenceTargets = value
                repairOccurrenceSelection()
            }
            if patch.worldActions.isPresent {
                let previousExit = selectedWorldExit
                worldActionExits = patch.worldActions.value?.exits ?? []
                worldOccurrence = patch.worldActions.value?.occurrence
                repairWorldActionSelection(retainDraft: previousExit?.doorToken == selectedWorldExit?.doorToken
                    && previousExit?.activeLease == selectedWorldExitLease)
                repairOccurrenceSelection()
            }
            if patch.gatheringTargets.isPresent { gatheringTargets = patch.gatheringTargets.value ?? [:] }
            if patch.chaosGateTarget.isPresent { chaosGateTarget = patch.chaosGateTarget.value }
            if patch.facilityOptions.isPresent {
                facilityOptions = patch.facilityOptions.value ?? []
                if !facilityOptions.contains(where: { $0.id == selectedFacilityID }) {
                    selectedFacilityID = facilityOptions.first(where: { $0.scopeToken != nil })?.id ?? facilityOptions.first?.id ?? ""
                }
            }
            if patch.facilityReason.isPresent {
                facilityReason = patch.facilityReason.value
            }
            if patch.gardenScopeToken.isPresent { gardenScopeToken = patch.gardenScopeToken.value }
        }
        if patch.warningArguments.isPresent { warningArguments = patch.warningArguments.value ?? [:] }
        if patch.warningText.isPresent {
            let nextWarning = patch.warningText.value ?? ""
            warning = nextWarning
            if !presentedDataMigrationWarning,
               nextWarning.split(separator: "\n").contains("hades2.warning.dataMigrationFailed") {
                presentedDataMigrationWarning = true
                services.feedback.suppressNextStatus()
                presentFeedback(presentation("hades2.warning.dataMigrationFailed"), tone: .warning)
            }
        }
        if let receipt = patch.lastAction { presentActionReceipt(receipt) }
        if let value = patch.boons, connected {
            cachedBoonDefinitions = value.filter(\.browsableWithoutRuntime)
            let oldAcquisitionCapabilities = boons.map {
                [$0.id, $0.acquisitionMode, $0.rarities.joined(separator: ","), String($0.supportsLevel)]
            }
            let newAcquisitionCapabilities = value.map {
                [$0.id, $0.acquisitionMode, $0.rarities.joined(separator: ","), String($0.supportsLevel)]
            }
            if oldAcquisitionCapabilities != newAcquisitionCapabilities {
                resolvedAcquisitionSignature = nil
            }
            boons = value
        }
        if let value = patch.nativeRarityOrder {
            if nativeRarityOrder != value { resolvedAcquisitionSignature = nil }
            nativeRarityOrder = value
        }
        if let value = patch.statSupport { statSupport = value }
        if let value = patch.statAvailable { statAvailable = value }

        applyManagementPatch(patch)

        guard patch.hasCurrentRuntimeObservations != false, recoveryOutcome != .unknown else { return }
        if let value = patch.activeFeatures { activeFeatures = value }
        if let value = patch.dormantFeatures { dormantFeatures = value }
        applyLockProjection(patch)
        if patch.biomeTime.isPresent { biomeTime = patch.biomeTime.value }
        if patch.spellCharge.isPresent { spellCharge = patch.spellCharge.value }
        if patch.spellChargeCost.isPresent { spellChargeCost = patch.spellChargeCost.value }
        if patch.runCount.isPresent { runCount = patch.runCount.value }
    }

    private func requestCatalog(_ generation: Hades2CatalogGeneration) {
        guard loadedCatalogGeneration != generation, requestedCatalogGeneration != generation else { return }
        requestedCatalogGeneration = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.connected, self.observedCatalogGeneration == generation else {
                if self.requestedCatalogGeneration == generation { self.requestedCatalogGeneration = nil }
                return
            }
            self.api.request(.catalog(generation: generation.rawValue), operation: "hades2.op.refreshCatalog",
                             announceSuccess: false, completion: { [weak self] _ in
                if self?.requestedCatalogGeneration == generation { self?.requestedCatalogGeneration = nil }
            })
        }
    }

    private func applyManagementPatch(_ patch: Hades2StatePatch) {
        if let value = patch.profiles { profiles = value }
        if let shortcuts = patch.shortcuts { applyProfileShortcuts(shortcuts) }
    }

    private func applyDesiredPatch(_ patch: Hades2StatePatch) {
        if let locks = patch.desiredLocks { desiredLocks = locks }
        if let desired = patch.desiredFeatures {
            for (key, value) in desired {
                if var intents = pendingFeatureIntents[key] {
                    intents.acknowledged = value
                    pendingFeatureIntents[key] = intents
                } else {
                    self[keyPath: key.modelKeyPath] = value
                }
            }
        }
        if let value = patch.gameSpeed { acknowledgedGameSpeed = value }
        if let value = patch.damageMultiplier { damageMultiplier = value }
        if let value = patch.moneyMultiplier { moneyMultiplier = value }
        if let value = patch.resourceMultiplier { resourceMultiplier = value }
        if let rarity = patch.boonRarity {
            if var intents = pendingBoonRarity {
                intents.acknowledged.apply(rarity)
                pendingBoonRarity = intents
            } else {
                var observed = boonRarityIntent
                observed.apply(rarity)
                boonRarityIntent = observed
            }
        }
        if patch.chaosGateProbability.isPresent { chaosGateProbability = patch.chaosGateProbability.value }
        if patch.gatheringProbabilities.isPresent { gatheringProbabilities = patch.gatheringProbabilities.value ?? [:] }
    }

    private func applyLockProjection(_ patch: Hades2StatePatch) {
        if patch.health.isPresent { health = patch.health.value }
        if patch.maxHealth.isPresent { maxHealth = patch.maxHealth.value }
        if patch.mana.isPresent { mana = patch.mana.value }
        if patch.maxMana.isPresent { maxMana = patch.maxMana.value }
        if patch.armor.isPresent { armor = patch.armor.value }
        if patch.money.isPresent { money = patch.money.value }
        if patch.rerolls.isPresent { rerolls = patch.rerolls.value }
        if let value = patch.healthLocked { healthLocked = value }
        if let value = patch.manaLocked { manaLocked = value }
        if let value = patch.armorLocked { armorLocked = value }
        if let value = patch.moneyLocked { moneyLocked = value }
        if let value = patch.rerollsLocked { rerollsLocked = value }
        if let value = patch.biomeTimeLocked { biomeTimeLocked = value }

        if let stats = patch.stats {
            observedStatTargets = stats.compactMapValues(\.target)
            applyStat(stats["grasp"], value: \.graspValue, locked: \.graspLocked)
            applyStat(stats["dodge"], value: \.dodgeValue, locked: \.dodgeLocked)
            applyStat(stats["crit"], value: \.critValue, locked: \.critLocked)
            applyStat(stats["chargeSpeed"], value: \.chargeSpeedValue, locked: \.chargeSpeedLocked)
            applyStat(stats["moveSpeed"], value: \.moveSpeedValue, locked: \.moveSpeedLocked)
            applyStat(stats["sprintSpeed"], value: \.sprintSpeedValue, locked: \.sprintSpeedLocked)
            applyStat(stats["dashSpeed"], value: \.dashSpeedValue, locked: \.dashSpeedLocked)
            applyStat(stats["attackSpeed"], value: \.attackSpeedValue, locked: \.attackSpeedLocked)
            boonStats = Dictionary(uniqueKeysWithValues: Hades2BoonStat.allCases.compactMap { stat in
                stats[stat.rawValue].map { (stat, $0) }
            })
            applyStat(stats["manaRegen"], value: \.manaRegenValue, locked: \.manaRegenLocked)
            applyStat(stats["enemyDamage"], value: \.enemyDamageValue, locked: \.enemyDamageLocked)
            applyStat(stats["enemyHealth"], value: \.enemyHealthValue, locked: \.enemyHealthLocked)
        }
        if let observed = patch.elements { elements = ElementCount.inDisplayOrder(observed) }
        if let observed = patch.resources {
            resources = observed
            if connected, let materialObservationVersion, !observed.isEmpty {
                materialDefinitionsVersion = materialObservationVersion
                let definitions = observed.map(\.definition)
                if cachedMaterialDefinitions != definitions { cachedMaterialDefinitions = definitions }
            }
        }
    }

    private func rebuildRuntimeIssuePresentations() {
        // The backend supplies a registry presentation for every resident
        // feature failure; its raw runtime text is diagnostic only and stays a
        // defensive fallback. Presentations override the same feature so a
        // Core-owned Host key never becomes an opaque argument in a sentence.
        var entries = runtimeFeatureErrors.compactMap { featureID, message -> Hades2RuntimeIssuePresentation? in
            guard !message.isEmpty else { return nil }
            return Hades2RuntimeIssuePresentation(
                featureID: featureID,
                token: TrainerTextToken(key: message)
            )
        }
        for (featureID, token) in runtimeFeaturePresentationTokens where !token.key.isEmpty {
            entries.removeAll { $0.featureID == featureID }
            entries.append(Hades2RuntimeIssuePresentation(featureID: featureID, token: token))
        }
        runtimeIssuePresentations = entries.sorted { $0.featureID < $1.featureID }
    }

    private func presentActionReceipt(_ receipt: Hades2ActionReceipt) {
        guard receipt != presentedActionReceipt else { return }
        presentedActionReceipt = receipt

        guard let command = Hades2Command(rawValue: receipt.command) else { return }
        // The receipt title stays a token so the notice/error text below is
        // resolved once, by the Host, against the live language.
        let title: TrainerTextToken
        switch command {
        case .openSellTraits: title = presentation("hades2.spawn.purgingPool")
        case .openSpecialChoice: title = presentation("hades2.spawn.rewardChoice")
        case .generateGathering: title = presentation("hades2.gathering.generate")
        case .generateChaosGate: title = presentation("hades2.chaosGate.generate")
        case .generateChamberFacility: title = presentation("hades2.facility.title")
        case .matureGarden: title = presentation("hades2.garden.title")
        case .setTraitLevel: title = presentation("hades2.receipt.traitLevelAction")
        case .setTraitRarity: title = presentation("hades2.receipt.traitRarityAction")
        case .setTraitRemainingUses: title = presentation("hades2.receipt.traitDurationAction")
        case .expireTrait: title = presentation("hades2.receipt.traitExpiryAction")
        case .removeTrait: title = presentation("hades2.receipt.traitRemoveAction")
        case .advanceTraitLifecycle: title = presentation("hades2.receipt.traitLifecycleAction")
        default: return
        }

        // The session may next publish a generic success/error envelope for the
        // same reply. This specific receipt owns the feedback meaning once.
        receiptPresentedDuringReply = true
        services.feedback.suppressNextStatus(error: true) { status in
            status.error != "hades2.error.commandResultConnectionLost"
                && status.error != "hades2.error.actionObservationFailed"
        }

        switch receipt.outcome {
        case .accepted:
            noticeToken = presentation("hades2.receipt.accepted", arguments: [title.key])
        case .opened:
            noticeToken = presentation("hades2.receipt.opened", arguments: [title.key])
        case .failed:
            transientFailureReceiptID = receipt.requestID
            noticeToken = nil
            if command == .generateGathering, let error = receipt.error, error.hasPrefix("hades2.gathering.unavailable.") {
                errorToken = presentation(error)
            } else { errorToken = presentation("hades2.receipt.failed", arguments: [title.key]) }
            if command == .generateChaosGate, let error = receipt.error, error.hasPrefix("hades2.chaosGate.unavailable.") {
                errorToken = presentation(error)
            }
            if command == .generateChamberFacility, let error = receipt.error, error.hasPrefix("hades2.facility.unavailable.") {
                errorToken = presentation(error)
            }
        case .outcomeUnknown:
            transientFailureReceiptID = nil
            noticeToken = nil
            errorToken = presentation("hades2.receipt.outcomeUnknown", arguments: [title.key])
        case .completed:
            noticeToken = presentation("hades2.receipt.completed", arguments: [title.key])
        }
    }

    private func applyBackendStatus(_ status: TrainerBackendStatus) {
        backendStatus = status
        backendAccess = BackendAccess(status)
        busy = status.busy
        projectRequests()
        localError = nil
        localNotice = nil
        if status.busy { receiptPresentedDuringReply = false }
        let hasReceiptFeedback = receiptPresentedDuringReply
        if !status.busy { receiptPresentedDuringReply = false }
        let resultWithFollowupError = status.error == "hades2.error.commandResultConnectionLost"
            || status.error == "hades2.error.actionObservationFailed"
        if resultWithFollowupError {
            if hasReceiptFeedback {
                // Keep the separately acknowledged action outcome in the details.
                receivedActionResultText = noticeText.key.isEmpty ? errorText : noticeText
            }
        } else {
            receivedActionResultText = nil
        }
    }

    private func presentFeedback(_ text: TrainerTextToken, tone: TrainerFeedbackTone) {
        services.feedback.present(text, tone: tone)
    }

    /// Consume only the transient presentation event. Errors, receipts and
    /// recovery instructions retain their existing model/session ownership.
    func dismissFeedback(_ id: UUID) {
        services.feedback.dismiss(id)
    }

    func showFeedbackDetails(for noticeID: UUID? = nil) {
        services.feedback.showDetails(for: noticeID)
    }

    func closeFeedbackDetails() {
        services.feedback.closeDetails()
    }

    private var boonRarityIntent: BoonRarityIntent {
        get {
            BoonRarityIntent(target: boonRarityTarget, forceLegendary: boonForceLegendary, forceDuo: boonForceDuo)
        }
        set {
            boonRarityTarget = newValue.target
            boonForceLegendary = newValue.forceLegendary
            boonForceDuo = newValue.forceDuo
        }
    }

    private func applyStat(
        _ snapshot: Hades2StatSnapshot?,
        value: ReferenceWritableKeyPath<Hades2TrainerModel, Double?>,
        locked: ReferenceWritableKeyPath<Hades2TrainerModel, Bool>
    ) {
        self[keyPath: value] = snapshot?.value
        self[keyPath: locked] = snapshot?.locked ?? false
    }

    private func send(
        _ request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        allowsFollowingAction: Bool = false,
        repeatableSpawn: Bool = false,
        announceSuccess: Bool = true,
        onReply: ((BackendReply) -> Void)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let identity = UUID()
        var previousFailureReceiptID: String?
        let observesMaterials = request.command == .status || request.command == .observeStatus
        let setting = request.command == .setDesired || request.command == .setBoonRarityDesired
            || request.command == .setGatheringDesired || request.command == .setChaosGateDesired
        if setting { pendingSettings += 1 } else { pendingOtherRequests += 1 }
        if !allowsFollowingAction { pendingBlockingRequests += 1 }
        if repeatableSpawn { pendingRepeatableSpawns += 1 }
        projectRequests()
        api.request(
            request,
            runtimeConnected: connected,
            operation: title,
            operationArguments: titleArguments,
            announceSuccess: announceSuccess,
            started: { [weak self] in
                self?.activeEditRequest = allowsFollowingAction ? identity : nil
                self?.projectRequests()
                previousFailureReceiptID = self?.transientFailureReceiptID
                if observesMaterials { self?.activeMaterialStatusRequestID = identity }
            },
            // Session has now applied the payload and any generic envelope.
            // Even a receipt with no generic publication ends its suppression
            // here, so a later transport/recovery failure is a new event.
            reply: { [weak self] reply in
                if let self {
                    if reply.success, let previousFailureReceiptID,
                       self.transientFailureReceiptID == previousFailureReceiptID {
                        self.errorToken = nil
                    }
                    self.receiptPresentedDuringReply = false
                    self.services.feedback.clearStatusSuppression()
                }
                onReply?(reply)
            },
            completion: { [weak self] success in
                if let self {
                    if self.activeEditRequest == identity { self.activeEditRequest = nil }
                    if self.activeMaterialStatusRequestID == identity { self.activeMaterialStatusRequestID = nil }
                    if !allowsFollowingAction { self.pendingBlockingRequests -= 1 }
                    if repeatableSpawn { self.pendingRepeatableSpawns -= 1 }
                    if setting { self.pendingSettings -= 1 } else { self.pendingOtherRequests -= 1 }
                    self.projectRequests()
                }
                completion?(success)
            }
        )
    }

    /// The model never embeds localized copy. Notices and errors carry a token
    /// that the Host resolves against the live language, so switching language
    /// re-renders them without re-issuing any work.
    private func presentation(_ key: String, arguments: [String] = []) -> TrainerTextToken {
        TrainerTextToken(key: key, arguments: arguments)
    }

    private func invalidateTextEdits() {
        editGeneration &+= 1
    }

    private func sendBarrier(
        _ request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        announceSuccess: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        invalidateTextEdits()
        send(request, title: title, titleArguments: titleArguments, announceSuccess: announceSuccess, completion: completion)
    }

    private func desiredFeatureEnabled(_ key: Hades2FeatureKey) -> Bool {
        self[keyPath: key.modelKeyPath]
    }

    // Runtime observations refresh through explicit user requests and lifecycle
    // synchronization. Keep this event-driven policy with the default mailbox
    // transport as well as the debugger transport; background status polling is
    // not part of the observation contract.

    private func sendEdit(
        request: Hades2Request,
        title: String,
        titleArguments: [String] = [],
        completion: ((Bool) -> Void)? = nil
    ) {
        send(request, title: title, titleArguments: titleArguments,
             allowsFollowingAction: true, announceSuccess: false,
             completion: completion)
    }

    func isFeatureEnabled(_ key: Hades2FeatureKey) -> Bool {
        self[keyPath: key.modelKeyPath]
    }

    func feature(_ key: Hades2FeatureKey, value: Bool, completion: ((Bool) -> Void)? = nil) {
        guard canEditDesired else {
            completion?(false)
            return
        }
        // Desired state belongs to the trainer profile, not to the debugger
        // connection. Keep the UI intent editable while detached and let the
        // backend apply/replay it whenever the required resident owner becomes available.
        let requestID = UUID()
        var completed = false
        send(.setDesired(feature: key.rawValue, value: value), title: "hades2.op.updateFeature",
             completion: { [weak self] success in
                 completed = true
                 if let self, let visible = TrainerDesiredIntents.settle(requestID, in: &self.pendingFeatureIntents[key]) {
                     self[keyPath: key.modelKeyPath] = visible
                 }
                 completion?(success)
             })
        // Like speed, do not stage a request that was synchronously rejected.
        guard !completed else { return }
        let accepted = self[keyPath: key.modelKeyPath]
        TrainerDesiredIntents.enqueue(value, in: &pendingFeatureIntents[key], acknowledged: accepted, id: requestID)
        self[keyPath: key.modelKeyPath] = value
    }

    func setGameSpeed(_ text: String) {
        guard let value = Double(text), value.isFinite else { return }
        setGameSpeedValue(value)
    }

    private func setGameSpeedValue(_ rawValue: Double, completion: ((Bool) -> Void)? = nil) {
        guard canEditDesired else {
            completion?(false)
            return
        }
        let value = (rawValue * 10).rounded() / 10
        guard Self.gameSpeedInputRange.contains(value), abs(gameSpeed - value) >= 0.0001 else {
            completion?(false)
            return
        }
        let request = Hades2Request.setDesired(feature: Hades2MultiplierKey.gameSpeed.rawValue, value: value)
        let intent = PendingGameSpeedIntent(
            requestID: UUID(), value: value,
            requiresTrustedTarget: request.command.requiresTrustedTarget(connected: connected)
        )
        var completed = false
        send(request, title: "hades2.op.updateGameSpeed", allowsFollowingAction: true, announceSuccess: false,
             completion: { [weak self] success in
            completed = true
            if let self, let index = self.pendingGameSpeedIntents.firstIndex(where: { $0.requestID == intent.requestID }) {
                self.pendingGameSpeedIntents.remove(at: index)
            }
            completion?(success)
        })
        // A synchronous rejection never entered Core's queue.
        if !completed { pendingGameSpeedIntents.append(intent) }
    }

    private func retireTargetBoundSpeedIntents() {
        // Drop optimistic input from the retired owner. Core cancels queued
        // requests; a dispatched reply may still acknowledge the durable value.
        pendingGameSpeedIntents.removeAll(where: \.requiresTrustedTarget)
    }

    static func displayBiomeTime(_ time: Double?) -> String {
        guard let time, time.isFinite, abs(time) <= 999_999 else { return "" }
        let whole = Int(time.rounded(.down))
        let magnitude = abs(whole)
        return String(format: "%@%02d:%02d", whole < 0 ? "-" : "", magnitude / 60, magnitude % 60)
    }

    static func parseBiomeTime(_ text: String) -> Int? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.contains(":") {
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]),
                  minutes >= 0, (0..<60).contains(seconds), minutes <= 16_666 else { return nil }
            let total = minutes * 60 + seconds
            return total <= 999_999 ? total : nil
        }
        guard let seconds = Int(raw), (0...999_999).contains(seconds) else { return nil }
        return seconds
    }

    private func amountValue(_ text: String) -> Int? {
        guard let value = Int(text), (0...999_999).contains(value) else { return nil }
        return value
    }

    /// Validation and runtime meaning stay with Hades; Core only owns completion.
    /// Invalid/unavailable edits restore the observed value and emit one notice.
    func completeTextEdit(_ edit: Hades2RuntimeTextEdit, text: String, changed: Bool = true, generation: UInt64,
                          onRejection: (String) -> Void = { _ in }) -> String {
        var current: Double?
        var range = 0.0...999_999.0
        var integer = false
        var available = canSetResource
        var apply: (String) -> Void
        switch edit {
        case let .vital(vital, field):
            if vital == "health" { range = 1...999_999 }
            current = vitalValue(vital, field: field)
            available = canEditVital(vital, field: field)
            apply = { self.setVital(vital, field: field, text: $0) }
        case let .resource(id):
            current = id == "Money" ? money : resources.first(where: { $0.id == id })?.count
            integer = true
            available = id == "Money" ? canEditRunGold : canUseMaterialEditor && current != nil
            apply = { self.setResource(id, amount: $0) }
        case .rerolls:
            current = rerolls; integer = true; available = canEditRerolls
            apply = { self.setRerolls($0) }
        case let .element(id):
            current = elements.first(where: { $0.id == id })?.count
            integer = true; available = canSetElements && current != nil
            apply = { self.setElement(id, text: $0) }
        case let .stat(id):
            let rule = Self.statRules[id]
            range = (rule?.min ?? 0)...(rule?.max ?? 0); integer = rule?.integer ?? false
            available = rule != nil && canEditStat(id)
            current = statValue(id)
            apply = { self.setStat(id, text: $0) }
        case .biomeTime:
            current = biomeTime; available = canEditBiomeTime
            apply = { self.setCounter("biomeTime", text: $0) }
        case let .counter(id):
            current = id == "spellCharge" ? spellCharge : nil
            available = id == "spellCharge" && canEditSpellCharge
            apply = { self.setCounter(id, text: $0) }
        case let .multiplier(id):
            let values = ["damageMultiplier": damageMultiplier, "moneyMultiplier": moneyMultiplier,
                "resourceMultiplier": resourceMultiplier]
            let feature = Hades2MultiplierKey(rawValue: id)
            current = values[id]
            range = feature?.range ?? 0...0
            available = canEditDesired && current != nil && feature?.runtimeOwner == .resident
            apply = { self.setMultiplier(id, text: $0) }
        case .gameSpeed:
            current = gameSpeed; range = Self.gameSpeedInputRange; available = canEditDesired
            apply = { self.setGameSpeed($0) }
        case let .gathering(family):
            current = gatheringProbabilities[family]; range = 0...100; available = canEditDesired
            apply = { if let probability = Double($0) { self.setGatheringProbability(family, probability: probability) } }
        case .chaosGate:
            current = chaosGateProbability; range = 0...100; available = canEditDesired
            apply = { if let probability = Double($0) { self.setChaosGateProbability(probability) } }
        }
        if case .biomeTime = edit {
            let restored = Self.displayBiomeTime(biomeTime)
            guard generation == editGeneration else { return restored }
            guard changed else { return restored }
            guard available && !busy && pendingBlockingRequests == 0 && protocolCompatible else {
                onRejection("hades2.input.unavailable")
                presentFeedback(presentation("hades2.input.unavailable"), tone: .warning)
                return restored
            }
            guard let target = Self.parseBiomeTime(text), !(biomeTimeLocked && target == 0) else {
                onRejection("hades2.input.invalid")
                presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
                return restored
            }
            if biomeTime != Double(target) { apply(String(target)) }
            return Self.displayBiomeTime(Double(target))
        }
        func canonical(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "" }
            return value.rounded() == value ? String(format: "%.0f", value) : String(value)
        }
        let restored: String
        switch edit {
        case .gameSpeed: restored = String(format: "%.1f", gameSpeed)
        case .gathering, .chaosGate: restored = canonical(current)
        default: restored = canonical(current)
        }
        guard generation == editGeneration else { return restored }
        guard changed else { return restored }
        guard available && !busy && pendingBlockingRequests == 0 && protocolCompatible else {
            onRejection("hades2.input.unavailable")
            presentFeedback(presentation("hades2.input.unavailable"), tone: .warning)
            return restored
        }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, range.contains(value),
              !integer || (Int(raw) != nil && value.rounded() == value) else {
            onRejection("hades2.input.invalid")
            presentFeedback(presentation("hades2.input.invalid"), tone: .warning)
            return restored
        }
        let normalized: String
        if case .gameSpeed = edit { normalized = String(format: "%.1f", (value * 10).rounded() / 10) }
        else { normalized = canonical(value) }
        if current != Double(normalized) { apply(normalized) }
        return normalized
    }

    func vitalValue(_ vital: String, field: String) -> Double? {
        switch (vital, field) {
        case ("health", "current"): return health
        case ("health", "max"): return maxHealth
        case ("mana", "current"): return mana
        case ("mana", "max"): return maxMana
        case ("armor", "current"): return armor
        default: return nil
        }
    }

    func setVital(_ vital: String, field: String, text: String) {
        guard canSetVital(vital), let value = Double(text), value.isFinite, (0...999_999).contains(value) else { return }
        if vital == "health" && value < 1 { return }
        guard let current = vitalValue(vital, field: field) else { return }
        if abs(current - value) < 0.0001 { return }
        let titleKey = vital == "health" ? "hades2.vital.health" : (vital == "mana" ? "hades2.vital.mana" : "hades2.vital.armor")
        sendEdit(
            request: .setVital(vital: vital, field: field, value: value),
            title: "hades2.op.updateVital",
            titleArguments: [titleKey]
        )
    }

    func lockBiomeTime(_ locked: Bool) {
        guard canChangeBiomeTimeLock(locked) else { return }
        send(.lockBiomeTime(locked: locked),
             title: locked ? "hades2.op.lockBiomeTime" : "hades2.op.unlockBiomeTime")
    }

    func lockVital(_ vital: String, locked: Bool) {
        guard canSetVital(vital) else { return }
        send(.lockVital(vital: vital, locked: locked), title: locked ? "hades2.op.lockVital" : "hades2.op.unlockVital")
    }

    func setResource(_ resource: String, amount: String) {
        guard resource == "Money" ? canSetResource : canUseMaterialEditor,
              let count = amountValue(amount) else { return }
        let current: Double?
        if resource == "Money" { current = money }
        else { current = resources.first(where: { $0.id == resource })?.count }
        guard resource == "Money" || resources.contains(where: { $0.id == resource }) else { return }
        if let current = current, Int(current.rounded()) == count { return }
        sendEdit(request: .setResource(resource: resource, amount: count), title: "hades2.op.updateResource")
    }

    func lockResource(_ resource: String, locked: Bool) {
        guard resource == "Money" ? canSetResource && !(locked && infiniteMoney) : canUseMaterialEditor else { return }
        guard resource == "Money" || resources.contains(where: { $0.id == resource }) else { return }
        send(.lockResource(resource: resource, locked: locked), title: locked ? "hades2.op.lockResource" : "hades2.op.unlockResource")
    }

    func setRerolls(_ amount: String) {
        guard canSetRerolls, let count = amountValue(amount) else { return }
        if let current = rerolls, Int(current.rounded()) == count { return }
        sendEdit(request: .setRerolls(amount: count), title: "hades2.op.updateRerolls")
    }

    func lockRerolls(_ locked: Bool) {
        guard canSetRerolls, !(locked && infiniteRerolls) else { return }
        send(.lockRerolls(locked: locked), title: locked ? "hades2.op.lockRerolls" : "hades2.op.unlockRerolls")
    }

    private func validOccurrenceProbability(_ value: Double?) -> Bool {
        guard let value else { return true }
        return value.isFinite && (0...100).contains(value)
    }

    func setGatheringProbability(_ family: Hades2GatheringFamily, probability: Double?) {
        guard canEditDesired, validOccurrenceProbability(probability),
              gatheringProbabilities[family] != probability else { return }
        sendEdit(request: .setGathering(family: family, probability: probability), title: "hades2.gathering.apply")
    }

    func setChaosGateProbability(_ probability: Double?) {
        guard canEditDesired, validOccurrenceProbability(probability),
              chaosGateProbability != probability else { return }
        sendEdit(request: .setChaosGate(probability: probability), title: "hades2.chaosGate.apply")
    }

    func canGenerateGathering(_ family: Hades2GatheringFamily, for use: Availability = .admission) -> Bool {
        connected && permitsAction(use) && !exiting && protocolCompatible
            && gatheringTargets[family]?.available == true
    }

    var selectedFacility: Hades2ChamberFacility? {
        facilityOptions.first { $0.id == selectedFacilityID }
    }

    var canGenerateFacility: Bool { canGenerateFacility(for: .admission) }
    func canGenerateFacility(for use: Availability) -> Bool {
        connected && permitsAction(use) && !exiting && protocolCompatible
            && selectedFacility?.scopeToken != nil
    }

    @discardableResult
    func generateChamberFacility(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canGenerateFacility, let facility = selectedFacility, let token = facility.scopeToken else { return false }
        send(.generateChamberFacility(facility: facility.id, scopeToken: token),
             title: "hades2.facility.title", announceSuccess: false, completion: completion)
        return true
    }

    var canGenerateChaosGate: Bool { canGenerateChaosGate(for: .admission) }
    func canGenerateChaosGate(for use: Availability) -> Bool {
        connected && permitsAction(use) && !exiting && protocolCompatible
            && chaosGateTarget?.available == true
    }

    @discardableResult
    func generateChaosGate(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canGenerateChaosGate, let token = chaosGateTarget?.scopeToken else { return false }
        send(.generateChaosGate(scopeToken: token),
             title: "hades2.chaosGate.generate",
             announceSuccess: false, completion: completion)
        return true
    }

    var canMatureGarden: Bool { canMatureGarden(for: .admission) }
    func canMatureGarden(for use: Availability) -> Bool {
        connected && permitsAction(use) && !exiting && protocolCompatible
            && capabilities["matureGarden"] == true && gardenScopeToken != nil
    }

    @discardableResult
    func matureGarden(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMatureGarden, let token = gardenScopeToken else { return false }
        send(.matureGarden(scopeToken: token), title: "hades2.garden.title",
             announceSuccess: false, completion: completion)
        return true
    }

    @discardableResult
    func generateGathering(
        _ family: Hades2GatheringFamily,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard canGenerateGathering(family), let token = gatheringTargets[family]?.scopeToken else { return false }
        send(
            .generateGathering(family: family, scopeToken: token),
            title: "hades2.gathering.generate",
            announceSuccess: false,
            completion: completion
        )
        return true
    }

    func setStat(_ stat: String, text: String) {
        guard canEditStat(stat), let rule = Self.statRules[stat] else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(raw), value.isFinite, (rule.min...rule.max).contains(value) else { return }
        if rule.integer && value.rounded() != value { return }
        let encodedValue: Any = rule.integer ? Int(value) : value
        sendEdit(request: .setStat(stat: stat, locked: nil, value: encodedValue), title: "hades2.op.updateStat")
    }

    func lockStat(_ stat: String, locked: Bool) {
        guard canEditStat(stat), Self.statRules[stat] != nil,
              (!locked || statValue(stat) != nil) else { return }
        send(.setStat(stat: stat, locked: locked, value: nil, preserveValue: !locked),
             title: locked ? "hades2.op.updateStatLock" : "hades2.op.unlockStat")
    }

    func setElement(_ element: String, text: String) {
        guard canSetElements, let amount = amountValue(text),
              let current = elements.first(where: { $0.id == element })?.count,
              current.rounded() != Double(amount) else { return }
        sendEdit(request: .setElement(element: element, amount: amount), title: "hades2.op.updateElement")
    }

    func lockElement(_ element: String, locked: Bool) {
        guard canSetElements, elements.first(where: { $0.id == element })?.count != nil else { return }
        send(.lockElement(element: element, locked: locked), title: locked ? "hades2.op.lockElement" : "hades2.op.unlockElement")
    }

    func setBoonRarity(target: String, forceLegendary: Bool, forceDuo: Bool, completion: ((Bool) -> Void)? = nil) {
        guard canEditDesired, ["Common", "Rare", "Epic", "Heroic"].contains(target) else {
            completion?(false)
            return
        }
        let requestID = UUID()
        let value = BoonRarityIntent(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo)
        var completed = false
        sendEdit(
            request: .setBoonRarity(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            title: "hades2.op.updateBoonRarity"
        ) { [weak self] success in
            completed = true
            if let self, let visible = TrainerDesiredIntents.settle(requestID, in: &self.pendingBoonRarity) {
                self.boonRarityIntent = visible
            }
            completion?(success)
        }
        guard !completed else { return }
        TrainerDesiredIntents.enqueue(value, in: &pendingBoonRarity, acknowledged: boonRarityIntent, id: requestID)
        boonRarityIntent = value
    }


    func repairWorldActionSelection(retainDraft: Bool = false) {
        if !worldActionExits.contains(where: { $0.doorToken == selectedWorldExitToken }) {
            selectedWorldExitToken = worldActionExits.first?.doorToken ?? ""
        }
        guard let exit = selectedWorldExit else {
            selectedWorldExitTarget = ""
            return
        }
        let draftAvailable = selectedWorldExitChoice.map(exit.isEnabled) ?? false
        if let lease = exit.activeLease, !retainDraft || !draftAvailable {
            selectedWorldExitTarget = lease.choice.id
            return
        }
        if !draftAvailable {
            selectedWorldExitTarget = exit.defaultChoice?.id ?? ""
        }
    }

    private func repairOccurrenceSelection() {
        if let active = activeWorldOccurrenceTarget {
            selectedNextOccurrenceTarget = active
        } else if !occurrenceTargets.contains(where: { $0.id == selectedNextOccurrenceTarget }) {
            selectedNextOccurrenceTarget = occurrenceTargets.first?.id ?? ""
        }
    }

    @discardableResult
    func toggleSelectedWorldExit(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canApplyWorldExit, let exit = selectedWorldExit else { return false }
        if let lease = exit.activeLease, selectedWorldExitWillUndo {
            send(
                .cancelWorldExit(doorToken: exit.doorToken, leaseToken: lease.leaseToken),
                title: "hades2.worldActions.modifyExit",
                completion: completion
            )
            return true
        }
        guard let choice = selectedWorldExitChoice, exit.isEnabled(choice) else { return false }
        // One-shot: a lost reply is an unknown outcome and is never resent.
        send(
            .applyWorldExit(doorToken: exit.doorToken, room: choice.room, reward: choice.reward),
            title: "hades2.worldActions.modifyExit",
            completion: { [weak self] success in
                if !success, let self, self.selectedWorldExitToken == exit.doorToken,
                   self.selectedWorldExitChoice == choice, let lease = self.selectedWorldExitLease {
                    self.selectedWorldExitTarget = lease.choice.id
                }
                completion?(success)
            }
        )
        return true
    }

    @discardableResult
    func toggleNextOccurrence(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canApplyWorldAction else { return false }
        if let active = worldOccurrence {
            send(
                .cancelWorldOccurrence(leaseToken: active.leaseToken),
                title: "hades2.worldActions.specifyOccurrence",
                completion: completion
            )
            return true
        }
        guard !selectedNextOccurrenceTarget.isEmpty,
              occurrenceTargets.contains(where: { $0.id == selectedNextOccurrenceTarget }) else {
            return false
        }
        send(
            .applyWorldOccurrence(target: selectedNextOccurrenceTarget),
            title: "hades2.worldActions.specifyOccurrence",
            completion: completion
        )
        return true
    }

    private func shortcutPayload() -> [String: Any] { shortcutStore.payload() }

    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        guard !name.isEmpty else { completion?(false); return }
        send(.saveProfile(name: name, shortcuts: shortcutPayload()), title: "hades2.op.saveProfile", completion: completion)
    }

    func clearProfileShortcutWarning() {
        profileShortcutWarning = nil
    }

    func loadProfile(_ name: String) {
        guard !name.isEmpty else { return }
        profileShortcutWarning = nil
        sendBarrier(.loadProfile(name), title: "hades2.op.loadProfile")
    }

    func deleteProfile(_ name: String) {
        guard !name.isEmpty else { return }
        send(.deleteProfile(name), title: "hades2.op.deleteProfile")
    }

    func listProfiles() { send(.listProfiles, title: "hades2.op.listProfiles") }
    func manageNewerProfile(_ action: TrainerNewerProfileAction, _ id: String, _ name: String?,
                            _ completion: @escaping (String?, Bool) -> Void) {
        let command = Hades2Command.manageNewerProfile
        backendSession.manageNewerProfile(action, id: id, name: name, command: command.rawValue,
                                          timeout: command.timeout, completion: completion)
    }
    func runDiagnostics() { send(.diagnostics, title: "hades2.op.runDiagnostics") }
    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(.diagnostics, title: "hades2.op.exportDiagnostics", announceSuccess: false, onReply: { [weak self] reply in
            self?.services.exportDiagnosticReply(reply, report: { $0 }, saveHandler: saveHandler)
        })
    }

    func spawnBoon(_ loot: String) {
        _ = spawnBoon(loot, completion: nil)
    }

    @discardableResult
    private func spawnBoon(_ loot: String, completion: ((Bool) -> Void)?) -> Bool {
        guard canSpawnBoon(loot) else { return false }
        send(.spawnReward(loot), title: "hades2.op.spawnReward",
             repeatableSpawn: true, completion: completion)
        return true
    }

    enum AcquisitionAction: Equatable {
        case exact, forceExact, chaos

        var target: Hades2AcquisitionTarget { self == .chaos ? .chaos : .exact }
    }

    enum AcquisitionInvocation: Equatable {
        case button, confirmation
    }

    /// Current row determines the effective acquisition settings, independent
    /// of the durable natural-offer Boon Rarity policy.
    private func acquisitionOption(_ target: Hades2AcquisitionTarget) -> BoonOption? {
        switch target {
        case .exact:
            return visibleExactBoon
        case .chaos:
            return exactBoonOptions.first {
                $0.id == selectedChaosBlessing && $0.acquisitionMode == "chaosBlessing"
            }
        }
    }

    var acquisitionSupportsLevel: Bool { acquisitionOption(acquisitionTarget)?.supportsLevel == true }
    var acquisitionAllowsCallerRarity: Bool {
        acquisitionOption(acquisitionTarget).map { !$0.rarities.isEmpty } ?? false
    }
    var acquisitionRarityOptions: [String] {
        acquisitionOption(acquisitionTarget)?.rarities ?? []
    }
    var acquisitionTargetDescription: String {
        switch acquisitionTarget {
        case .exact: return visibleExactBoon?.id ?? ""
        case .chaos: return selectedChaosBlessing
        }
    }

    /// Resolve shared settings for the selected row before sending a request.
    /// A submit that changes the displayed parameters needs an explicit review.
    @discardableResult
    func activateAcquisition(
        _ target: Hades2AcquisitionTarget,
        reviewAction: AcquisitionAction? = nil
    ) -> Bool {
        let previousTarget = acquisitionTarget
        let previousOption = acquisitionOption(previousTarget)
        let previousLevel = previousOption?.supportsLevel == true ? acquisitionLevelValue : nil
        let previousRarity = previousOption?.rarities.isEmpty == false ? acquisitionRarity : nil
        let hadSettings = acquisitionLevelIdentity != nil
        acquisitionTarget = target
        guard let option = acquisitionOption(target) else {
            acquisitionRarityAdjustment = .none
            acquisitionReviewAction = nil
            resolvedAcquisitionSignature = nil
            return false
        }
        let signature = [
            target.rawValue, option.id, option.rarities.joined(separator: ","),
            option.supportsLevel ? "level" : "no-level", nativeRarityOrder.joined(separator: ","),
            target == .chaos ? selectedChaosCurse : ""
        ].joined(separator: "|")
        // Shared input drafts cannot be carried into a different exact boon.
        // Keep the current draft across unchanged resident status/catalog polls.
        let levelIdentity = target.rawValue + "|" + option.id
        if acquisitionLevelIdentity != levelIdentity {
            if acquisitionLevelIdentity != nil { acquisitionLevel = "1" }
            acquisitionLevelIdentity = levelIdentity
        }
        let showingAnotherTarget = previousTarget != target || resolvedAcquisitionSignature != signature
        let resolution = TrainerOrderedOptionReconciler.resolve(
            previous: acquisitionRarity.isEmpty ? nil : acquisitionRarity,
            supported: option.rarities,
            preferredOrder: nativeRarityOrder
        )
        // A game-controlled rarity displays N/A but retains the last user's
        // meaningful choice for when another supported target is selected.
        if let rarity = resolution.option { acquisitionRarity = rarity }
        resolvedAcquisitionSignature = signature
        if showingAnotherTarget {
            acquisitionRarityAdjustment = resolution.adjustment
            let level = option.supportsLevel ? acquisitionLevelValue : nil
            let parametersChanged = previousRarity != resolution.option || previousLevel != level
            if let reviewAction, parametersChanged, hadSettings || resolution.requiresVisibleConfirmation {
                acquisitionReviewAction = reviewAction
                return false
            }
            acquisitionReviewAction = nil
        }
        return true
    }

    func selectAcquisitionRarity(_ rarity: String) {
        guard acquisitionRarityOptions.contains(rarity) else { return }
        acquisitionRarity = rarity
        acquisitionRarityAdjustment = .none
    }

    var canSubmitAcquisitionSettings: Bool {
        guard let option = acquisitionOption(acquisitionTarget) else { return false }
        if !option.rarities.isEmpty && !option.rarities.contains(acquisitionRarity) { return false }
        if option.supportsLevel {
            guard acquisitionLevelValue != nil else { return false }
        }
        return true
    }

    private var acquisitionLevelValue: Int? {
        guard let level = Int(acquisitionLevel.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...999_999).contains(level) else { return nil }
        return level
    }

    private func acquisitionParameters(for option: BoonOption) -> Hades2Acquisition? {
        if !option.rarities.isEmpty && !option.rarities.contains(acquisitionRarity) { return nil }
        let level: Int
        if option.supportsLevel {
            guard let value = acquisitionLevelValue else { return nil }
            level = value
        } else {
            level = 1
        }
        return Hades2Acquisition(rarity: option.rarities.isEmpty ? nil : acquisitionRarity, level: level)
    }

    private enum AcquisitionResolution {
        case ready(Hades2Acquisition)
        case reviewPending
        case invalid
    }

    private enum AcquisitionSubmitOutcome {
        case dispatched
        case reviewPending
        case rejected
    }

    private func reviewedAcquisition(
        for option: BoonOption, action: AcquisitionAction, invocation: AcquisitionInvocation
    ) -> AcquisitionResolution {
        if !activateAcquisition(action.target, reviewAction: action) {
            guard acquisitionReviewAction == action,
                  acquisitionParameters(for: option) != nil else {
                acquisitionReviewAction = nil
                return .invalid
            }
            return .reviewPending
        }
        if let review = acquisitionReviewAction {
            if review != action {
                guard invocation != .confirmation,
                      acquisitionParameters(for: option) != nil else { return .invalid }
                acquisitionReviewAction = action
                return .reviewPending
            }
            if invocation != .confirmation {
                return acquisitionParameters(for: option) == nil ? .invalid : .reviewPending
            }
        }
        guard let parameters = acquisitionParameters(for: option) else { return .invalid }
        acquisitionReviewAction = nil
        return .ready(parameters)
    }

    @discardableResult
    func acquireExactBoon(
        _ reward: String, force: Bool = false, invocation: AcquisitionInvocation = .button,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        acquireExactBoonResult(
            reward, force: force, invocation: invocation, completion: completion
        ) == .dispatched
    }

    private func acquireExactBoonResult(
        _ reward: String, force: Bool, invocation: AcquisitionInvocation, completion: ((Bool) -> Void)?
    ) -> AcquisitionSubmitOutcome {
        guard canAcquireExactReward,
              let option = liveExactBoon, option.id == reward,
              !force || option.supportsForceAcquisition
            else { return .rejected }
        switch reviewedAcquisition(
            for: option, action: force ? .forceExact : .exact, invocation: invocation
        ) {
        case .ready(let acquisition):
            send(
                .acquireExactBoon(
                    reward: reward,
                    rarity: acquisition.rarity,
                    level: option.supportsLevel ? acquisition.level : nil,
                    force: force
                ),
                title: force ? "hades2.spawn.forceEquipment" : "hades2.op.acquireSelectedReward",
                repeatableSpawn: true,
                completion: completion
            )
            return .dispatched
        case .reviewPending:
            return .reviewPending
        case .invalid:
            return .rejected
        }
    }

    @discardableResult
    func acquireChaosPair(
        blessingReward: String,
        curseReward: String,
        invocation: AcquisitionInvocation = .button,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        acquireChaosPairResult(
            blessingReward: blessingReward,
            curseReward: curseReward,
            invocation: invocation,
            completion: completion
        ) == .dispatched
    }

    private func acquireChaosPairResult(
        blessingReward: String,
        curseReward: String,
        invocation: AcquisitionInvocation,
        completion: ((Bool) -> Void)?
    ) -> AcquisitionSubmitOutcome {
        guard canAcquireChaosPair, blessingReward == selectedChaosBlessing, curseReward == selectedChaosCurse,
              let (blessing, curse) = liveChaosPair else { return .rejected }
        switch reviewedAcquisition(for: blessing, action: .chaos, invocation: invocation) {
        case .ready(let acquisition):
            send(
                .acquireChaosPair(
                    blessing: blessing.targetID,
                    curse: curse.targetID,
                    rarity: acquisition.rarity,
                    level: blessing.supportsLevel ? acquisition.level : nil
                ),
                title: "hades2.op.acquireChaosPair",
                completion: completion
            )
            return .dispatched
        case .reviewPending:
            return .reviewPending
        case .invalid:
            return .rejected
        }
    }

    @discardableResult
    func openSellTraits() -> Bool {
        guard canOpenSellTraits else { return false }
        send(
            .openSellTraits,
            title: "hades2.receipt.openPurgingPool",
            announceSuccess: false
        )
        return true
    }

    private func currentTrait(matching selection: CurrentRunTrait) -> CurrentRunTrait? {
        guard canMutateTraits else { return nil }
        // A rendered row can outlive its run or its observed value. Match the
        // opaque owner and the expected mutation fields, not its display text.
        return currentRunTraits.first { trait in
            trait.generationID.utf8.elementsEqual(selection.generationID.utf8)
                && trait.runID.utf8.elementsEqual(selection.runID.utf8)
                && trait.instanceID.utf8.elementsEqual(selection.instanceID.utf8)
                && trait.name.utf8.elementsEqual(selection.name.utf8)
                && trait.family == selection.family
                && trait.level == selection.level
                && trait.rarity == selection.rarity
                && trait.sameNameCount == selection.sameNameCount
                && trait.remainingUses == selection.remainingUses
                && trait.lifecycleState == selection.lifecycleState
                && trait.linkedTrait == selection.linkedTrait
                && trait.removalScopeAllMatching == selection.removalScopeAllMatching
        }
    }

    func setTraitLevel(_ selection: CurrentRunTrait, targetLevel: String) {
        guard let trait = currentTrait(matching: selection), trait.canIncreaseLevel else { return }
        let trimmed = targetLevel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let level = Int(trimmed), level > trait.level, level <= 999_999 else { return }
        send(
            .setTraitLevel(trait, targetLevel: level),
            title: "hades2.receipt.traitLevelAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func setTraitRarity(_ selection: CurrentRunTrait, rarity: String) {
        guard let trait = currentTrait(matching: selection), trait.canSetRarity,
              trait.availableRarities.contains(rarity), rarity != trait.rarity else { return }
        send(
            .setTraitRarity(trait, rarity: rarity),
            title: "hades2.receipt.traitRarityAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func setTraitRemainingUses(_ selection: CurrentRunTrait, targetRemainingUses: String) {
        guard let trait = currentTrait(matching: selection), trait.canSetRemainingUses else { return }
        let trimmed = targetRemainingUses.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uses = Int(trimmed), (1...999_999).contains(uses),
              trait.remainingUses != Double(uses) else { return }
        send(
            .setTraitRemainingUses(trait, targetRemainingUses: uses),
            title: "hades2.receipt.traitDurationAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func expireTrait(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canExpire else { return }
        send(
            .expireTrait(trait),
            title: "hades2.receipt.traitExpiryAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    /// Remove the observed live target through the capability selected by the
    /// Hades runtime. Ordinary boons use exact instance teardown; special
    /// lifecycle actions retain their game-owned cancellation/owner semantics.
    func removeTrait(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canRemove else { return }
        send(
            .removeTrait(trait),
            title: "hades2.receipt.traitRemoveAction",
            announceSuccess: false
        )
    }

    func advanceTraitLifecycle(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canAdvanceLifecycle else { return }
        send(
            .advanceTraitLifecycle(trait),
            title: "hades2.receipt.traitLifecycleAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func performSpecialReward(_ reward: String) {
        _ = performSpecialReward(reward, completion: nil)
    }

    @discardableResult
    func performSpecialReward(_ reward: String, completion: ((Bool) -> Void)?) -> Bool {
        guard let option = Self.specialRewards(in: boons).first(where: { $0.id == reward }) else { return false }
        if option.kind == "native_choice" {
            // Native modal presentation remains exclusive, unlike repeatable drops.
            guard canOpenSpecialChoice, !option.sourceId.isEmpty else { return false }
            send(
                .openSpecialChoice(source: option.sourceId),
                title: "hades2.receipt.openChoice",
                titleArguments: [option.nativeChoiceTitle.isEmpty
                    ? "hades2.spawn.rewardChoice"
                    : option.nativeChoiceTitle],
                announceSuccess: false,
                // Match Sell Boons: typed receipts own the eventual outcome.
                // Transport acceptance may reject immediately, but it cannot
                // play the same completed sound as a confirmed drop.
                completion: completion.map { report in { accepted in
                    if !accepted { report(false) }
                } }
            )
            return true
        }
        return spawnBoon(option.id, completion: completion)
    }

    func setMultiplier(_ key: String, text: String) {
        guard canEditDesired,
              let feature = Hades2MultiplierKey(rawValue: key),
              feature.runtimeOwner == .resident,
              let value = Double(text),
              value.isFinite,
              feature.range.contains(value) else { return }
        let current: Double
        switch feature {
        case .damageMultiplier: current = damageMultiplier
        case .moneyMultiplier: current = moneyMultiplier
        case .resourceMultiplier: current = resourceMultiplier
        case .gameSpeed: return
        }
        if abs(current - value) < 0.0001 {
            return
        }
        switch feature {
        case .damageMultiplier: damageMultiplier = value
        case .moneyMultiplier: moneyMultiplier = value
        case .resourceMultiplier: resourceMultiplier = value
        case .gameSpeed: return
        }
        sendEdit(request: .setDesired(feature: feature.rawValue, value: value), title: "hades2.op.updateMultiplier")
    }

    func setCounter(_ counter: String, text: String) {
        if counter == "biomeTime" {
            guard canSetBiomeTime, let target = Self.parseBiomeTime(text),
                  !(biomeTimeLocked && target == 0) else { return }
            if biomeTime == Double(target) { return }
            sendEdit(request: .setCounter(counter: "biomeTime", value: Double(target)),
                     title: "hades2.op.updateBiomeTime")
            return
        }
        guard counter == "spellCharge", canSetSpellCharge, let value = Double(text), value.isFinite, (0...999_999).contains(value) else { return }
        if counter == "spellCharge", let current = spellCharge, abs(current - value) < 0.0001 { return }
        sendEdit(request: .setCounter(counter: counter, value: value), title: "hades2.op.updateCounter")
    }

    private func applyProfileShortcuts(_ values: [String: Any]) {
        switch shortcutStore.applyProfile(values) {
        case .applied:
            profileShortcutWarning = nil
            installHotkeys()
        case .unsupportedLayoutVersion(let version):
            // Other Profile settings have already been applied. Keep the current
            // shortcuts intact and explain the partial compatibility result where
            // the user initiated the load.
            profileShortcutWarning = presentation(
                "hades2.error.profileShortcutLayoutUnsupported",
                arguments: [String(version)]
            )
        case .invalidLayoutVersion:
            profileShortcutWarning = presentation("host.hotkeys.profileLayoutInvalid")
        case .storageUnavailable:
            profileShortcutWarning = presentation("host.hotkeys.layoutUnavailable")
        }
    }

    var shortcutEditingUnavailableKey: String? {
        shortcutStore.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }

    func shortcutChord(_ action: ShortcutAction) -> HotkeyChord { shortcutStore.chord(action) }
    func shortcutText(_ action: ShortcutAction) -> String { shortcutStore.chord(action).displayText }

    func resetShortcuts() {
        guard shortcutStore.resetToDefaults() else { return }
        installHotkeys()
    }

    @discardableResult
    func setShortcut(action: ShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch shortcutStore.set(action, chord: chord) {
        case .applied:
            installHotkeys()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }

    private func featureHotkeyFeedback(_ key: Hades2FeatureKey, targetEnabled: Bool) -> TrainerHotkeyFeedback {
        guard targetEnabled else { return .disabled }
        if activeFeatures[key.rawValue] == true { return .enabled }
        if dormantFeatures[key.rawValue] == true || !connected || status != "ready" { return .deferred }
        // Success without evidence of activation must get a distinct sound;
        // neither "enabled" nor "deferred" is a truthful status here.
        return .unconfirmed
    }

    private func performFeatureShortcut(_ key: Hades2FeatureKey) {
        let targetEnabled = !desiredFeatureEnabled(key)
        feature(key, value: targetEnabled) { [weak self] success in
            guard let self else { return }
            guard success else {
                TrainerHotkeyFeedbackPlayer.play(.rejected)
                return
            }
            let feedback = self.featureHotkeyFeedback(key, targetEnabled: targetEnabled)
            if case .unconfirmed = feedback {
                self.presentFeedback(self.presentation("hades2.shortcut.unconfirmed"), tone: .information)
            }
            TrainerHotkeyFeedbackPlayer.play(feedback)
        }
    }

    private func rejectShortcut(_ action: ShortcutAction) {
        appendLog("shortcut.rejected action=\(action.rawValue) reason=unavailable")
        presentFeedback(presentation("hades2.shortcut.unavailable"), tone: .warning)
        TrainerHotkeyFeedbackPlayer.play(.rejected)
    }

    // Also used by synthetic Model -> Backend tests. Registration and event
    // delivery stay in the generic GlobalHotkeys adapter.
    func performShortcut(_ action: ShortcutAction) {
        appendLog("shortcut.received action=\(action.rawValue)")
        guard !exiting else {
            rejectShortcut(action)
            return
        }
        if action == .disableAll {
            // An offline reset only clears the saved settings.
            guard canDisableAll else {
                rejectShortcut(action)
                return
            }
            let successFeedback: TrainerHotkeyFeedback = connected ? .disabled : .deferred
            disableAll { success in
                TrainerHotkeyFeedbackPlayer.play(success ? successFeedback : .rejected)
            }
            return
        }
        switch action {
        case .invincibility, .infiniteHealth, .infiniteMana, .infiniteMoney, .infiniteRerolls,
             .instantCastCooldown, .hexAlwaysReady,
             .infiniteAmmo, .autoMiniGames, .boonRarityEnabled,
             .forceEnableRerolls, .moneyMultiplierEnabled, .resourceMultiplierEnabled:
            // Durable desired edits are FIFO; earlier requests do not discard
            // newer hotkey intent.
            guard canEditDesired, let key = action.featureKey else {
                rejectShortcut(action)
                return
            }
            performFeatureShortcut(key)
        case .applyWorldExit:
            guard toggleSelectedWorldExit(completion: { success in
                TrainerHotkeyFeedbackPlayer.play(success ? .deferred : .rejected)
            }) else {
                rejectShortcut(action)
                return
            }
        case .generateFlora, .generateMining, .generateDigging, .generateShades, .generateFishing:
            guard let family = action.gatheringFamily,
                  generateGathering(family, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .generateChamberFacility:
            guard generateChamberFacility(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .generateChaosGate:
            guard generateChaosGate(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .matureGarden:
            guard matureGarden(completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .decreaseGameSpeed, .increaseGameSpeed:
            let delta = action == .decreaseGameSpeed ? -0.1 : 0.1
            let next = min(Self.gameSpeedInputRange.upperBound,
                           max(Self.gameSpeedInputRange.lowerBound, gameSpeed + delta))
            guard canEditDesired, abs(gameSpeed - next) >= 0.0001 else {
                rejectShortcut(action)
                return
            }
            setGameSpeedValue(next, completion: Self.playOneShotShortcutResult)
        case .spawnOlympian:
            guard !selectedOlympianReward.isEmpty,
                  spawnBoon(selectedOlympianReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .spawnPickup:
            guard !selectedPickupReward.isEmpty,
                  spawnBoon(selectedPickupReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .spawnSpecial:
            guard !selectedSpecialReward.isEmpty,
                  performSpecialReward(selectedSpecialReward, completion: Self.playOneShotShortcutResult) else {
                rejectShortcut(action)
                return
            }
        case .openSellTraits:
            // Modal acceptance is provisional. Its typed action receipt owns
            // the eventual opened/failed outcome, so do not play a completion
            // sound from the transport callback here.
            guard openSellTraits() else {
                rejectShortcut(action)
                return
            }
        case .applyNextOccurrence:
            guard toggleNextOccurrence(
                    completion: { success in
                        TrainerHotkeyFeedbackPlayer.play(success ? .deferred : .rejected)
                    }
                  ) else {
                rejectShortcut(action)
                return
            }
        case .disableAll: break
        }
    }

    private static func playOneShotShortcutResult(_ success: Bool) {
        TrainerHotkeyFeedbackPlayer.play(success ? .completed : .rejected)
    }

    private func installHotkeys() {
        hotkeys = nil
        let instance = services.makeHotkeys(registrationChanged: { [weak self] failure in
            // Every page switch re-registers; an unchanged write would redraw the page.
            if self?.shortcutRegistrationFailure != failure { self?.shortcutRegistrationFailure = failure }
        }) { [weak self] actionID in
            guard let self, let action = ShortcutAction(rawValue: actionID) else { return }
            self.performShortcut(action)
        }
        let bindings = ShortcutAction.allCases.map { action in
            HotkeyBinding(actionID: action.rawValue, chord: shortcutChord(action))
        }
        instance.register(bindings)
        hotkeys = instance
    }

    private func appendLog(_ line: String, source: String = "HOST") {
        logSink.append(line, source: source)
    }

    private func detachForTermination(completion: @escaping () -> Void) {
        guard connected else {
            finishExit(completion: completion)
            return
        }
        sendBarrier(.disconnect, title: "hades2.op.exitDetach", announceSuccess: false) { [weak self] _ in
            guard let self else { completion(); return }
            self.finishExit(completion: completion)
        }
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        guard !exiting else { completion(); return }
        exiting = true
        invalidateTextEdits()
        guard backendSession.isRunning else {
            finishExit(completion: completion)
            return
        }

        // Reset durable intent even when the game is disconnected. Native
        // teardown retains the attachment that was observed when quit began.
        let targetAtQuit = terminationTargetObservation ?? services.targetObservation
        let pidAtQuit = pid
        sendBarrier(.resetDesired, title: "hades2.op.exitReset", announceSuccess: false) { [weak self] _ in
            guard let self else { completion(); return }
            guard self.connected, let pidAtQuit, self.pid == pidAtQuit,
                  self.services.targetObservation == targetAtQuit else {
                self.detachForTermination(completion: completion)
                return
            }
            self.sendBarrier(.disableAllOnQuit(attachedPID: pidAtQuit),
                             title: "hades2.op.exitCleanup", announceSuccess: false) { [weak self] _ in
                guard let self else { completion(); return }
                self.detachForTermination(completion: completion)
            }
        }
    }

    private func finishExit(completion: @escaping () -> Void) {
        invalidateTextEdits()
        completion()
    }
}

private extension Hades2FeatureKey {
    @MainActor
    var modelKeyPath: ReferenceWritableKeyPath<Hades2TrainerModel, Bool> {
        switch self {
        case .invincibility: return \.invincibility
        case .infiniteHealth: return \.infiniteHealth
        case .infiniteMana: return \.infiniteMana
        case .infiniteMoney: return \.infiniteMoney
        case .infiniteRerolls: return \.infiniteRerolls
        case .instantCastCooldown: return \.instantCastCooldown
        case .hexAlwaysReady: return \.hexAlwaysReady
        case .infiniteAmmo: return \.infiniteAmmo
        case .autoMiniGames: return \.autoMiniGames
        case .boonRarityEnabled: return \.boonRarityEnabled
        case .forceEnableRerolls: return \.forceEnableRerolls
        case .moneyMultiplierEnabled: return \.moneyMultiplierEnabled
        case .resourceMultiplierEnabled: return \.resourceMultiplierEnabled
        }
    }
}
