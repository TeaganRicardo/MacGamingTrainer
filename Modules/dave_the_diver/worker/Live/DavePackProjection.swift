import Foundation

/// No game-specific state is stored by the generic Host. The module projects
/// its actual command receipts, settings and verified native owner.
struct DavePackEvidence {
    typealias Binding = RuntimeTargetSession<DavePreferences, DaveLive.Snapshot>.Binding
    let owner: Binding?
    let snapshot: DaveLive.Snapshot?
    let desired: DavePreferences
    let settingsAvailable: Bool
    let recovery: [String: Any]?
    let writable: Bool
    let retainedReceiptPending: Bool
    let liveRestartRequired: Bool
    let observedPID: Int32?
    let directState: String
    let metricAcquisition: String?
    let verifiedLifetime: ProcessLifetime?
}

/// The same shipped address book is used by the sealed Core declaration and
/// the Worker. The Worker needs only native store/item addresses, not labels.
struct DavePackCatalog: Decodable {
    struct Item: Decodable {
        struct Address: Decodable { let store: String; let item: Int }
        let id: String
        let params: Address
    }
    let items: [Item]
}

struct DavePackInventory {
    struct Scope: Equatable {
        let owner: DavePackEvidence.Binding
        let generation: UInt32
        let saveToken: UInt64
    }
    private var inventory = OwnerBoundObservation<Scope, [String: [String: Int]]>()
    var scope: Scope? { inventory.scope }
    private var stale = true

    mutating func observe(_ evidence: DavePackEvidence, command: SelectedWorkerCommand?, payload: [String: Any]) {
        guard let owner = evidence.owner, let snapshot = evidence.snapshot, snapshot.region != 0,
              snapshot.saveToken != 0, snapshot.available & DaveLive.actions["storage"]! != 0 else {
            inventory.bind(nil)
            stale = true
            return
        }
        let next = Scope(owner: owner, generation: snapshot.generation, saveToken: snapshot.saveToken)
        if inventory.bind(next) { stale = true }
        if command == .status || command == .observeScene || command == .connect { stale = true }
        if let observed = payload["items"] as? [String: [String: Int]] {
            inventory.publish(observed, for: next)
            stale = false
        } else if command == .observeItems {
            // The game may not start this read; only the next eligible receipt
            // can request another. Core never retries the resource read itself.
            stale = true
        }
        if let update = payload["itemUpdate"] as? [String: Any],
           let store = update["store"] as? String, let item = update["item"] as? NSNumber,
           let count = update["count"] as? NSNumber {
            inventory.update(for: next) { counts in counts[store]?[String(item.intValue)] = count.intValue }
        }
    }

    mutating func markStale() { stale = true }

    func report(catalog: DavePackCatalog) -> BackendFields {
        var items = BackendFields()
        if let counts = inventory.value {
            for item in catalog.items {
                guard let store = counts[item.params.store] else { continue }
                items[item.id] = .object(["value": .integer(Int64(store[String(item.params.item)] ?? 0))])
            }
        }
        // An empty reported store is authoritative zero for its known items.
        // An absent store has no value, even when all other stores are loaded.
        return ["items": .object(items), "refreshNeeded": .bool(scope != nil && stale),
                "missingIssue": DavePackProjection.text("daveTheDiver.status.storage")]
    }
}

/// Preserve the existing safe scene/control transition log at the owner of
/// native observations. Only stable module identifiers and the same bounded
/// status classifications are written through the existing Worker log stream.
private struct DavePackRuntimeLog {
    private var previous: String?
    private static let releases = ["scene", "owner", "protection", "weapon", "tool", "speed", "buffs", "control", "report"]
    private static let scenes = ["unavailable", "dive", "restaurant", "boat"]
    private static let issues: Set<String> = ["discovery", "restart", "recovery", "invalidSnapshot", "observation", "readback"]

    mutating func record(_ evidence: DavePackEvidence, payload: [String: Any]) {
        let line: String
        var reasons: [String] = []
        if let snapshot = evidence.snapshot {
            let region = Self.scenes[Int(snapshot.region)]
            reasons = Self.releases.enumerated().compactMap { snapshot.releases & (1 << $0.offset) != 0 ? $0.element : nil }
            let available = DaveLive.features.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            let active = DaveLive.features.filter { snapshot.active & $0.value != 0 }.keys.sorted()
            let tracked = region == "restaurant" ? ["wasabi"] : ["drones", "traps", "battery", "itemCount"]
            let supplies = tracked.map { id in
                let status = snapshot.values[id].map { $0 > 0 ? "ready" : "empty" } ?? "absent"
                return "\(id)=\(status)"
            }.joined(separator: " ")
            let fishing = "frozen=\(snapshot.frozenFish) removedStops=\(snapshot.removedStops)"
            line = "DaveState scene=\(region) generation=\(snapshot.generation) " +
                "desired=\(evidence.desired.switches.sorted().joined(separator: ",")) active=\(active.joined(separator: ",")) " +
                "locks=\(snapshot.locked.sorted().joined(separator: ",")) available=\(available.joined(separator: ",")) " +
                "readOnly=\(snapshot.readOnly.sorted().joined(separator: ","))" +
                (region == "dive" ? " \(fishing) \(supplies)" : region == "restaurant" ? " \(supplies)" : "")
        } else {
            let issue = (payload["statusIssue"] as? String).flatMap { Self.issues.contains($0) ? $0 : nil }
            guard issue != nil || previous?.hasPrefix("DaveState scene=") == true else { return }
            line = "DaveState disconnected cause=\(issue ?? "closed")"
        }
        guard previous != line || !reasons.isEmpty else { return }
        previous = line
        let detail = reasons.isEmpty ? "" : " released=\(reasons.joined(separator: ","))"
        FileHandle.standardError.write(Data((line + detail + "\n").utf8))
    }
}

/// Complete reports are assembled from current native/durable evidence, not
/// earlier UI values. Status/discovery and item reads remain explicit commands.
struct DavePackProjection {
    private let catalog: DavePackCatalog
    private var inventory = DavePackInventory()
    // Use the shared Core/Backend authority directly. These are different
    // actual native actor domains, never two queues of staged mutations.
    private var diveAuthority = MetricPreEntryAuthority<DavePackEvidence.Binding, UInt32>()
    private var serviceAuthority = MetricPreEntryAuthority<DavePackEvidence.Binding, UInt32>()
    private static let diveFields: Set<String> = [
        "oxygenLevel", "oxygenCapacity", "drones", "traps", "swimSpeed", "depthBonus", "hitGrace", "breathTime"
    ]
    private static let serviceFields: Set<String> = ["wasabi", "stamina", "serving", "charm"]

    // Dave's actual native snapshot groups player/breath and Main operation/
    // StaffDave separately. Region alone does not prove a service is open.
    private static func ownerGeneration(_ evidence: DavePackEvidence, region: UInt32,
                                        fields: Set<String>) -> UInt32? {
        // At least one current editable sibling must attest the group.
        // A generation alone could be reused by a replacement lease.
        guard let snapshot = evidence.snapshot, snapshot.region == region, snapshot.saveToken != 0,
              fields.contains(where: { snapshot.values[$0] != nil && !snapshot.readOnly.contains($0) }) else { return nil }
        return snapshot.generation
    }
    private var runtimeLog = DavePackRuntimeLog()
    private var discovery: [String: Any] = [:]

    init(resource: URL) throws {
        catalog = try JSONDecoder().decode(DavePackCatalog.self, from: Data(contentsOf: resource))
    }

    mutating func observeDefiniteRefusal() { inventory.markStale() }

    static func text(_ key: String, _ arguments: [String] = []) -> BackendValue {
        .object(["key": .string(key), "arguments": .array(arguments.map(BackendValue.string))])
    }

    private static let everywhere: Set<String> = ["moneyMultiplier", "itemMultiplier", "noMaterialConsume", "fishFarmIgnoreDensity"]
    private static let allFields = Set(DaveLive.fields).subtracting(["gameSpeed"])

    static func number(_ value: Float) -> BackendValue {
        // Preserve the shortest decimal that round-trips the native Float.
        // A widened NSNumber's extra binary digits must never become a new edit.
        BackendValue(number: Double(String(value))!)
    }

    mutating func workbench(_ evidence: DavePackEvidence, command: SelectedWorkerCommand?,
                            receipt: WorkerReply, params: BackendFields = [:]) -> BackendFields {
        let payload = receipt.payload
        if payload["liveAvailable"] != nil { discovery = payload }
        inventory.observe(evidence, command: command, payload: payload)
        // Only existing verified discovery and current native observations
        // can provide authority. Pass refusal/cleanup/uncertainty as absence
        // of evidence; the shared authority owns token retirement.
        let releasing: Set<SelectedWorkerCommand> = [.disconnect, .disableAll, .quit,
            .localDisconnect, .localDisableAll, .localQuit, .prepare, .restore]
        let acquisition = command.map { !releasing.contains($0) } == true
            && payload["statusIssue"] == nil && payload["localCleanup"] == nil
            && evidence.settingsAvailable && !evidence.liveRestartRequired && !evidence.retainedReceiptPending
            && (evidence.owner == nil || (evidence.writable && evidence.snapshot != nil))
            ? evidence.metricAcquisition : nil
        let save = evidence.snapshot.flatMap { $0.saveToken == 0 ? nil : String($0.saveToken) }
        let diveOwner = Self.ownerGeneration(evidence, region: 1, fields: Self.diveFields)
        let serviceOwner = Self.ownerGeneration(evidence, region: 2, fields: Self.serviceFields)
        let diveGrant = diveAuthority.observe(acquisition: acquisition, lifetime: evidence.verifiedLifetime,
                                               lease: evidence.owner, owner: diveOwner, context: save)
        let serviceGrant = serviceAuthority.observe(acquisition: acquisition, lifetime: evidence.verifiedLifetime,
                                                     lease: evidence.owner, owner: serviceOwner, context: save)
        if payload["liveAvailable"] != nil || evidence.snapshot == nil { runtimeLog.record(evidence, payload: payload) }
        let snapshot = evidence.snapshot
        let connected = evidence.owner != nil
        let ready = snapshot.map { $0.region != 0 } == true
        let available = Set(DaveLive.features.compactMap { name, bit in
            snapshot.map { $0.available & bit != 0 } == true && (ready || Self.everywhere.contains(name)) ? name : nil
        })
        let active = Set(DaveLive.features.compactMap { name, bit in
            snapshot.map { $0.active & bit != 0 } == true && available.contains(name) ? name : nil
        })
        let values = ready ? snapshot!.values : [:]
        let locks = Set(snapshot?.locked ?? []).subtracting(snapshot?.readOnly ?? [])
        let readonly = Set(snapshot?.readOnly ?? [])
        let restart = evidence.liveRestartRequired || discovery["liveRestartRequired"] as? Bool == true
        let state = evidence.directState
        let prep = discovery["preparation"] as? String ?? "missing"
        let unsupportedBuild = discovery["unsupportedBuild"] as? String
        let targetIssue = (discovery["targetIssue"] as? [String: Any]).flatMap { row in
            (row["key"] as? String).map { Self.text($0, row["arguments"] as? [String] ?? []) }
        }
        let running = evidence.observedPID != nil || state != "absent" || targetIssue != nil
        let live = connected || evidence.observedPID != nil && (state == "ready" || state == "restart")
        let canLaunch = !running && discovery["canLaunch"] as? Bool == true
        // A running game that cannot connect still reports the installed signature.
        let preparation: BackendValue? = switch prep {
        case "stock": Self.text(running ? "daveTheDiver.status.unprepared" : "daveTheDiver.status.prepareFirst")
        case "prepared": Self.text(running ? "daveTheDiver.status.verified" : "daveTheDiver.status.launchable")
        case "repair", "conflict": Self.text("daveTheDiver.status.conflict")
        case "newer": Self.text("daveTheDiver.status.newerBackupRecord")
        default: nil
        }
        let detail: BackendValue = {
            if restart { return Self.text("host.status.restartRequired") }
            if connected { return snapshot == nil ? Self.text("host.backend.error.observationUnavailable") : Self.text("host.connected") }
            if live { return Self.text("daveTheDiver.status.ready") }
            if let targetIssue { return targetIssue }
            if !running {
                if unsupportedBuild != nil { return Self.text("daveTheDiver.status.incompatible") }
                if let preparation { return preparation }
            } else {
                switch state {
                case "unsupported": return Self.text("daveTheDiver.status.unsupported")
                case "incompatible": return Self.text("daveTheDiver.status.incompatible")
                case "verified": if let preparation { return preparation }
                default: break
                }
            }
            return Self.text(running ? "daveTheDiver.status.missing" : "daveTheDiver.status.offline")
        }()
        let settingsIssue = evidence.settingsAvailable ? nil : Self.text("daveTheDiver.status.settings")
        let liveIssue = restart ? Self.text("host.status.restartRequired") :
            connected && snapshot == nil ? Self.text("host.backend.error.observationUnavailable") :
            connected && !evidence.writable ? Self.text(
                evidence.recovery?["outcome"] as? String == "unknown"
                    ? "host.backend.error.targetOutcomeUnknown" : "host.backend.error.observationUnavailable") : nil
        let preferenceIssue = settingsIssue
        func issue(_ field: String) -> BackendValue? {
            if readonly.contains(field) { return Self.text("daveTheDiver.status.currencyReadOnly") }
            if let liveIssue { return liveIssue }
            guard connected else { return detail }
            if values[field] != nil { return nil }
            switch field {
            case "itemCount": return Self.text("daveTheDiver.status.items")
            case "battery": return Self.text("daveTheDiver.status.battery")
            case "gold", "bei", "chefFlame", "followers", "research", "trust": return Self.text("daveTheDiver.status.profile")
            case "wasabi", "stamina", "serving", "likes", "charm", "tips", "otherSales": return Self.text("daveTheDiver.status.restaurant")
            default: return Self.text("daveTheDiver.status.waiting")
            }
        }
        let binding: BackendValue? = snapshot.map { .object(["generation": .integer(Int64($0.generation))]) }
        var controls = BackendFields()
        for id in DaveLive.toggles {
            let chosen = evidence.desired.switches.contains(id)
            var control: BackendFields = ["value": .bool(chosen), "active": .bool(active.contains(id)),
                                          "dormant": .bool(chosen && !active.contains(id))]
            control["issue"] = preferenceIssue
            controls[id] = .object(control)
        }
        for (name, rate) in evidence.desired.rates {
            var control: BackendFields = ["value": Self.number(rate)]
            control["issue"] = preferenceIssue
            var readback: BackendFields = ["kind": .string(connected ? "configured" : "setting")]
            // Snapshot.rates contains only rates active in this scene. Keep
            // the durable preset separate from the rate actually in effect.
            if connected, let actual = snapshot?.rates[name] { readback["value"] = Self.number(actual) }
            control["readback"] = .object(readback)
            controls[name + "Rate"] = .object(control)
        }
        var speed: BackendFields = ["value": Self.number(evidence.desired.speed)]
        speed["issue"] = preferenceIssue
        var readback: BackendFields = ["kind": .string(connected ? "configured" : "setting")]
        if connected { readback["value"] = values["gameSpeed"].map(Self.number) }
        speed["readback"] = .object(readback)
        controls["gameSpeed"] = .object(speed)
        for field in Self.allFields {
            // Do not suppress a genuine observation or explicit read-only
            // refusal to manufacture an awaiting-owner report.
            let candidate = Self.diveFields.contains(field) ? diveGrant : Self.serviceFields.contains(field) ? serviceGrant : nil
            let grant = candidate.flatMap { candidate -> MetricPreEntry? in
                guard !readonly.contains(field), liveIssue == nil,
                      candidate.phase != .awaitingOwner || values[field] == nil else { return nil }
                return candidate
            }
            let controlBinding = grant?.phase == .awaitingOwner ? nil : binding
            let entry = grant?.reportValue
            var control = BackendFields()
            control["binding"] = controlBinding
            control["value"] = values[field].map { BackendValue(number: DaveLive.displayedValue(field, $0)) }
            control["issue"] = grant == nil ? issue(field) : nil
            control["preEntry"] = entry
            // Dynamic bounds use command units; the declared static limits
            // remain the same as the original editor.
            if let snapshot {
                switch field {
                case "oxygenLevel":
                    control["ceiling"] = values["oxygenCapacity"].map { BackendValue(number: max(1, Double($0))) }
                case "oxygenCapacity":
                    control["minimum"] = values["oxygenLevel"].map { BackendValue(number: min(9999, max(1, Double($0)))) }
                case "rounds":
                    control["minimum"] = .integer(0)
                    control["ceiling"] = BackendValue(number: max(1, Double(values["magazine"] ?? 1)))
                case "magazine": control["minimum"] = BackendValue(number: min(999, max(Double(snapshot.baseRounds), Double(values["rounds"] ?? 0))))
                case "drones", "traps", "wasabi":
                    control["minimum"] = .integer(0)
                    if field == "wasabi", values[field] != nil { control["ceiling"] = .integer(Int64(max(1, snapshot.maxWasabi))) }
                case "stamina": control["minimum"] = .real(0)
                case "battery": control["minimum"] = .real(active.contains("infiniteItems") ? 0.01 : 0)
                default: break
                }
            }
            // The combined Unlimited Tools switch belongs to exactly one
            // card; the uses card is its fallback if no battery is selected.
            if field == "battery" || field == "itemCount" {
                control["lockVisible"] = .bool(field == (values["battery"] == nil ? "itemCount" : "battery"))
            }
            controls[field] = .object(control)
            if DaveLive.lockable.contains(field) {
                var lock = BackendFields()
                lock["binding"] = grant?.phase == .awaitingOwner ? nil : (binding ?? .object([:]))
                if values[field] != nil {
                    lock["value"] = .bool(locks.contains(field))
                    lock["active"] = .bool(locks.contains(field))
                }
                lock["issue"] = settingsIssue ?? (grant == nil ? issue(field) : nil)
                if grant == nil, snapshot?.saveToken == 0, lock["issue"] == nil {
                    lock["issue"] = Self.text("daveTheDiver.status.profile")
                }
                if lock["issue"] == nil { lock["preEntry"] = entry }
                controls[field + "Lock"] = .object(lock)
            }
        }
        var owned: BackendFields = ["resource": .object(inventory.report(catalog: catalog))]
        owned["binding"] = inventory.scope.map { .object(["generation": .integer(Int64($0.generation))]) }
        owned["issue"] = liveIssue ?? (connected ? (inventory.scope == nil ? Self.text("daveTheDiver.status.profile") : nil) : detail)
        controls["ownedItems"] = .object(owned)
        for (id, code) in [("waterCrops", "crops"), ("ripenCrops", "crops"), ("breedFish", "breeding")] {
            var control = BackendFields()
            let available = snapshot.map { $0.saveToken != 0 && $0.available & DaveLive.actions[code]! != 0 } == true
            control["issue"] = liveIssue ?? (!connected ? detail : available
                ? nil : Self.text(code == "breeding" ? "daveTheDiver.status.fishFarm" : "daveTheDiver.status.farm"))
            control["binding"] = available ? binding : nil
            controls[id] = .object(control)
        }
        for id in ["prepare", "restore"] {
            var control = BackendFields()
            if running { control["issue"] = Self.text("daveTheDiver.status.quitFirst") }
            else if prep == "newer" { control["issue"] = Self.text("host.preparation.error.newerRecord") }
            else if unsupportedBuild != nil && id == "prepare" { control["issue"] = detail }
            else if prep != "repair" && prep != (id == "prepare" ? "stock" : "prepared") { control["issue"] = detail }
            controls[id] = .object(control)
        }
        var sessionIssues = BackendFields()
        if !live || !running || (restart && !evidence.retainedReceiptPending) { sessionIssues["connect"] = detail }
        if !connected && !running { sessionIssues["disconnect"] = detail }
        if !canLaunch { sessionIssues["launch"] = running ? Self.text("daveTheDiver.status.quitFirst") : detail }
        var issues = [BackendValue]()
        func current(_ id: String, _ key: String) {
            issues.append(.object(["id": .string("daveTheDiver." + id), "text": Self.text(key)]))
        }
        if restart { current("restartRequired", "host.status.restartRequired") }
        if connected && snapshot == nil { current("observationUnavailable", "host.backend.error.observationUnavailable") }
        if let outcome = evidence.recovery?["outcome"] as? String, ["unknown", "unconfirmed"].contains(outcome) {
            current("recovery", "host.backend.error.targetOutcomeUnknown")
        }
        if !evidence.settingsAvailable { current("settingsUnavailable", "daveTheDiver.status.settings") }
        if let unsupportedBuild {
            issues.append(.object(["id": .string(WorkbenchState.CurrentIssue.unsupportedGameID),
                                   "text": Self.text("daveTheDiver.status.incompatible", [unsupportedBuild])]))
        } else if prep == "conflict" || prep == "repair" { current("preparation", "daveTheDiver.status.conflict") }
        if prep == "newer" { current("preparation", "daveTheDiver.status.newerBackupRecord") }
        if running, state == "verified", prep == "stock" { current("unprepared", "daveTheDiver.status.unprepared") }
        var report: BackendFields = ["connected": .bool(connected), "status": Self.text(running ? "host.status.running" : "host.status.notRunning"),
            "detail": detail, "controls": .object(controls), "connectionMode": .string(live ? "attachable" : canLaunch ? "launchOwned" : "offlineOnly"),
            "sessionIssues": .object(sessionIssues), "currentIssues": .array(issues)]
        if snapshot != nil { report["runtimeRevision"] = .string(String(DaveLive.Packet.tag)) }
        if command == .setFeature, case .string(let id)? = params["feature"], case .bool(let enabled)? = params["enabled"] {
            let tag = receipt.target["kind"] as? String == "independent" || !available.contains(id) ? "deferred"
                : active.contains(id) == enabled ? "completed" : "unconfirmed"
            report["shortcutFeedback"] = .string(tag)
        } else if command == .setGameSpeed {
            let tag = receipt.target["kind"] as? String == "independent" || !available.contains("gameSpeed") ? "deferred"
                : values["gameSpeed"] == evidence.desired.speed ? "completed" : "unconfirmed"
            report["shortcutFeedback"] = .string(tag)
        } else if command == .disableAll {
            report["shortcutFeedback"] = .string(receipt.target["kind"] as? String == "independent" ? "deferred" : "disabled")
        } else if command == .prepare || command == .restore {
            // Direct preparation has verified the stopped installation.
            report["shortcutFeedback"] = .string("completed")
        }
        if let cleanup = payload["localCleanup"] as? String {
            report["shortcutFeedback"] = .string("unconfirmed")
            report["notice"] = .object(["text": Self.text(cleanup), "tone": .string("warning")])
        }
        if let changed = payload["changed"] as? NSNumber {
            let names: [SelectedWorkerCommand: String] = [.waterCrops: "waterCrops", .ripenCrops: "ripenCrops", .breedFish: "breedFish"]
            if let command, let name = names[command] {
                report["notice"] = .object(["text": Self.text("daveTheDiver.feature." + name + ".result", [changed.stringValue]),
                                            "tone": .string(changed.intValue > 0 ? "success" : "information")])
            }
        }
        return report
    }
}
