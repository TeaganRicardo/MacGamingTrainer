import Foundation

/// The only provisional Hades II native metric scope is the game's single
/// default Hero from a verified installation or its unique detached process. All other controls need
/// their actual native owner. Core owns drafts, sequencing and admission;
/// the shared Backend authority owns lifetime/lease/token retirement.
struct Hades2MetricOwners {
    typealias Object = [String: Any]
    typealias Lease = RuntimeTargetSession<Void, Void>.Binding
    typealias Authority = MetricPreEntryAuthority<Lease, String>
    private var authorities: [String: Authority] = [:]
    private var defaultHero: Hades2DetachedScan.MetricInstallation?

    mutating func retire() {
        defaultHero = nil
        for domain in Hades2PackWorkbench.metricDomains { authorities[domain, default: .init()].retire() }
    }

    /// A positive current native token can admit the exact existing owner, even
    /// if an individual reading is temporarily missing. Do not hand any stale
    /// reader or unsafe local cleanup result to the shared authority.
    mutating func observe(_ state: Object, scan: Hades2DetachedScan.MetricInstallation?,
                          presence: Hades2Presence, reader: Hades2SnapshotReader?,
                          candidate: Hades2Connection.Candidate?, canOfferDefaultHero: Bool) -> Object {
        let recovery = state["recovery"] as? Object
        guard state["status"] as? String != "restart_required",
              Hades2DesiredReconciler.bool(state["runtimeImageRequired"]) != true,
              Hades2DesiredReconciler.bool(state["runtimeOutcomeUnknown"]) != true, state["localCleanup"] == nil,
              state["recovery"] == nil || state["recovery"] is NSNull || recovery?["outcome"] as? String == "unconfirmed" else {
            retire(); return [:]
        }
        let current: Hades2SnapshotReader?
        if let reader, Hades2DesiredReconciler.bool(state["connected"]) == true,
           Hades2DesiredReconciler.bool(state["hasCurrentRuntimeObservations"]) != false,
           reader.allowsTimeWarp, !reader.hasConnectionError, !reader.isTainted, !reader.residentMutationUnavailable,
           reader.metricBinding != nil { current = reader }
        else { current = nil }
        // A retired reader cannot donate an earlier provisional grant, even if
        // its cached state happens to carry the same installation/owner names.
        if reader != nil && current == nil { retire(); return [:] }

        let generation = current == nil ? nil : state["catalogGeneration"] as? String
        let nativeScopes: Object = generation == nil ? [:] : state["metricOwnerScope"] as? Object ?? [:]
        func actual(_ domain: String) -> (Object, String)? {
            guard let generation, let fields = nativeScopes[domain] as? Object,
                  let token = fields["token"] as? String, token.hasPrefix(generation + ":metric:" + domain + ":") else { return nil }
            return (fields, token)
        }
        let liveOwner = current?.latest.owner ?? candidate?.owner
        let lease = current?.metricBinding ?? candidate?.metricBinding
        let executable = current?.metricExecutable ?? candidate?.metricExecutable
        var projected: Object = [:]
        func grantFields(_ grant: MetricPreEntry, fields: Object = [:]) -> Object {
            fields.merging(["grant": grant.token.uuidString, "phase": grant.phase.rawValue]) { _, supplied in supplied }
        }

        // A verified stopped installation or a fresh, uniquely observed
        // compatible detached process may originate one default-Hero grant.
        // The shared authority cannot donate a retired process/owner's scope.
        let observed = presence.lastApplication
        let status = state["status"] as? String
        let detached = Hades2DesiredReconciler.bool(state["connected"]) == false
        func matchesDetached(_ install: Hades2DetachedScan.MetricInstallation) -> Bool {
            guard detached, status == "disconnected", presence.hasApplicationObservation, let observed,
                  observed.lifetime.nativeReceiptStartToken != nil,
                  observed.bundle?.resolvingSymlinksInPath() == install.bundle,
                  Hades2DesiredReconciler.number(state["pid"]) == Double(observed.lifetime.pid),
                  scan?.executable == install.executable else { return false }
            // A previously stopped acquisition may continue to its first PID
            // before the next verified scan; an already-running acquisition
            // requires exact current scan/lifetime evidence.
            if let initial = install.lifetime, !observed.lifetime.same(initial) { return false }
            if let scanned = scan?.lifetime { return observed.lifetime.same(scanned) }
            return install.lifetime == nil && scan?.uniqueStopped == true
        }
        if current == nil && candidate == nil, detached, canOfferDefaultHero,
           presence.hasApplicationObservation, let scan {
            let stopped = status == "not_running" && observed == nil && scan.uniqueStopped && scan.lifetime == nil
            let running = defaultHero == nil && scan.lifetime != nil && matchesDetached(scan)
            if stopped || running {
                if defaultHero?.executable != scan.executable { authorities["hero", default: .init()].retire() }
                defaultHero = scan
            }
        }
        if let install = defaultHero {
            let observedLifetime = liveOwner ?? observed?.lifetime
            let sameInstallation: Bool
            if let liveOwner {
                sameInstallation = executable == install.executable && scan?.executable == install.executable &&
                    scan?.lifetime?.same(liveOwner) == true
            } else if observed != nil {
                sameInstallation = matchesDetached(install)
            } else {
                sameInstallation = presence.hasApplicationObservation && state["status"] as? String == "not_running" &&
                    scan?.uniqueStopped == true && scan?.executable == install.executable
            }
            if sameInstallation {
                let owner = actual("hero")
                let context = actual("profile")?.1
                if let grant = authorities["hero", default: .init()].observe(acquisition: install.executable.path,
                    lifetime: observedLifetime, lease: lease, owner: owner?.1, context: context) {
                    projected["hero"] = grantFields(grant, fields: owner?.0 ?? [:])
                } else { defaultHero = nil }
            } else {
                authorities["hero", default: .init()].retire()
                defaultHero = nil
            }
        }
        for domain in Hades2PackWorkbench.metricDomains where projected[domain] == nil {
            guard let current, let lease = current.metricBinding, let owner = actual(domain) else {
                authorities[domain, default: .init()].retire(); continue
            }
            if let grant = authorities[domain, default: .init()].observe(acquisition: owner.1,
                lifetime: current.latest.owner, lease: lease, owner: owner.1) {
                projected[domain] = grantFields(grant, fields: owner.0)
            }
        }
        return projected
    }
}
