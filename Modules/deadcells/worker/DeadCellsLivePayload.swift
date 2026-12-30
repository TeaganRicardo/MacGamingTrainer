import Foundation

/// The admitted native observation and its immutable catalog. No legacy
/// frontend payload or loosely typed second representation is needed.
struct DeadCellsLivePresentation {
    typealias Choice = DeadCellsLiveCatalog.Choice
    let observation: DeadCellsLiveObservation
    let catalog: DeadCellsLiveCatalog

    private var ownedDLC: Set<String> { Set(observation.ownedDLC) }
    var exitChoices: [Choice] { catalog.exitChoices(from: observation.encounter.levelID, ownedDLC: ownedDLC) }
    var mutationChoices: [Choice] { catalog.mutations.filter(\.canAdd).map(\.choice) }
    var activeMutations: [Choice] {
        let choices = Dictionary(catalog.mutations.map { ($0.choice.id, $0.choice) }, uniquingKeysWith: { _, latest in latest })
        return observation.mutations.compactMap { choices[$0] }
    }
    var spawnChoices: [Choice] {
        catalog.equipment.filter { $0.dlc.map { $0.isEmpty || ownedDLC.contains($0) } ?? true }.map(\.choice)
    }
    var blueprintChoices: [Choice] {
        let choices = Dictionary(catalog.discoverableBlueprints.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return (observation.blueprintDiscovery ?? []).compactMap { choices[$0] }
    }
    func wardrobe(head: Bool) -> DeadCellsLiveCatalog.WardrobeSelection? {
        guard let witness = observation.wardrobeWitness else { return nil }
        let exact = DeadCellsLiveCatalog.WardrobeWitness(generation: witness.generation, outfitID: witness.outfitID, headID: witness.headID)
        return catalog.wardrobeChoices(witness: exact, ownedDLC: ownedDLC, head: head)
    }
}

/// One state crosses the controller / Pack boundary. A ready state cannot
/// exist without its process, parsed native receipt and catalog.
struct DeadCellsLiveState {
    enum Phase: String { case stopped, waiting, unavailable, ready }
    let phase: Phase
    let pid: Int32?
    let presentation: DeadCellsLivePresentation?
    let preEntry: MetricPreEntry?
    let scope: BackendTargetScope

    private init(phase: Phase, pid: Int32?, presentation: DeadCellsLivePresentation? = nil,
                 preEntry: MetricPreEntry? = nil, scope: BackendTargetScope) {
        self.phase = phase; self.pid = pid; self.presentation = presentation
        self.preEntry = preEntry; self.scope = scope
    }

    static func ready(_ observation: DeadCellsLiveObservation, pid: Int32, catalog: DeadCellsLiveCatalog,
                      preEntry: MetricPreEntry? = nil) -> Self {
        Self(phase: .ready, pid: pid, presentation: .init(observation: observation, catalog: catalog),
             preEntry: preEntry, scope: .process(Int(pid)))
    }

    static func stopped(preEntry: MetricPreEntry? = nil, independent: Bool = false) -> Self {
        .init(phase: .stopped, pid: nil, preEntry: preEntry, scope: independent ? .independent : .observation)
    }

    static func waiting(pid: Int32?, preEntry: MetricPreEntry? = nil, failed: Bool = false) -> Self {
        .init(phase: .waiting, pid: pid, preEntry: preEntry, scope: failed ? (pid.map { .process(Int($0)) } ?? .observation) : .observation)
    }

    static func unavailable(pid: Int32?) -> Self {
        .init(phase: .unavailable, pid: pid, scope: pid.map { .process(Int($0)) } ?? .observation)
    }

    var observation: DeadCellsLiveObservation? { presentation?.observation }
}
