import Darwin
import Foundation

/// Builds the pack's actual receipt channel into a disposable Worker. The
/// adapter deliberately exposes no real installation or process discovery.
final class SelectedWorkerAdapter: WorkerAdapter {
    init(dataDirectory: URL) throws {}
    func close() {}

    private func require(_ okay: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try okay() else {
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Lies of P receipt fixture line \(line)")
        }
    }

    private func expect(_ code: String, earlier: Bool? = nil, completed: Bool? = nil,
                        unknown: Bool? = nil, line: Int = #line, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch let failure as WorkerFailure {
            try require(failure.code == code && (earlier == nil || failure.earlierAction == earlier) &&
                        (completed == nil || failure.completedUnconfirmed == completed) &&
                        (unknown == nil || failure.outcomeUnknown == unknown), line: line)
            return
        }
        try require(false, line: line)
    }

    /// A signed synthetic executable only. The runtime compatibility
    /// check uses UUID, not stock SHA; a changed file must still not
    /// inherit an already admitted owner's identity.
    private func verifyCache(image: URL, work: URL) throws {
        let fm = FileManager.default
        let a = work.appendingPathComponent("candidate")
        let b = work.appendingPathComponent("replacement")
        let alias = work.appendingPathComponent("alias")
        let install = SteamBundleInstall(bundle: image, executable: image, manifest: image)
        let uuid = UUID(uuidString: install.sliceUUID(cpu: CPU_TYPE_ARM64)!)!
        let verifier = LiesOfPExecutableVerifier(uuid: uuid)
        try fm.copyItem(at: image, to: a)
        let first = try verifier.verify(a)
        try require(!first.cacheHit && first.identity.isCurrent(at: a))
        let repeatProof = try verifier.verify(a)
        try require(repeatProof.cacheHit && repeatProof.identity == first.identity)

        // Same bytes at a replacement inode must get a new full proof.
        try fm.copyItem(at: image, to: b)
        try require(rename(b.path, a.path) == 0)
        try require(!first.identity.isCurrent(at: a))
        let replacement = try verifier.verify(a)
        try require(!replacement.cacheHit && replacement.identity != first.identity)
        try require(try verifier.verify(a).cacheHit)
        let owner = ProcessLifetime(pid: 123, identity: "birth-A")
        try require(LiesOfPTransport.admitsFile(first.identity, for: owner, previous: first.identity, owner: owner))
        try require(!LiesOfPTransport.admitsFile(replacement.identity, for: owner, previous: first.identity, owner: owner))
        try require(!LiesOfPTransport.admitsFile(replacement.identity, for: .init(pid: 123, identity: nil),
                                                previous: first.identity, owner: owner))
        try require(LiesOfPTransport.admitsFile(replacement.identity, for: .init(pid: 123, identity: "birth-B"),
                                               previous: first.identity, owner: owner))

        // A changed file (even with exact size/mtime/UUID) cannot inherit
        // the old live owner fence. The compatibility check intentionally
        // does not compare its stock digest.
        let fd = open(a.path, O_RDWR | O_CLOEXEC)
        try require(fd >= 0)
        defer { Darwin.close(fd) }
        var old = stat()
        try require(fstat(fd, &old) == 0 && old.st_size > 0)
        var byte: UInt8 = 0
        try require(pread(fd, &byte, 1, old.st_size - 1) == 1)
        byte ^= 1
        try require(pwrite(fd, &byte, 1, old.st_size - 1) == 1)
        try require(futimens(fd, [old.st_atimespec, old.st_mtimespec]) == 0)
        var now = stat()
        try require(fstat(fd, &now) == 0 && now.st_size == old.st_size && now.st_ino == old.st_ino)
        try require(now.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec &&
                    now.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec)
        try require(!replacement.identity.isCurrent(at: a))
        let changed = try verifier.verify(a)
        try require(!changed.cacheHit && changed.identity != replacement.identity)
        try require(!LiesOfPTransport.admitsFile(changed.identity, for: owner, previous: replacement.identity, owner: owner))

        // Even returning original bytes requires a fresh identity.
        byte ^= 1
        try require(pwrite(fd, &byte, 1, old.st_size - 1) == 1)
        try require(futimens(fd, [old.st_atimespec, old.st_mtimespec]) == 0)
        let recovered = try verifier.verify(a)
        try require(!recovered.cacheHit && recovered.identity.isCurrent(at: a))
        try require(try verifier.verify(a).cacheHit)
        try expect("incompatible") {
            _ = try LiesOfPExecutableVerifier(uuid: UUID()).verify(a)
        }
        // An independent, valid re-sign of the same UUID is a compatible
        // executable. No MGT record is required for this file check; the
        // kernel's live signature check is independent.
        let differentlySigned = work.appendingPathComponent("resigned")
        try fm.copyItem(at: image, to: differentlySigned)
        let signer = Process()
        signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", "--identifier", "org.example.lop.fixture", differentlySigned.path]
        signer.standardOutput = FileHandle.nullDevice
        signer.standardError = FileHandle.nullDevice
        try signer.run()
        signer.waitUntilExit()
        try require(signer.terminationStatus == 0)
        try require(try Data(contentsOf: differentlySigned) != Data(contentsOf: image))
        let externalProof = try verifier.verify(differentlySigned)
        try require(!externalProof.cacheHit && externalProof.isCurrent(at: differentlySigned))
        try require(try LiesOfPInstallation.buildWarnings(["appid": "1", "buildid": "2"], appID: "1", build: "2").isEmpty)
        try require(LiesOfPInstallation.canPrepareSignature(.stock))
        try require(!LiesOfPInstallation.canRestoreSignature(.stock))
        try require(LiesOfPInstallation.canPrepareSignature(.repair))
        try require(LiesOfPInstallation.canRestoreSignature(.repair))
        try require(!LiesOfPInstallation.canPrepareSignature(.prepared))
        try require(LiesOfPInstallation.canRestoreSignature(.prepared))
        for state: LiesOfPPreparationState in [.missing, .conflict, .newer] {
            try require(!LiesOfPInstallation.canPrepareSignature(state))
            try require(!LiesOfPInstallation.canRestoreSignature(state))
        }
        try require(try LiesOfPInstallation.buildWarnings([:], appID: "1", build: "2").count == 1)
        try require(try LiesOfPInstallation.buildWarnings(["buildid": "2"], appID: "1", build: "2").count == 1)
        try expect("incompatible") {
            _ = try LiesOfPInstallation.buildWarnings(["appid": "9", "buildid": "2"], appID: "1", build: "2")
        }
        try expect("incompatible") {
            _ = try LiesOfPInstallation.buildWarnings(["appid": "1", "buildid": "9"], appID: "1", build: "2")
        }

        _ = try verifier.verify(a)
        // Revalidate canonical path as well as inode: a link used to name
        // the original but now points to another exact valid copy.
        try fm.createSymbolicLink(at: alias, withDestinationURL: a)
        let linked = try verifier.verify(alias)
        try require(linked.cacheHit && linked.identity == recovered.identity)
        try fm.copyItem(at: image, to: b)
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: b)
        try require(!linked.identity.isCurrent(at: alias))
        let retargeted = try verifier.verify(alias)
        try require(!retargeted.cacheHit && retargeted.identity != linked.identity)
        try expect("incompatible") { _ = try verifier.verify(work) }
        // A failed check clears the positive one-entry cache.
        try require(!(try verifier.verify(alias)).cacheHit)
    }

    private func verifyWireBounds() throws {
        func report(_ stamina: Int32, maximum: Int32 = 80, health: Int32 = 20,
                    fable: Int32 = 0, valid: UInt32 = 15,
                    speed: Float = 1, capabilities: UInt32 = 0, intent: UInt32? = nil, active: UInt32 = 0, owned: Bool = false, binding: UInt64 = 17, weapon: Bool = false, extra: String = "") throws -> LiesOfPObservation {
            let json = """
            {"binding":"\(binding)","vitals":[[\(health),100],[\(stamina),\(maximum)],[\(fable),300],[35,100]],
             "valid":\(valid),"active":\(active),"capabilities":\(capabilities),"intentCapabilities":\(intent ?? (capabilities & ~UInt32(64))),"dilation":\(speed.bitPattern),"speedOwned":\(owned),"ergoGain":0,"damageFactor":0,"defenseFactor":0,"movementFactor":0,"guardFactor":0,"attackSpeedFactor":0,"enemyAnimationFactor":0,"activeAttributes":0,"weapon":\(weapon),"durabilityOrdinaryVerified":false,"weightArmed":false,"weightPending":false\(extra)}
            """
            return try JSONDecoder().decode(LiesOfPWire.Report.self, from: Data(json.utf8))
                .observation(pid: 17, version: "fixture")
        }
        func malformed(line: Int = #line, _ body: () throws -> LiesOfPObservation) throws {
            do { _ = try body() }
            catch BackendStorageError.malformed { return }
            try require(false, line: line)
        }
        let boundary = try report(-100)
        try require(boundary.stamina?.current == -100 && boundary.stamina?.maximum == 80)
        try malformed { try report(-101) }
        try malformed { try report(Int32.min) }
        try malformed { try report(81) }
        try malformed { try report(0, maximum: 0) }
        try malformed { try report(0, health: 0) }
        try malformed { try report(0, fable: -1) }
        try malformed { try report(0, speed: .infinity) }
        try malformed { try report(0, speed: -.infinity) }
        try malformed { try report(0, speed: .nan) }
        // Native reports an unavailable optional gauge with its valid bit
        // clear; its sentinel is never surfaced as a known observation.
        let omitted = try report(Int32.min, maximum: 0, valid: 13)
        try require(omitted.stamina == nil && omitted.health != nil && omitted.fable != nil)
        try require(!boundary.freshDefaultLease && !omitted.freshDefaultLease)
        let policy = try report(12, capabilities: 15, active: 3)
        try require(policy.eventCapabilities == .nativeStatEvents && policy.activeMask == 3)
        // Opcode 3 is retired. Keep the numeric meaning of every other opcode stable.
        try require(LiesOfPWire.Operation(rawValue: 3) == nil && LiesOfPWire.Operation.ergo.rawValue == 4)
        // The metric words are the native LOP_METRIC order.
        try require(LiesOfPWire.Operation.setMetric.rawValue == 14 && LiesOfPMetric.allCases.map(\.id) ==
                    ["health", "stamina", "fable", "legion", "durability", "humanity", "humanityLevel",
                     "maxHealth", "maxStamina", "maxFable", "maxLegion", "maxDurability",
                     "level", "vitality", "vigor", "capacity", "motivity", "technique", "advance"])
        for (index, metric) in LiesOfPMetric.allCases.enumerated() {
            let packet = try LiesOfPWire.encode(.setMetric, value: 7, binding: "17", metric: metric,
                                                  weaponOwner: metric.isDurability ? "1311768467463790320" : nil)
            let words = packet.withUnsafeBytes { raw in
                (0..<22).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
            }
            try require(packet.count == 88 && words[0] == 14 && words[1] == UInt32(index) && words[3] == 7 && words[4] == 17)
            try require(words[20] == (metric.isDurability ? 0x9abcdef0 : 0) && words[21] == (metric.isDurability ? 0x12345678 : 0))
        }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: 7, binding: "17") }
        for metric in [LiesOfPMetric.durability, .maxDurability] {
            try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: 7, binding: "17", metric: metric) }
            try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: 7, binding: "17", metric: metric, weaponOwner: "0101") }
        }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: 7, binding: "17", metric: .health, weaponOwner: "101") }
        let sharpness = ",\"sharpness\":25,\"maxSharpness\":100"
        let item = ",\"weaponOwner\":\"101\""
        let observedWeapon = try report(12, weapon: true, extra: sharpness + item)
        try require(observedWeapon.weaponOwner == "101" && observedWeapon.durability == .init(current: 25, maximum: 100))
        try malformed { try report(12, weapon: true, extra: sharpness) }
        try malformed { try report(12, weapon: true, extra: sharpness + ",\"weaponOwner\":\"0\"") }
        try malformed { try report(12, extra: item) }
        // The limits come whole with the level and the attributes, or not at all.
        let ranges = ",\"levelRange\":[10,543],\"attributeRanges\":[[12,103],[10,100],[11,100],[11,100],[12,100],[14,100]]"
        let owner = ",\"level\":18,\"attributes\":[13,11,12,13,14,15]"
        let editable = try report(12, extra: owner + ranges)
        try require(editable.progression?.level == 10...543 && LiesOfPMetric.vitality.range(in: editable) == 12...103 &&
                    LiesOfPMetric.advance.range(in: editable) == 14...100 && LiesOfPMetric.advance.reading(in: editable) == 15)
        let fixed = try report(12, extra: owner)
        try require(fixed.progression == nil && LiesOfPMetric.level.range(in: fixed) == nil &&
                    LiesOfPMetric.level.issueKey(in: fixed) == "liesOfP.error.progression")
        for invalid in [ranges, owner + ",\"levelRange\":[10,543]",
                        owner + ranges.replacingOccurrences(of: "[10,543]", with: "[543,10]"),
                        owner + ranges.replacingOccurrences(of: ",[14,100]", with: ""),
                        owner + ranges.replacingOccurrences(of: "[14,100]", with: "[0,100]")] {
            try malformed { try report(12, extra: invalid) }
        }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: 7, metric: .health) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setMetric, value: -1, binding: "17", metric: .fable) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.ergo, value: 7, binding: "17", metric: .health) }
        let critical = LiesOfPEventCapabilities.criticalRate.rawValue
        for invalid in [-1, 101, Int.min, Int.max] {
            var settings = LiesOfPSettings()
            settings.criticalRate = invalid
            try expect("invalid_request") { _ = try LiesOfPWire.encode(.apply, settings: settings, binding: "17") }
        }
        for value in [-1, 0, 37, 100] {
            let state = try report(12, capabilities: critical, extra: ",\"criticalRate\":\(value)")
            try require(state.criticalRate == (value < 0 ? nil : value))
        }
        for invalid in ["-2", "101", "null"] {
            try malformed { try report(12, capabilities: critical, extra: ",\"criticalRate\":\(invalid)") }
        }
        try malformed { try report(12, capabilities: critical) }
        try malformed { try report(12, extra: ",\"criticalRate\":0") }
        try malformed { try report(12, capabilities: critical, active: critical, extra: ",\"criticalRate\":100") }
        try malformed { try report(0, valid: 0, intent: critical, binding: 0, extra: ",\"criticalRate\":-1") }
        for option in [LiesOfPEventCapabilities.dropRate100, .flight] {
            try malformed { try report(12, active: option.rawValue) }
            try malformed { try report(0, valid: 0, intent: option.rawValue, active: option.rawValue, binding: 0) }
        }
        let reinforcement = LiesOfPEventCapabilities.keepReinforcementMaterials.rawValue
        let reinforcementArmed = try report(12,capabilities:reinforcement,active:reinforcement)
        try require(reinforcementArmed.eventCapabilities == .keepReinforcementMaterials && reinforcementArmed.activeMask == reinforcement)
        try malformed { try report(12,capabilities:0,active:reinforcement) }
        try malformed { try report(0,valid:0,intent:reinforcement,active:reinforcement,binding:0) }
        let reinforcementMenu=try report(0,valid:0,intent:reinforcement,binding:0)
        try require(reinforcementMenu.intentCapabilities == .keepReinforcementMaterials && reinforcementMenu.activeMask==0)
        let grindstone=LiesOfPEventCapabilities.keepSpecialGrindstone.rawValue
        let grindstoneArmed=try report(12,capabilities:grindstone,active:grindstone)
        try require(grindstoneArmed.eventCapabilities == .keepSpecialGrindstone && grindstoneArmed.activeMask==grindstone)
        try malformed { try report(12,capabilities:reinforcement,active:grindstone) }
        try malformed { try report(0,valid:0,intent:grindstone,active:grindstone,binding:0) }
        let grindstoneMenu=try report(0,valid:0,intent:grindstone,binding:0)
        try require(grindstoneMenu.intentCapabilities == .keepSpecialGrindstone && grindstoneMenu.activeMask==0)
        let preReaction = try report(12,capabilities:32,active:32)
        try require(preReaction.eventCapabilities == .invulnerability && preReaction.activeMask == 32)
        try malformed { try report(12,capabilities:0,active:32) }
        try malformed { try report(0,valid:0,intent:32,active:32,binding:0) }
        try malformed { try report(12, capabilities: 0, active: 1) }
        try malformed { try report(12, capabilities: 15, active: 32) }
        let menu = try report(0,valid:0,intent:15,binding:0)
        try require(menu.eventCapabilities.isEmpty && menu.intentCapabilities == .nativeStatEvents && menu.policyCapabilities == .nativeStatEvents && menu.activeMask == 0 && menu.binding == nil)
        try malformed { try report(0,valid:0,capabilities:15,binding:0) }
        try malformed { try report(0,valid:0,intent:64,binding:0) }
        try malformed { try report(12,capabilities:15,intent:0) }
        try malformed { try report(0,valid:0,intent:15,active:1,binding:0) }
        let speedOwner=try report(12,speed:1.5,capabilities:79,owned:true)
        try require(speedOwner.speedOwned && speedOwner.speed==1.5 && speedOwner.eventCapabilities.contains(.gameSpeed))
        try malformed { try report(12,speed:1.5,capabilities:15,owned:true) }
        let selectedCap = LiesOfPEventCapabilities.selectedItem.rawValue
        let selectedFields = ",\"selectedRule\":18,\"selectedCount\":4,\"selectedCap\":12,\"selectedStored\":2"
        let selection = selectedFields + ",\"selectedNonce\":\"4294967301\",\"selectedSavePending\":false"
        let sampled = try report(12,capabilities:selectedCap,intent:0,extra:selection)
        try require(sampled.selectedItem == .init(rule:18,count:4,cap:12,stored:2,nonce:"4294967301",savePending:false))
        try malformed { try report(12,capabilities:0,intent:0,extra:selection) }
        try malformed { try report(12,capabilities:selectedCap,intent:selectedCap,extra:selection) }
        try malformed { try report(12,capabilities:selectedCap,intent:0,extra:selectedFields) }
        try malformed { try report(12,capabilities:selectedCap,intent:0,extra:selection.replacingOccurrences(of:"4294967301",with:"01")) }
        try malformed { try report(12,capabilities:selectedCap,intent:0,extra:selection.replacingOccurrences(of:"false",with:"true")) }
        try malformed { try report(12,capabilities:selectedCap,intent:0,extra:selection.replacingOccurrences(of:"18,",with:"19,")) } // rule19 has native stock cap3
        try malformed { try report(12,capabilities:selectedCap,intent:0,extra:selection.replacingOccurrences(of:"12,",with:"3,")) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.querySelectedItem,binding:"17",selectedNonce:"1") }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setSelectedItemCount,value:7,binding:"17",selectedNonce:"0") }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setSelectedItemCount,value:7,binding:"17",selectedNonce:"01") }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setSelectedItemCount,value:31,binding:"17",selectedNonce:"1") }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.read,selectedNonce:"1") }
        let humanCap=LiesOfPEventCapabilities.humanityIncrease.rawValue
        let wheelCap=LiesOfPEventCapabilities.wheelGrant.rawValue
        let humanFields=",\"acqHumanityPoints\":119,\"acqHumanityBand\":1,\"acqHumanityNonce\":\"8589934597\",\"acqHumanitySavePending\":false"
        let wheelFields=",\"wheelCount\":4,\"wheelCap\":12,\"wheelStored\":2,\"wheelNonce\":\"8589934597\",\"wheelSavePending\":false"
        try require(try report(12,capabilities:humanCap,intent:0,extra:humanFields).humanityCapture ==
                    .init(points:119,band:1,nonce:"8589934597",savePending:false))
        try require(try report(12,capabilities:wheelCap,intent:0,extra:wheelFields).wheelCapture ==
                    .init(count:4,cap:12,stored:2,nonce:"8589934597",savePending:false))
        try malformed { try report(12,capabilities:humanCap|wheelCap,intent:0,extra:humanFields+wheelFields) }
        try malformed { try report(12,capabilities:humanCap|selectedCap,intent:0,extra:humanFields+selection) }
        try malformed { try report(12,capabilities:humanCap,intent:0,extra:humanFields.replacingOccurrences(of:"119,",with:"120,")) }
        try malformed { try report(12,capabilities:humanCap,intent:0,extra:humanFields.replacingOccurrences(of:"119,",with:"1801,")) }
        try malformed { try report(12,capabilities:humanCap,intent:humanCap,extra:humanFields) }
        try malformed { try report(12,capabilities:wheelCap,intent:0,extra:wheelFields.replacingOccurrences(of:"12,",with:"3,")) }
        try malformed { try report(12,capabilities:wheelCap,intent:0,extra:wheelFields.replacingOccurrences(of:"\"wheelStored\":2,",with:"\"wheelStored\":-1,")) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.queryHumanity,binding:"17",confirmed:true) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.increaseHumanity,value:1,binding:"17",acquisitionNonce:"8589934597") }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.increaseHumanity,value:1801,binding:"17",acquisitionNonce:"1",confirmed:true) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.grantWheel,value:31,binding:"17",acquisitionNonce:"1",confirmed:true) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.grantWheel,value:1,binding:"17",selectedNonce:"1",acquisitionNonce:"1",confirmed:true) }
        try expect("invalid_request") { _ = try LiesOfPWire.encode(.setSelectedItemCount,value:1,binding:"17",selectedNonce:"1",confirmed:true) }
    }

    /// Use the exact production admission and shared-session adapter with
    /// mocked release responses, never the actual Direct child or a game.
    private func verifyBootstrapAdmission(journal: RuntimeRecoveryJournal, owner: ProcessLifetime) throws {
        let target = BackendTarget(lifetime: owner, executable: TrainerTargetExecutable("/tmp/fixture.app/Contents/MacOS/mock"))
        var checks = 0
        func checkEligible() -> Bool { checks += 1; return true }
        let ready = MailboxReply(status: 0, value: UInt32(owner.pid), number: 0, ready: true,
                                 tainted: false, diagnostic: "")
        let waiting = MailboxReply(status: 0, value: UInt32(owner.pid), number: 0, ready: false,
                                   tainted: false, diagnostic: "")
        var retained = ready
        retained.receiptPending = true
        try require(LiesOfPTransport.listenerAdmission(ready, seen: false, eligible: checkEligible) == .ready)
        try require(LiesOfPTransport.listenerAdmission(waiting, seen: false, eligible: checkEligible) == .waiting)
        try require(LiesOfPTransport.listenerAdmission(waiting, seen: true, eligible: checkEligible) == .waiting)
        try require(LiesOfPTransport.listenerAdmission(retained, seen: false, eligible: checkEligible) == .restart)
        try require(LiesOfPTransport.listenerAdmission(nil, seen: true, eligible: checkEligible) == .restart)
        try require(checks == 0)
        try require(LiesOfPTransport.listenerAdmission(nil, seen: false, eligible: checkEligible) == .cold)
        try require(checks == 1)
        try require(LiesOfPTransport.listenerAdmission(nil, seen: false, eligible: { false }) == .signatureRequired)

        var dispatched = 0
        let releasedState: [String: Any] = ["pid": NSNull(), "pendingResumePid": NSNull(),
                                            "tainted": false, "cleanupPending": false]
        func invoke(_ result: String, current: () -> ProcessLifetime? = { owner }) throws -> MailboxBootstrapResult {
            try LiesOfPTransport.bootstrap(journal: journal, target: target, socketPath: "/tmp/unused-fixture.sock",
                deadline: ContinuousClock.now + .seconds(3), current: current, dispatch: { request in
                    dispatched += 1
                    // The reservation must predate dispatch, and remain
                    // owned by exactly this lifetime and request.
                    let saved = try journal.read()
                    try require(saved?.lifetime.same(owner) == true)
                    try require(saved?.requests.count == 1)
                    try require(saved?.requests.first?.method == "transport.bootstrap_mailbox")
                    try require(saved?.requests.first?.id.isEmpty == false && saved?.requests.first?.outcome == .unknown)
                    try require(request.lifetime.same(owner) && UUID(uuidString: request.id) != nil)
                    switch result {
                    case "released": return ["id": request.id, "state": releasedState, "result": true]
                    case "notReady": return ["id": request.id, "state": releasedState,
                                             "error": ["code": "runtime_not_ready"]]
                    default: return ["id": request.id, "result": true] // no release proof
                    }
                })
        }
        try require(try invoke("released") == .released)
        try require(try journal.read() == nil)
        try require(try invoke("notReady") == .refused("runtime_not_ready"))
        try require(try journal.read() == nil)
        let replacement = ProcessLifetime(pid: owner.pid, identity: "birth-replacement")
        try require(try invoke("released", current: { replacement }) == .notSent)
        try require(dispatched == 2 && (try journal.read()) == nil)
        try require(try invoke("unknown") == .unknown)
        let pending = try journal.read()
        try require(pending?.lifetime.same(owner) == true && pending?.requests.count == 1)
        do {
            _ = try invoke("released")
            try require(false)
        } catch RecoveryFailure.unknown {}
        try require(dispatched == 3 && (try journal.read())?.requests.first?.id == pending?.requests.first?.id)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        let params = request.moduleParameters()
        let pid = params["pid"] as! pid_t
        let mode = params["mode"] as! String
        if mode == "verify-cache-and-wire" {
            try verifyCache(image: URL(fileURLWithPath: params["image"] as! String),
                            work: URL(fileURLWithPath: params["journal"] as! String).deletingLastPathComponent())
            try verifyWireBounds()
            return WorkerReply(["cache": true, "wire": true]).wireResponse
        }
        let owner = ProcessLifetime(pid: pid, identity: params["birth"] as? String)
        let journal = RuntimeRecoveryJournal(path: URL(fileURLWithPath: params["journal"] as! String),
                                            codec: JournalFormat.availableReceipts(version: 2, previous: .receipts(version: 1)))
        if mode == "bootstrap-admission" {
            try verifyBootstrapAdmission(journal: journal, owner: owner)
            return WorkerReply(["admission": true, "reservation": true]).wireResponse
        }
        let current = { kill(pid, 0) == 0 }

        func clear() throws -> Bool { try journal.read()?.requests.isEmpty ?? true }
        func unknown() throws {
            let saved = try journal.read()
            try require(saved?.lifetime.same(owner) == true)
            try require(saved?.requests.count == 1 && saved?.requests.first?.outcome == .unknown)
            let apply = mode == "options-same-lifetime"
            try require(saved?.requests.first?.requestID == (apply ? "options-both" : "write-1"))
            try require(saved?.requests.first?.method == (apply ? "apply" : "ergo"))
        }
        if mode == "confirmed-same-lifetime" {
            let before = try Data(contentsOf: journal.path)
            try expect("restart_required", earlier: false, completed: false, unknown: false) {
                do { try journal.prepare(owner) }
                catch let failure as RecoveryFailure {
                    throw LiesOfPTransport.recoveryFailure(failure, journal: journal, owner: owner)
                }
            }
            try require(try journal.read()?.requests.first?.outcome == .confirmed &&
                        journal.unresolvedRequestID(for: owner) == nil && Data(contentsOf: journal.path) == before)
            return WorkerReply(["denied": true]).wireResponse
        }
        if mode == "completed-same-lifetime" {
            let before = try Data(contentsOf: journal.path)
            let rows = try journal.unconfirmed(in: owner)
            try require(rows.count == 1)
            try journal.prepare(owner)
            try journal.requireClear(owner)
            try require(try journal.unresolvedRequestID(for: owner) == nil && Data(contentsOf: journal.path) == before)
            return WorkerReply(["allowed": true]).wireResponse
        }
        if mode == "same-lifetime" || mode == "options-same-lifetime" {
            try unknown()
            do {
                try journal.prepare(owner)
                try require(false)
            } catch RecoveryFailure.unknown {}
            try unknown()
            return WorkerReply(["denied": true]).wireResponse
        }
        if mode == "unverified" {
            // A missing start token cannot displace the unresolved row.
            let previous = try journal.read()
            do {
                try journal.prepare(owner)
                try require(false)
            } catch RecoveryFailure.lifetime {}
            try require(try journal.read()?.lifetime == previous?.lifetime)
            try require(try journal.read()?.requests.first?.requestID == "write-1")
            return WorkerReply(["denied": true]).wireResponse
        }
        if mode == "pid-reuse" {
            let previous = try journal.read()
            try require(previous?.lifetime.pid == owner.pid && owner.replaces(previous!.lifetime))
            try journal.prepare(owner)
            try require(try clear())
            // A synthetic new start token does not grant a lease on the old
            // actual process. No rendezvous is attempted here.
            return WorkerReply(["retired": true]).wireResponse
        }

        try journal.prepare(owner)
        try require(try clear())
        let endpoint = try MailboxEndpoint(tag: "lopqa", pid: pid,
            game: UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF01")!,
            helperFile: URL(fileURLWithPath: params["helper"] as! String), cpu: CPU_TYPE_ARM64,
            isCurrent: current)
        let lifecycle = WorkerMailboxLifecycle()
        let (mailbox, listener) = try lifecycle.installLiesOfPLease(for: pid, current: endpoint.isCurrent) { listener in
            (try CommandMailbox(endpoint, wakeConsumer: true, onWakeEvent: listener), listener)
        }
        let channel = LiesOfPReceiptChannel(lifetime: owner, mailbox: mailbox, journal: journal,
                                           version: "fixture", lifecycle: lifecycle)
        defer { try? channel.close() }

        func read() throws -> LiesOfPObservation { try channel.exchange(.read, current: current) }
        func unconfirmedRow(_ id: String) throws {
            let rows = try journal.unconfirmed(in: owner)
            try require(rows.count == 1 && rows.first?.requestID == id)
            try require(try journal.unresolvedRequestID(for: owner) == nil)
            try require(channel.isUsable && channel.awaitingObservation)
            let waiting = try channel.passive(for: owner, current: current)
            try require(waiting?.awaitingObservation == true && waiting?.binding == nil)
        }
        let first = try read()
        if mode == "confirmed-ack-failure" {
            // The real peer has evaluated and returned the requested value.
            // Fail the actual CommandMailbox ACK only once the durable
            // confirmation is visible at the final owner check.
            var injected = false
            try expect("restart_required", earlier: false, completed: false, unknown: false) {
                _ = try channel.exchange(.ergo, value: 101, binding: "17", requestID: "write-1", current: {
                    if !injected, try journal.read()?.requests.first?.outcome == .confirmed {
                        injected = true
                        mailbox.poison()
                    }
                    return current()
                })
            }
            let saved = try journal.read()!
            let row = saved.requests.first!
            try require(injected && saved.lifetime.same(owner) && saved.requests.count == 1 &&
                        row.requestID == "write-1" && row.method == "ergo" && row.outcome == .confirmed &&
                        BackendFiles.integer(row.receipt?["ackSequence"]) == 2 && row.receipt?["binding"] as? String == "17")
            let before = try Data(contentsOf: journal.path)
            try require(!channel.isUsable && (try channel.passive(for: owner, current: current)) == nil)
            try expect("restart_required", earlier: false, completed: false, unknown: false) { _ = try read() }
            try expect("restart_required", earlier: false, completed: false, unknown: false) {
                _ = try channel.exchange(.ergo, value: 102, binding: "17", requestID: "not-replayed", current: current)
            }
            try require(try journal.unresolvedRequestID(for: owner) == nil && Data(contentsOf: journal.path) == before)
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if mode == "lifecycle-inflight" {
            // The native command has a definitive receipt; deliver a newer
            // lifecycle event between native execution and its final owner
            // check/ACK. No arbitrary delay is needed to order the race.
            var ownerChecks = 0, provedBeforeACK = false
            let receipt = try channel.exchange(.ergo, value: 100, binding: "17", requestID: "write-1", current: {
                ownerChecks += 1
                if ownerChecks == 2 { listener(3) }
                // Admission is first, business proof is second, and the
                // current-owner guard inside the physical ACK is third.
                if ownerChecks == 3 {
                    let row = try journal.read()?.requests.first
                    try require(row?.outcome == .confirmed && row?.requestID == "write-1" &&
                                row?.receipt?["binding"] as? String == "17" &&
                                (row?.receipt?["ackSequence"] as? Int ?? 0) > 0)
                    provedBeforeACK = true
                }
                return current()
            })
            try require(provedBeforeACK && receipt.ergo == 100 && receipt.binding == "17" && receipt.retiredByLifecycle)
            let projected = receipt.currentProjection
            try require(projected.awaitingObservation && projected.binding == nil && projected.ergo == nil)
            try require(try channel.passive(for: owner, current: current)?.awaitingObservation == true && clear())
            let fresh = try read()
            try require(fresh.ergo == 100 && !fresh.retiredByLifecycle && !channel.awaitingObservation)
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if mode == "lifecycle-cache" {
            try require(first.binding == "17" && first.ergo == 90)
            listener(3)
            let retired = try channel.passive(for: owner, current: current)
            try require(retired?.awaitingObservation == true && retired?.binding == nil && retired?.ergo == nil)
            try expect("runtime_not_ready") {
                _ = try channel.exchange(.ergo, value: 100, binding: "17", requestID: "old-scene", current: current)
            }
            let replacement = lifecycle.installLiesOfPLease(for: pid, current: endpoint.isCurrent) { $0 }
            _ = try read()
            listener(3) // retired socket cannot invalidate the replacement
            try require(try channel.passive(for: owner, current: current)?.binding == "17")
            replacement(2)
            try require(try channel.passive(for: owner, current: current)?.awaitingObservation == true)
            let fresh = try read()
            try require(fresh.binding == "17" && !channel.awaitingObservation && clear())
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if ["loading-write", "loading-read", "read-lost", "read-malformed"].contains(mode) {
            let write = mode == "loading-write"
            let stalled = write || mode == "loading-read"
            let code = stalled ? "runtime_not_ready" : "observation_unavailable"
            try expect(code) {
                if write {
                    _ = try channel.exchange(.ergo, value: 101, binding: "17", requestID: "write-1",
                                             timeout: 0.25, current: current)
                } else {
                    _ = try channel.exchange(.read, timeout: 0.25, current: current)
                }
            }
            try require(try clear())
            if mode == "read-lost" {
                try require(!channel.isUsable && (try channel.passive(for: owner, current: current)) == nil)
                return WorkerReply(["observationUnavailable": true, "routeUsable": false]).wireResponse
            }
            try require(channel.isUsable && channel.awaitingObservation)
            let waiting = try channel.passive(for: owner, current: current)
            try require(waiting?.awaitingObservation == true && waiting?.binding == nil && waiting?.ergo == nil)
            // Neither a rejected old binding nor a stale cached value may
            // become a replay when the native game thread starts again.
            try expect("runtime_not_ready") {
                _ = try channel.exchange(.ergo, value: 102, binding: "17", requestID: "blocked-while-loading", current: current)
            }
            let fresh = try read()
            try require(fresh.ergo == first.ergo && fresh.binding == first.binding && !channel.awaitingObservation)
            let changed = try channel.exchange(.ergo, value: 111, binding: "17", requestID: "new-after-reading", current: current)
            try require(changed.ergo == 111 && clear())
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if mode.hasPrefix("options-") {
            let features: LiesOfPEventCapabilities = [.dropRate100, .flight, .criticalRate]
            let drop = LiesOfPEventCapabilities.dropRate100.rawValue
            let flight = LiesOfPEventCapabilities.flight.rawValue
            let menu = mode == "options-menu"
            try require(first.policyCapabilities.contains(features) && first.activeMask == 0 && first.criticalRate == nil)
            try require(menu ? first.eventCapabilities.isEmpty && first.binding == nil : first.binding == "17")
            var desired = LiesOfPSettings()
            desired.dropRate100 = true
            desired.flight = true
            desired.criticalRate = 100
            func write() throws -> LiesOfPObservation {
                try channel.exchange(.apply, settings: desired, requestID: "options-both",
                                     timeout: mode == "options-lost" ? 0.25 : 2, current: current)
            }
            if mode == "options-not-ready" {
                try expect("not_ready", earlier: false) { _ = try write() }
                try require(try clear() && channel.isUsable)
                let again = try read()
                try require(again.activeMask == 0 && again.criticalRate == nil && again.health == first.health &&
                            again.stamina == first.stamina && again.fable == first.fable && again.legion == first.legion)
                return WorkerReply(["notReady": true]).wireResponse
            }
            if !["options-confirmed", "options-retired", "options-menu", "options-close"].contains(mode) {
                if mode != "options-lost" {
                    // Authenticated terminal business mismatch is not a
                    // reason to poison the next read or the entire process.
                    try expect("outcome_unknown", earlier: false, completed: true) { _ = try write() }
                    try unconfirmedRow("options-both")
                    let saved = try Data(contentsOf: journal.path)
                    try expect("runtime_not_ready") { _ = try write() }
                    try require(try Data(contentsOf: journal.path) == saved)
                    if mode == "options-wrong-rate" {
                        let current = try read()
                        try require(current.criticalRate == 99 && !channel.awaitingObservation && channel.isUsable)
                    }
                    return WorkerReply(["unconfirmed": true]).wireResponse
                }
                // The claimed command really lost its terminal receipt.
                try expect("outcome_unknown", earlier: false, completed: false) { _ = try write() }
                let pending = try journal.read()
                try require(pending?.lifetime.same(owner) == true && pending?.requests.count == 1 &&
                            pending?.requests.first?.requestID == "options-both" &&
                            pending?.requests.first?.method == "apply" && pending?.requests.first?.outcome == .unknown)
                try require(!channel.isUsable && (try channel.passive(for: owner, current: current)) == nil)
                let saved = try Data(contentsOf: journal.path)
                try expect("outcome_unknown", earlier: true) { _ = try write() }
                try expect("outcome_unknown", earlier: true) {
                    _ = try channel.exchange(.disableAll, requestID: "blocked", current: current)
                }
                try require(try Data(contentsOf: journal.path) == saved)
                return WorkerReply(["unknown": true]).wireResponse
            }
            let applied = try write()
            try require(applied.activeMask == (menu ? 0 : drop | flight) && applied.criticalRate == (menu ? nil : 100))
            try require(applied.binding == first.binding && applied.policyCapabilities.contains(features) && clear())
            let cached = try channel.passive(for: owner, current: current)
            try require(cached?.activeMask == applied.activeMask && cached?.criticalRate == applied.criticalRate)
            if mode == "options-close" {
                try channel.close()
                try require(!channel.isUsable && (try channel.passive(for: owner, current: current)) == nil)
                try expect("target_changed") { _ = try write() }
                try require(try clear())
                return WorkerReply(["confirmed": true]).wireResponse
            }
            let ready = try read()
            if mode == "options-retired" {
                try require(ready.criticalRate == nil && ready.activeMask == 0 && ready.binding == "17")
                try require(ready.policyCapabilities.intersection(features).isEmpty && ready.intentCapabilities.intersection(features).isEmpty)
                try require(desired.nativeProjection(ready.policyCapabilities) == LiesOfPSettings() && clear())
                return WorkerReply(["confirmed": true]).wireResponse
            }
            try require(ready.binding == "17" && ready.criticalRate == 100 && ready.activeMask == (drop | flight))
            try require(ready.eventCapabilities.contains(features) && ready.health?.current == 20 && ready.ergo == 90 && clear())
            if menu { return WorkerReply(["confirmed": true]).wireResponse }

            // 0% is an explicit setting even without a toggle. It still requires
            // the bound character. A later reset must not suppress native crits.
            desired = LiesOfPSettings()
            desired.criticalRate = 0
            let zero = try channel.exchange(.apply, settings: desired, requestID: "options-zero", current: current)
            try require(zero.criticalRate == 0 && zero.activeMask == 0 && clear())
            desired.criticalRate = nil
            desired.flight = true
            let native = try channel.exchange(.apply, settings: desired, requestID: "options-native", current: current)
            try require(native.criticalRate == nil && native.activeMask == flight && clear())
            desired.criticalRate = 37
            desired.flight = false
            desired.dropRate100 = true
            let onlyDrop = try channel.exchange(.apply, settings: desired, requestID: "options-drop", current: current)
            try require(onlyDrop.criticalRate == 37 && onlyDrop.activeMask == drop && clear())
            let off = try channel.exchange(.disableAll, requestID: "options-off", current: current)
            try require(off.criticalRate == nil && off.activeMask == 0 && off.eventCapabilities.contains(features) && clear())
            let confirmed = try read()
            try require(confirmed.criticalRate == nil && confirmed.activeMask == 0 && clear())
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if mode == "event-menu" {
            try require(first.binding == nil && first.activeMask == 0 && first.eventCapabilities.isEmpty && first.intentCapabilities == [.nativeStatEvents,.ergoGain] && first.ergoGainFactor == nil)
            var desired=LiesOfPSettings();desired.health=true;desired.stamina=true;desired.ergoGain=2.5
            let accepted=try channel.exchange(.apply,settings:desired,requestID:"menu-1",current:current)
            try require(accepted.binding == nil && accepted.activeMask==0 && accepted.ergoGainFactor == nil && clear())
            let ready=try read()
            try require(ready.binding=="17" && ready.activeMask==3 && ready.health?.current==20 && ready.ergoGainFactor==2.5 && !ready.speedOwned && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        try require(first.binding == "17" && first.ergo == 90 && first.stamina?.current == -2 && !first.freshDefaultLease)
        let passive = try channel.passive(for: owner, current: current)
        try require(passive?.ergo == 90 && passive?.freshDefaultLease == false)
        if mode.hasPrefix("event-durability-owner") {
            let metric: LiesOfPMetric = mode.contains("-maximum") ? .maxDurability : .durability
            try require(first.weaponOwner == "101" && passive?.weaponOwner == "101")
            // A differently bound Worker request is refused before a packet is sent.
            try expect("stale_action") {
                _ = try channel.exchange(.setMetric, value: 90, binding: "17", metric: metric,
                                         weaponOwner: "102", requestID: "stale-item", current: current)
            }
            let set = { try channel.exchange(.setMetric, value: 90, binding: "17", metric: metric,
                                             weaponOwner: "101", requestID: "metric-1", current: current) }
            if !mode.hasSuffix("-wrong") {
                let after = try set()
                try require(after.weaponOwner == "101" && metric.reading(in: after) == 90 && clear())
                return WorkerReply(["confirmed": true]).wireResponse
            }
            // A terminal success for B with precisely the requested number is not A's receipt.
            try expect("outcome_unknown", completed: true) { _ = try set() }
            try unconfirmedRow("metric-1")
            return WorkerReply(["unconfirmed": true]).wireResponse
        }
        if mode.hasPrefix("event-metric") {
            let set = { try channel.exchange(.setMetric, value: 90, binding: "17", metric: .legion, requestID: "metric-1", current: current) }
            if mode.hasPrefix("event-metric-maximum") {
                // Only the exact requested maximum confirms a successful edit.
                let cap = { try channel.exchange(.setMetric, value: 90, binding: "17", metric: .maxLegion, requestID: "metric-1", current: current) }
                if mode == "event-metric-maximum" {
                    let after = try cap()
                    try require(after.legion == .init(current: 35, maximum: 90) && clear())
                    return WorkerReply(["confirmed": true]).wireResponse
                }
                if mode == "event-metric-maximum-skipped" {
                    try expect("invalid_value") { _ = try cap() }
                    let after = try read()
                    try require(after.legion == .init(current: 35, maximum: 100) && clear())
                    return WorkerReply(["refused": true]).wireResponse
                }
                try expect("outcome_unknown", completed: true) { _ = try cap() }
                try unconfirmedRow("metric-1")
                return WorkerReply(["unconfirmed": true]).wireResponse
            }
            if mode == "event-metric" {
                let after = try set()
                try require(after.legion == .init(current: 90, maximum: 100) && after.health?.current == 20 && clear())
                return WorkerReply(["confirmed": true]).wireResponse
            }
            try expect("outcome_unknown", completed: true) { _ = try set() }
            try unconfirmedRow("metric-1")
            return WorkerReply(["unconfirmed": true]).wireResponse
        }
        if mode.hasPrefix("event-acq-") {
            let human=mode.hasPrefix("event-acq-humanity"), nonce="8589934597"
            let capability:LiesOfPEventCapabilities=human ? .humanityIncrease : .wheelGrant
            let queryOp:LiesOfPWire.Operation=human ? .queryHumanity : .queryWheel
            let setOp:LiesOfPWire.Operation=human ? .increaseHumanity : .grantWheel
            let amount=human ? 1 : 3
            try require(first.eventCapabilities.contains(capability) && !first.intentCapabilities.contains(capability) &&
                        first.humanityCapture==nil && first.wheelCapture==nil && clear())
            let query={ try channel.exchange(queryOp,binding:"17",requestID:"acq-read",current:current) }
            let set={ try channel.exchange(setOp,value:amount,binding:"17",acquisitionNonce:nonce,confirmed:true,requestID:"acq-write",current:current) }
            if mode=="event-acq-humanity-conflict" {
                try expect("observation_unavailable", completed: false) { _ = try query() }
                try require(try clear() && channel.isUsable && channel.awaitingObservation)
                _ = try read()
                try require(try clear() && channel.isUsable && !channel.awaitingObservation)
                return WorkerReply(["observationUnavailable":true]).wireResponse
            }
            let captured=try query()
            if human {
                try require(captured.humanityCapture == .init(points:119,band:1,nonce:nonce,savePending:false) && captured.wheelCapture==nil)
            } else {
                try require(captured.wheelCapture == .init(count:4,cap:12,stored:2,nonce:nonce,savePending:false) && captured.humanityCapture==nil)
            }
            try require(try clear())
            try expect("stale_action") { _=try channel.exchange(setOp,value:amount,binding:"17",acquisitionNonce:nonce,confirmed:false,requestID:"not-confirmed",current:current) }
            try require(try clear())
            if mode=="event-acq-wheel-stale" {
                try expect("stale_action") { _=try set() }
                try require(try clear())
                let after=try read()
                try require(after.wheelCapture==nil && channel.isUsable)
                try expect("stale_action") { _=try set() }
                return WorkerReply(["stale":true]).wireResponse
            }
            if mode != "event-acq-humanity" && mode != "event-acq-wheel" {
                try expect("outcome_unknown", completed: true) { _=try set() }
                let saved=try journal.read()
                try require(saved?.requests.count==1 && saved?.requests.first?.requestID=="acq-write" &&
                            saved?.requests.first?.method==String(describing:setOp) && saved?.requests.first?.outcome == .unconfirmed && channel.isUsable && channel.awaitingObservation)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let after=try set()
            if human {
                try require(after.humanityCapture == .init(points:120,band:2,nonce:nil,savePending:true)
                            && after.humanity==120 && after.humanityLevel==2 && after.wheelCapture==nil)
            } else {
                try require(after.wheelCapture == .init(count:7,cap:12,stored:2,nonce:nil,savePending:true) && after.humanityCapture==nil)
            }
            try require(after.health?.current==20 && after.ergo==90 && clear())
            try expect("stale_action") { _=try set() }
            let status=try read()
            try require(status.humanityCapture==nil && status.wheelCapture==nil && clear())
            let next=try query()
            if human {
                try require(next.humanityCapture == .init(points:120,band:2,nonce:"8589934598",savePending:false))
            } else {
                try require(next.wheelCapture == .init(count:7,cap:12,stored:2,nonce:"8589934598",savePending:false))
            }
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-selected") {
            try require(first.eventCapabilities.contains(.selectedItem) && !first.intentCapabilities.contains(.selectedItem)
                        && first.selectedItem == nil && clear())
            let query = { try channel.exchange(.querySelectedItem,binding:"17",requestID:"selected-read",current:current) }
            let nonce="4294967301"
            let set = { try channel.exchange(.setSelectedItemCount,value:7,binding:"17",selectedNonce:nonce,requestID:"selected-write",current:current) }
            if mode == "event-selected-query-malformed" {
                try expect("observation_unavailable", completed: false) { _ = try query() }
                try require(try clear() && channel.isUsable && channel.awaitingObservation)
                _ = try read()
                try require(try clear() && channel.isUsable && !channel.awaitingObservation)
                return WorkerReply(["observationUnavailable":true]).wireResponse
            }
            let captured=try query()
            try require(captured.selectedItem == .init(rule:18,count:4,cap:12,stored:2,nonce:nonce,savePending:false) && clear())
            try require(try channel.passive(for:owner,current:current)?.selectedItem == captured.selectedItem)
            if mode == "event-selected-stale" {
                try expect("stale_action") { _ = try set() }
                try require(try clear())
                let after=try read()
                try require(after.selectedItem == nil && channel.isUsable)
                try expect("stale_action") { _ = try set() }
                return WorkerReply(["stale":true]).wireResponse
            }
            if mode != "event-selected" {
                try expect("outcome_unknown", completed: true) { _ = try set() }
                let saved=try journal.read()
                try require(saved?.requests.count==1 && saved?.requests.first?.requestID=="selected-write" &&
                            saved?.requests.first?.method=="setSelectedItemCount" && saved?.requests.first?.outcome == .unconfirmed && channel.isUsable && channel.awaitingObservation)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let after=try set()
            try require(after.selectedItem == .init(rule:18,count:7,cap:12,stored:2,nonce:nil,savePending:true) &&
                        after.health?.current==20 && after.ergo==90 && clear())
            try expect("stale_action") { _ = try set() }
            try require(try read().selectedItem == nil && clear())
            let next=try query()
            try require(next.selectedItem == .init(rule:18,count:7,cap:12,stored:2,nonce:"4294967302",savePending:false) && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-reinforcement") {
            let bit=LiesOfPEventCapabilities.keepReinforcementMaterials.rawValue
            try require(first.eventCapabilities.contains(.keepReinforcementMaterials) && first.activeMask==0)
            var desired=LiesOfPSettings();desired.keepReinforcementMaterials=true
            let apply={try channel.exchange(.apply,settings:desired,requestID:"reinforcement-1",current:current)}
            if mode=="event-reinforcement-malformed" {
                try expect("outcome_unknown", completed: true) { _=try apply() }
                let saved=try journal.read()
                try require(saved?.requests.count==1 && saved?.requests.first?.requestID=="reinforcement-1" &&
                            saved?.requests.first?.outcome == .unconfirmed && channel.isUsable && channel.awaitingObservation)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let armed=try apply()
            try require(armed.activeMask==bit && armed.health?.current==20 && armed.ergo==90 && clear())
            let observed=try read()
            try require(observed.activeMask==bit && observed.ergo==90)
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.ergo==90 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-grindstone") {
            let bit=LiesOfPEventCapabilities.keepSpecialGrindstone.rawValue
            let reinforcement=LiesOfPEventCapabilities.keepReinforcementMaterials.rawValue
            try require(first.eventCapabilities.contains([.keepSpecialGrindstone,.keepReinforcementMaterials]) && first.activeMask==0)
            var desired=LiesOfPSettings();desired.keepSpecialGrindstone=true
            let apply={try channel.exchange(.apply,settings:desired,requestID:"grindstone-1",current:current)}
            if mode=="event-grindstone-malformed" {
                try expect("outcome_unknown", completed: true) { _=try apply() }
                let saved=try journal.read()
                try require(saved?.requests.count==1 && saved?.requests.first?.requestID=="grindstone-1" &&
                            saved?.requests.first?.outcome == .unconfirmed && channel.isUsable && channel.awaitingObservation)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let armed=try apply()
            try require(armed.activeMask==bit && armed.health?.current==20 && armed.ergo==90 && clear())
            desired.keepReinforcementMaterials=true
            let both=try channel.exchange(.apply,settings:desired,requestID:"grindstone-both",current:current)
            try require(both.activeMask==(bit|reinforcement) && both.ergo==90 && clear())
            desired.keepSpecialGrindstone=false
            let other=try channel.exchange(.apply,settings:desired,requestID:"grindstone-other",current:current)
            try require(other.activeMask==reinforcement && other.ergo==90 && clear())
            let observed=try read()
            try require(observed.activeMask==reinforcement && observed.ergo==90)
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.ergo==90 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode == "event-invul" {
            try require(first.eventCapabilities.rawValue & 33 == 33 && first.activeMask == 0 && first.health?.current == 20)
            var desired=LiesOfPSettings();desired.invulnerability=true
            let armed=try channel.exchange(.apply,settings:desired,requestID:"invul-only",current:current)
            try require(armed.activeMask==32 && armed.health?.current==20 && clear())
            desired.health=true
            let both=try channel.exchange(.apply,settings:desired,requestID:"invul-both",current:current)
            try require(both.activeMask==33 && both.health?.current==20 && clear())
            desired.invulnerability=false
            let debit=try channel.exchange(.apply,settings:desired,requestID:"health-only",current:current)
            try require(debit.activeMask==1 && debit.health?.current==20 && clear())
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.health?.current==20 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-p2") {
            try require(first.eventCapabilities.contains([.preventEnvironmentalBuildup,.holdConsumableBuffs,.ordinaryStagger,.enemyAnimation]) && first.activeMask==0 && first.enemyAnimationFactor==1)
            var desired=LiesOfPSettings();desired.preventEnvironmentalBuildup=true;desired.holdConsumableBuffs=true;desired.ordinaryStagger=true;desired.enemyAnimationFactor=0.5
            let apply={try channel.exchange(.apply,settings:desired,requestID:"p2-1",current:current)}
            if mode=="event-p2-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try apply()}
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="p2-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let armed=try apply();try require(armed.activeMask==14680064 && armed.enemyAnimationFactor==0.5 && clear())
            let actual=try read();try require(actual.activeMask==14680064 && actual.enemyAnimationFactor==0.5)
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.enemyAnimationFactor==1 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-ordinary") {
            try require(first.eventCapabilities.contains([.oneHitOrdinary,.lightDash,.durability]) && first.activeMask==0 && first.durabilityOrdinaryVerified && first.lightDashObserved==false)
            var desired=LiesOfPSettings();desired.oneHitOrdinary=true;desired.lightDash=true;desired.durability=true
            let apply={try channel.exchange(.apply,settings:desired,requestID:"ordinary-1",current:current)}
            if mode=="event-ordinary-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try apply()}
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="ordinary-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let armed=try apply();try require(armed.activeMask==1572880 && armed.durabilityOrdinaryVerified && armed.lightDashObserved==false && clear())
            let actual=try read();try require(actual.activeMask==1572880 && actual.lightDashObserved==true)
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.lightDashObserved==false && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-sight-death") {
            try require(first.eventCapabilities.contains([.visualConcealment,.retainDeathErgo]) && first.activeMask==0)
            var desired=LiesOfPSettings();desired.visualConcealment=true;desired.retainDeathErgo=true
            let apply={try channel.exchange(.apply,settings:desired,requestID:"vd-1",current:current)}
            if mode=="event-sight-death-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try apply()}
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="vd-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let armed=try apply();try require(armed.activeMask==393216 && clear())
            try require(try read().activeMask==393216)
            let off=try channel.exchange(.disableAll,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-weight") {
            try require(first.eventCapabilities.contains(.weightPenalty) && !first.weightArmed && first.weightActive==false && !first.weightPending)
            let enable={try channel.exchange(.weight,value:1,binding:"17",requestID:"weight-on",current:current)}
            if mode=="event-weight-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try enable()}
                try require(channel.isUsable && channel.awaitingObservation && channel.weightMayBeOwned && (try journal.read())?.requests.first?.requestID=="weight-on" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let on=try enable();try require(on.weightArmed && on.weightActive==true && !on.weightPending && channel.weightMayBeOwned && clear())
            if mode=="event-weight-malformed-off" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try channel.exchange(.weight,value:0,binding:"17",requestID:"weight-off",current:current)}
                try require(channel.isUsable && channel.awaitingObservation && channel.weightMayBeOwned && (try journal.read())?.requests.first?.requestID=="weight-off" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let pending=try channel.exchange(.weight,value:0,binding:"17",requestID:"weight-off",current:current)
            try require(!pending.weightArmed && pending.weightActive==nil && pending.weightPending && channel.weightMayBeOwned && channel.isUsable && clear())
            let partial=try channel.exchange(.disableAll,requestID:"weight-release",current:current)
            try require(partial.weightPending && !partial.weightArmed && partial.weightActive==nil && channel.weightMayBeOwned && clear())
            let ready=try read();try require(!ready.weightPending && !ready.weightArmed && ready.weightActive==false && !channel.weightMayBeOwned && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-p1") {
            try require(first.eventCapabilities.contains([.movement,.perfectGuard,.attackSpeed]) && first.movementFactor==1 && first.guardFactor==1 && first.attackSpeedFactor==1)
            var desired=LiesOfPSettings();desired.movementFactor=1.5;desired.guardFactor=2;desired.attackSpeedFactor=0.5
            let apply={try channel.exchange(.apply,settings:desired,requestID:"p1-1",current:current)}
            if mode=="event-p1-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try apply()}
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="p1-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let applied=try apply();try require(applied.movementFactor==1.5 && applied.guardFactor==2 && applied.attackSpeedFactor==0.5 && clear())
            let actual=try read();try require(actual.movementFactor==1.5 && actual.guardFactor==2 && actual.attackSpeedFactor==0.5)
            let off=try channel.exchange(.apply,requestID:"disable-1",current:current)
            try require(off.movementFactor==1 && off.guardFactor==1 && off.attackSpeedFactor==1 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-damage") {
            try require(first.eventCapabilities.contains([.damage,.defense]) && first.damageFactor==1 && first.defenseFactor==1)
            var desired=LiesOfPSettings();desired.damageFactor=2;desired.defenseFactor=0.5
            let apply={try channel.exchange(.apply,settings:desired,requestID:"damage-1",current:current)}
            if mode=="event-damage-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) {_=try apply()}
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="damage-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let applied=try apply();try require(applied.damageFactor==2 && applied.defenseFactor==0.5 && clear())
            let actual=try read();try require(actual.damageFactor==2 && actual.defenseFactor==0.5)
            let off=try channel.exchange(.apply,requestID:"disable-1",current:current)
            try require(off.damageFactor==1 && off.defenseFactor==1 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-p0") {
            try require(first.eventCapabilities == [.nativeStatEvents, .gameSpeed, .durability, .ergoGain, .consumables, .pulseCells] && first.ergoGainFactor == 1 && first.durability?.current == 25)
            var desired=LiesOfPSettings()
            desired.ergoGain=2.5;desired.consumables=true;desired.pulseCells=true;desired.durability=true
            let apply = { try channel.exchange(.apply,settings:desired,requestID:"p0-1",current:current) }
            if mode=="event-p0-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) { _=try apply() }
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID=="p0-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let applied=try apply()
            try require(applied.activeMask==1552 && applied.ergoGainFactor==2.5 && applied.durability?.current==25 && clear())
            let broken=try read()
            try require(broken.activeMask==1536 && broken.durability?.current==0 && broken.ergoGainFactor==2.5)
            let off=try channel.exchange(.apply,requestID:"disable-1",current:current)
            try require(off.activeMask==0 && off.ergoGainFactor==1 && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-speed") {
            try require(first.eventCapabilities == .nativeStatEvents.union(.gameSpeed) && !first.speedOwned && !channel.speedMayBeOwned)
            var desired = LiesOfPSettings();desired.speed=1.5
            let apply = { try channel.exchange(.apply,settings:desired,requestID:"speed-1",current:current) }
            if mode == "event-speed-malformed" {
                try expect("outcome_unknown",earlier:false,completed:true) { _=try apply() }
                try require(channel.isUsable && channel.awaitingObservation && channel.speedMayBeOwned &&
                            (try journal.read())?.requests.first?.requestID=="speed-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed":true]).wireResponse
            }
            let applied=try apply()
            try require(applied.speedOwned && applied.speed==1.5 && channel.speedMayBeOwned && clear())
            try require(try read().speedOwned)
            var policy=LiesOfPSettings();policy.stamina=true
            let unchanged=try channel.exchange(.apply,settings:policy,preserveSpeed:true,
                                               requestID:"preserve-1",current:current)
            try require(unchanged.speedOwned && unchanged.speed==1.5 && unchanged.activeMask==2 &&
                        channel.speedMayBeOwned && clear())
            let disabled=try channel.exchange(.apply,requestID:"disable-1",current:current)
            try require(!disabled.speedOwned && disabled.speed==1 && !channel.speedMayBeOwned && clear())
            return WorkerReply(["confirmed":true]).wireResponse
        }
        if mode.hasPrefix("event-policy") {
            try require(first.eventCapabilities == .nativeStatEvents && first.activeMask == 0)
            var desired = LiesOfPSettings()
            desired.health = true
            desired.stamina = true
            let apply = { try channel.exchange(.apply, settings: desired, requestID: "policy-1", current: current) }
            if mode == "event-policy-malformed" {
                try expect("outcome_unknown", earlier: false, completed: true) { _ = try apply() }
                try require(channel.isUsable && channel.awaitingObservation && (try journal.read())?.requests.first?.requestID == "policy-1" && (try journal.read())?.requests.first?.outcome == .unconfirmed)
                return WorkerReply(["unconfirmed": true]).wireResponse
            }
            let applied = try apply()
            try require(applied.activeMask == 3 && applied.binding == "17" && applied.health?.current == 20 && clear())
            try require(applied.stamina == first.stamina && applied.fable == first.fable && applied.legion == first.legion)
            try require(try read().activeMask == 3)
            let disabled = try channel.exchange(.apply, requestID: "disable-1", current: current)
            try require(disabled.activeMask == 0 && disabled.eventCapabilities == .nativeStatEvents && clear())
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if mode == "normal" || mode == "fresh" {
            // A pre-send owner change is a refusal, never a journal reservation.
            try expect("target_changed") {
                _ = try channel.exchange(.ergo, value: 1, binding: "17", requestID: "not-sent", current: { false })
            }
            try require(try clear())
            try require(try channel.passive(for: owner, current: current) == nil)
            // Another admitted request owns the durable record. The
            // channel's atomic begin and read guard both fail before sending.
            let competing = try journal.begin(owner, method: "ergo", requestID: "competing")
            let bytes = try Data(contentsOf: journal.path)
            try expect("outcome_unknown", earlier: true) {
                _ = try channel.exchange(.ergo, value: 2, binding: "17", requestID: "blocked", current: current)
            }
            try expect("outcome_unknown", earlier: true) { _ = try read() }
            try require(try Data(contentsOf: journal.path) == bytes)
            try require(try journal.finish(competing))
            try require(try clear())
            _ = try read()
            let reply = try channel.exchange(.ergo, value: 100, binding: "17", requestID: "write-1", current: current)
            try require(reply.ergo == 100 && reply.binding == "17" && (try clear()))
            try require(try channel.passive(for: owner, current: current)?.ergo == 100)
            if mode == "normal" {
                // Same PID with a different start token is not this lease.
                try require(try channel.passive(for: .init(pid: pid, identity: "other-birth"), current: current) == nil)
                try require(try channel.passive(for: owner, current: current) == nil)
                _ = try read()
                try require(try channel.passive(for: .init(pid: pid + 1, identity: owner.identity), current: current) == nil)
                _ = try read()
                try require(try channel.passive(for: owner, current: { false }) == nil)
                _ = try read()
                try expect("stale_action") {
                    _ = try channel.exchange(.ergo, value: 7, binding: "9", requestID: "stale-1", current: current)
                }
                try require(try clear())
                try require(try channel.passive(for: owner, current: current) == nil)
                try require(try read().ergo == 100)
            }
            try channel.close()
            try require(try channel.passive(for: owner, current: current) == nil)
            return WorkerReply(["confirmed": true]).wireResponse
        }

        // A same-PID exec can preserve both start token and bundle URL. The
        // canonical executable must still be the admitted binary.
        var diskProof: LiesOfPExecutableIdentity?
        var diskReplacement: URL?
        var path = "/tmp/Fixture.app/Contents/MacOS/first"
        if mode == "disk-replaced" {
            let original = URL(fileURLWithPath: params["image"] as! String)
            let work = journal.path.deletingLastPathComponent()
            let targetURL = work.appendingPathComponent("mounted", isDirectory: false)
            let substitute = work.appendingPathComponent("new", isDirectory: false)
            try FileManager.default.copyItem(at: original, to: targetURL)
            try FileManager.default.copyItem(at: original, to: substitute)
            let uuid = UUID(uuidString: SteamBundleInstall(bundle: original, executable: original, manifest: original)
                .sliceUUID(cpu: CPU_TYPE_ARM64)!)!
            diskProof = try LiesOfPExecutableVerifier(uuid: uuid)
                .verify(targetURL).identity
            diskReplacement = substitute
            path = targetURL.path
        }
        let executable = TrainerTargetExecutable(path)
        let changed = TrainerTargetExecutable("/tmp/Fixture.app/Contents/MacOS/second")
        let target = BackendTarget(lifetime: owner, executable: executable)
        try require(executable.url != changed.url)
        if mode != "disk-replaced" { try require(executable.bundle == changed.bundle) }
        try require(LiesOfPTransport.matchesCurrent(target, observed: owner, bundle: executable.bundle,
                                                    path: executable.url.path, reidentified: owner))
        try require(!LiesOfPTransport.matchesCurrent(target, observed: owner, bundle: changed.bundle,
                                                     path: changed.url.path, reidentified: owner))
        try require(!LiesOfPTransport.matchesCurrent(target, observed: owner, bundle: executable.bundle,
                                                     path: executable.url.path, reidentified: .init(pid: pid, identity: "replacement")))
        var checks = 0
        let checkOwner = {
            checks += 1
            let path = mode == "retired" && checks > 1 ? changed.url.path : executable.url.path
            if let diskReplacement, checks == 2 {
                // The real native peer has evaluated the command; the
                // admitted file's path is unchanged but now names new bytes
                // (here an exact signed copy at a different inode). Never
                // acknowledge that result under the retired file identity.
                try self.require(rename(diskReplacement.path, executable.url.path) == 0)
            }
            return current() && LiesOfPTransport.matchesCurrent(target, observed: owner, bundle: executable.bundle,
                                                                 path: path, reidentified: owner) &&
                (diskProof?.isCurrent(at: executable.url) ?? true)
        }
        if mode == "terminal-error" {
            try expect("outcome_unknown", earlier: false, completed: true) {
                _ = try channel.exchange(.ergo, value: 101, binding: "17", requestID: "write-1", current: current)
            }
            try unconfirmedRow("write-1")
            let bytes = try Data(contentsOf: journal.path)
            try require(try read().ergo == 101)
            do {
                _ = try channel.exchange(.ergo, value: 102, binding: "17", requestID: "write-1", current: current)
                try require(false)
            } catch let failure as WorkerFailure {
                try require(failure.earlierAction && failure.completedUnconfirmed && failure.earlierRequestID == "write-1")
            }
            try require(try Data(contentsOf: journal.path) == bytes && channel.isUsable && channel.awaitingObservation)
            try require(try read().ergo == 101)
            let new = try channel.exchange(.ergo, value: 111, binding: "17", requestID: "new-after-terminal", current: current)
            try require(new.ergo == 111 && channel.isUsable && !channel.awaitingObservation)
            try require(try journal.unconfirmed(in: owner).count == 1 && Data(contentsOf: journal.path) == bytes)
            return WorkerReply(["confirmed": true]).wireResponse
        }
        if ["binding", "value", "badjson"].contains(mode) {
            try expect("outcome_unknown", earlier: false, completed: true) {
                _ = try channel.exchange(.ergo, value: 101, binding: "17", requestID: "write-1", current: checkOwner)
            }
            try unconfirmedRow("write-1")
            try expect("runtime_not_ready") {
                _ = try channel.exchange(.ergo, value: 102, binding: "17", requestID: "blocked-before-reading", current: current)
            }
            let fresh = try read()
            try require(fresh.ergo == 101 && fresh.binding == (mode == "binding" ? "99" : "17"))
            try require(try journal.unconfirmed(in: owner).count == 1 && channel.isUsable)
            return WorkerReply(["unconfirmed": true]).wireResponse
        }
        try expect("outcome_unknown", earlier: false, completed: false) {
            _ = try channel.exchange(.ergo, value: 101, binding: "17", requestID: "write-1",
                                      timeout: mode == "lost" ? 0.25 : 2, current: checkOwner)
        }
        try unknown()
        try require(!channel.isUsable && (try channel.passive(for: owner, current: current)) == nil)
        try expect("outcome_unknown", earlier: true) {
            _ = try channel.exchange(.ergo, value: 102, binding: "17", requestID: "no-replay", current: current)
        }
        try unknown()
        return WorkerReply(["unknown": true]).wireResponse
    }
}
