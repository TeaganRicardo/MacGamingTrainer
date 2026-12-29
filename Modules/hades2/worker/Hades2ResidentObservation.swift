import CoreFoundation
import Foundation

/// Wire state belongs to one attached Hades II resident, never to the UI or the catalog cache.
struct Hades2ResidentObservation {
    typealias Object = [String: Any]
    private static let domains = ["resources", "elements", "currentRunTraits"]
    private struct Baseline {
        var revision: Int?
        let catalogRevision: Int?
        let collections: Object
    }
    private var baseline = OwnerBoundObservation<Data, Baseline>()
    var generation: String? { baseline.scope.map { String(decoding: $0, as: UTF8.self) } }
    var revision: Int? { baseline.value?.revision }
    var catalogRevision: Int? { baseline.value?.catalogRevision }

    // The native slot holds 256 KiB. Budget at most 32 such payloads in
    // aggregate (8 MiB); do not reserve a caller-declared unbounded length.
    private static let maximumSnapshotBytes = 8 * 1_048_576

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // NSNumber otherwise bridges boolean and floating-point revisions to Int.
    private static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: n.objCType)) else { return nil }
        return Int(exactly: n)
    }

    mutating func discardRevision() {
        if let scope = baseline.scope { baseline.update(for: scope) { $0.revision = nil } }
    }
    mutating func invalidate() { baseline.bind(nil) }

    /// Localize only fresh domains. A rejected revision must not advance the acknowledged baseline.
    mutating func consume(
        _ wire: Object, revalidateText: () -> Void, localize: (Object) throws -> Object
    ) throws -> (payload: Object, generationReset: Bool) {
        if wire["__trainerTraitTrayHandoff"] != nil { return (wire, false) }
        var payload = wire
        guard let raw = payload.removeValue(forKey: "__trainerObservation"), !(raw is NSNull) else {
            invalidate()
            return (try localize(payload), false)
        }
        guard let metadata = raw as? Object,
              let incoming = metadata["generation"] as? String, !incoming.isEmpty,
              let next = Self.integer(metadata["revision"]), next > 0,
              let retained = metadata["retained"] as? [Any] else {
            throw Failure("Invalid resident observation identity")
        }
        guard let keys = retained as? [String],
              keys.allSatisfy({ Self.domains.contains($0) && payload[$0] == nil }) else {
            throw Failure("Invalid retained resident collection")
        }
        let scope = Data(incoming.utf8)
        let prior = baseline.value(for: scope)
        let changed = baseline.scope != scope
        guard keys.allSatisfy({ prior?.collections[$0] != nil }) else {
            throw Failure("Resident collection baseline is unavailable")
        }
        if let previous = prior?.revision, next <= previous {
            throw Failure("Resident observation revision did not advance")
        }
        let catalogRevision = Self.integer(payload["catalogRevision"])
        if payload["catalogRevision"] != nil || prior?.catalogRevision != nil {
            guard let catalogRevision, catalogRevision >= (prior?.catalogRevision ?? 1) else {
                throw Failure("Invalid resident catalog revision")
            }
        }
        if changed { revalidateText() }
        var localized = try localize(payload)
        for key in keys { localized[key] = prior?.collections[key] }
        // JSONSerialization uses immutable containers. Swift arrays and dictionaries copy on write.
        let reset = changed && baseline.scope != nil
        let collections = localized.filter { Self.domains.contains($0.key) }
        baseline.bind(scope)
        baseline.publish(Baseline(revision: next, catalogRevision: catalogRevision, collections: collections), for: scope)
        return (localized, reset)
    }

    // Generations are opaque identities, not canonically equivalent display strings.
    func matches(_ incoming: String) -> Bool {
        baseline.scope == Data(incoming.utf8)
    }

    func acceptsCatalog(_ payload: Object, requested: String) -> Bool {
        if let catalogRevision {
            guard Self.integer(payload["catalogRevision"]) == catalogRevision else { return false }
        } else if payload["catalogRevision"] != nil { return false }
        return matches(requested) && (payload["catalogGeneration"] as? String)?.utf8.elementsEqual(requested.utf8) == true
            && ["boons", "rewards", "nativeRarityOrder", "occurrenceTargets"].allSatisfy { payload[$0] is [Any] }
    }

    /// Offsets count UTF-8 bytes, not characters. Advance the transport only after a valid
    /// non-final page; the caller owns the last receipt and its command-specific checks.
    static func readPages(
        first: Object, resultLimit: Int, deadline: ContinuousClock.Instant,
        acknowledge: () throws -> Void, readNext: (_ offset: Int) throws -> Object
    ) throws -> Data {
        func page(_ row: Object) -> BoundedSnapshotPages.Page {
            .init(offset: integer(row["offset"]) ?? -1, totalBytes: integer(row["totalBytes"]) ?? -1,
                  bytes: (row["__trainerStatusPage"] as? String).map { Data($0.utf8) } ?? Data())
        }
        do {
            return try BoundedSnapshotPages.read(first: page(first), singlePageLimit: resultLimit,
                maximumBytes: maximumSnapshotBytes, deadline: deadline, release: acknowledge) { offset in
                    page(try readNext(offset))
                }
        } catch let failure as BoundedSnapshotPages.Failure {
            switch failure {
            case .length: throw Failure("Invalid resident status length")
            case .sequence: throw Failure("Unexpected resident snapshot page")
            case .empty: throw Failure("Missing resident status fragment")
            case .exceedsLength: throw Failure("Resident status exceeds its declared length")
            case .expired: throw Failure("Timed out receiving resident status")
            }
        }
    }
}
