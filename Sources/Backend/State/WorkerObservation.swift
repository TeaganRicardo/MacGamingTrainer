import Foundation

/// Cache a single validated observation. Modules construct an exact native
/// scope; this type neither discovers an owner nor decides a value is valid.
struct OwnerBoundObservation<Scope: Equatable, Value> {
    private(set) var scope: Scope?
    private(set) var value: Value?

    /// An absent or different owner invalidates the entire prior baseline.
    @discardableResult mutating func bind(_ next: Scope?) -> Bool {
        guard next != scope else { return false }
        scope = next
        value = nil
        return true
    }

    func value(for owner: Scope) -> Value? { scope == owner ? value : nil }

    /// A late result must not rebind this cache or resurrect a former owner.
    @discardableResult mutating func publish(_ full: Value, for owner: Scope) -> Bool {
        guard scope == owner else { return false }
        value = full
        return true
    }

    /// A partial observation cannot invent its own full baseline.
    @discardableResult mutating func update(for owner: Scope, _ body: (inout Value) -> Void) -> Bool {
        guard scope == owner, var current = value else { return false }
        body(&current)
        value = current
        return true
    }
}

/// A directory revision identifies the contents under one exact scope. A
/// forced refresh resends that same revision; a lost owner retains no data.
struct VersionedObservationDirectory<Scope: Equatable, Directory: Equatable> {
    private struct Entry {
        let revision: String
        let directory: Directory
    }
    private var cache = OwnerBoundObservation<Scope, Entry>()
    var scope: Scope? { cache.scope }
    var revision: String? { cache.value?.revision }

    mutating func observe(_ directory: Directory?, for scope: Scope?, force: Bool) -> Directory? {
        guard let directory, let scope else { cache.bind(nil); return nil }
        cache.bind(scope)
        if let current = cache.value, current.directory == directory { return force ? current.directory : nil }
        cache.publish(Entry(revision: UUID().uuidString, directory: directory), for: scope)
        return directory
    }
}

/// Assemble complete bytes, never an executable receipt. Only validated,
/// non-final pages are released here; final release stays with the decoder.
enum BoundedSnapshotPages {
    struct Page {
        let offset: Int
        let totalBytes: Int
        let bytes: Data
    }
    enum Failure: Error { case length, sequence, empty, exceedsLength, expired }

    static func read(first: Page, singlePageLimit: Int, maximumBytes: Int,
                     deadline: ContinuousClock.Instant, release: () throws -> Void,
                     next: (Int) throws -> Page) throws -> Data {
        let total = first.totalBytes
        guard singlePageLimit > 0, total > singlePageLimit, total <= maximumBytes else { throw Failure.length }
        var bytes = Data()
        var page = first
        while true {
            guard page.offset == bytes.count, page.totalBytes == total else { throw Failure.sequence }
            guard !page.bytes.isEmpty else { throw Failure.empty }
            // Validate before append: subtract from the verified total instead of adding untrusted lengths.
            guard page.bytes.count <= singlePageLimit, page.bytes.count <= total - bytes.count else {
                throw Failure.exceedsLength
            }
            bytes.append(page.bytes)
            if bytes.count == total { return bytes }
            guard ContinuousClock.now < deadline else { throw Failure.expired }
            try release()
            guard ContinuousClock.now < deadline else { throw Failure.expired }
            page = try next(bytes.count)
        }
    }
}
