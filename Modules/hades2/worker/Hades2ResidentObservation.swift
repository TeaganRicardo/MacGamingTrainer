import CoreFoundation
import Foundation

/// Wire state belongs to one attached Hades II resident, never to the UI or the catalog cache.
struct Hades2ResidentObservation {
    typealias Object = [String: Any]
    private static let domains = ["resources", "elements", "currentRunTraits"]
    private(set) var generation: String?
    private(set) var revision: Int?
    private var collections: Object = [:]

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

    mutating func discardRevision() { revision = nil }
    mutating func invalidate() { self = Self() }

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
        let changed = !matches(incoming)
        guard keys.allSatisfy({ !changed && collections[$0] != nil }) else {
            throw Failure("Resident collection baseline is unavailable")
        }
        if !changed, let revision, next <= revision {
            throw Failure("Resident observation revision did not advance")
        }
        if changed { revalidateText() }
        var localized = try localize(payload)
        for key in keys { localized[key] = collections[key] }
        // JSONSerialization uses immutable containers. Swift arrays and dictionaries copy on write.
        let reset = changed && generation != nil
        collections = [:]
        for key in Self.domains { collections[key] = localized[key] }
        generation = incoming
        revision = next
        return (localized, reset)
    }

    // Generations are opaque identities, not canonically equivalent display strings.
    func matches(_ incoming: String) -> Bool {
        generation?.utf8.elementsEqual(incoming.utf8) == true
    }

    func acceptsCatalog(_ payload: Object, requested: String) -> Bool {
        matches(requested) && (payload["catalogGeneration"] as? String)?.utf8.elementsEqual(requested.utf8) == true
            && ["boons", "rewards", "nativeRarityOrder", "occurrenceTargets"].allSatisfy { payload[$0] is [Any] }
    }

    /// Offsets count UTF-8 bytes, not characters. Advance the transport only after a valid
    /// non-final page; the caller owns the last receipt and its command-specific checks.
    static func readPages(
        first: Object, resultLimit: Int, deadline: ContinuousClock.Instant,
        acknowledge: () throws -> Void, readNext: (_ offset: Int) throws -> Object
    ) throws -> Data {
        guard let total = integer(first["totalBytes"]), total > resultLimit else {
            throw Failure("Invalid resident status length")
        }
        var page = first
        var output = Data()
        while true {
            guard integer(page["offset"]) == output.count, integer(page["totalBytes"]) == total else {
                throw Failure("Unexpected resident snapshot page")
            }
            guard let fragment = page["__trainerStatusPage"] as? String, !fragment.isEmpty else {
                throw Failure("Missing resident status fragment")
            }
            output.append(contentsOf: fragment.utf8)
            guard output.count <= total else { throw Failure("Resident status exceeds its declared length") }
            if output.count == total { return output }
            guard ContinuousClock.now < deadline else { throw Failure("Timed out receiving resident status") }
            try acknowledge()
            page = try readNext(output.count)
        }
    }
}
