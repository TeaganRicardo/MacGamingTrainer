import Foundation
import Observation

/// Main-thread request ownership for one structured Save Editor tool window.
///
/// This models only document/reply identity. Games still own their search terms,
/// draft text, page navigation, native edit semantics and backend transport.
/// Retiring a window or replacing a document invalidates every outstanding
/// reply even if the backend reuses a workspace ID or a baseline string.
@Observable
package final class TrainerSaveEditorReplyCoordinator {
    package enum Lane: Hashable {
        case inventory
        case open
        case query
        case detail
        case review
    }

    package struct Ticket {
        fileprivate let epoch: UUID
        fileprivate let backendGeneration: UUID
        fileprivate let lane: Lane?
        fileprivate let revision: UInt64
        fileprivate let bindsDocument: Bool
        fileprivate let workspaceID: String?
        fileprivate let baselineGeneration: String?
    }

    private(set) var epoch = UUID()
    private(set) var backendGeneration = UUID()
    package private(set) var documentBackendGeneration: UUID?
    @ObservationIgnored private var revisions: [Lane: UInt64] = [:]
    @ObservationIgnored private var queryInFlight = false
    private(set) var workspaceID: String?
    private(set) var baselineGeneration: String?

    package init() {}

    /// A new explicit source read supersedes old queries and older source
    /// reads before either response arrives; the loaded document remains
    /// available until the new read is confirmed.
    package func beginNewDocumentRead() -> Ticket {
        invalidateAllReplies()
        return capture(.open, bindsDocument: false)
    }

    /// Capture a request that either belongs to the current document or is
    /// independent of it (inventory and open). One lane accepts only its most
    /// recently issued request, regardless of callback arrival order.
    package func capture(_ lane: Lane? = nil, bindsDocument: Bool = true) -> Ticket {
        if let lane { revisions[lane, default: 0] &+= 1 }
        if lane == .query { queryInFlight = true }
        return Ticket(
            epoch: epoch,
            backendGeneration: backendGeneration,
            lane: lane,
            revision: lane.map { revisions[$0]! } ?? 0,
            bindsDocument: bindsDocument,
            workspaceID: bindsDocument ? workspaceID : nil,
            baselineGeneration: bindsDocument ? baselineGeneration : nil
        )
    }

    package func accepts(_ ticket: Ticket) -> Bool {
        guard ticket.epoch == epoch, ticket.backendGeneration == backendGeneration else { return false }
        if ticket.bindsDocument {
            guard documentBackendGeneration == backendGeneration,
                  let workspaceID, let baselineGeneration,
                  ticket.workspaceID == workspaceID,
                  ticket.baselineGeneration == baselineGeneration else { return false }
        }
        if let lane = ticket.lane {
            return revisions[lane] == ticket.revision
        }
        return true
    }

    package func complete(_ ticket: Ticket) -> Bool {
        let current = accepts(ticket)
        if current && ticket.lane == .query { queryInFlight = false }
        return current
    }

    /// Cancel a pending query/detail without touching staged edits or the
    /// current document. Debounce timers remain game-owned.
    package func invalidate(_ lane: Lane) {
        revisions[lane, default: 0] &+= 1
        if lane == .query { queryInFlight = false }
    }

    package func owns(workspaceID: String?, baselineGeneration: String?) -> Bool {
        guard let workspaceID, let baselineGeneration else { return false }
        return documentBackendGeneration == backendGeneration &&
            self.workspaceID == workspaceID && self.baselineGeneration == baselineGeneration
    }

    @discardableResult
    package func observeBackendGeneration(_ generation: UUID) -> Bool {
        guard generation != backendGeneration else { return false }
        backendGeneration = generation
        invalidateAllReplies()
        return workspaceID != nil
    }

    package func invalidateDocument() {
        documentBackendGeneration = nil
        invalidateAllReplies()
    }

    /// Called only after validating a successful open, target change or
    /// post-Apply baseline. A target change invalidates pending replies even
    /// when the backend workspace and generation strings stay unchanged.
    /// Returns whether binding retired an issued query. A game can resume its
    /// current read after retargeting; a debounce has no ticket to retire.
    @discardableResult
    package func bind(workspaceID: String, baselineGeneration: String) -> Bool {
        let retiredQuery = queryInFlight
        invalidateAllReplies()
        self.workspaceID = workspaceID
        self.baselineGeneration = baselineGeneration
        documentBackendGeneration = backendGeneration
        return retiredQuery
    }

    /// Tool close/reopen must not resurrect a reply from the retired window.
    package func retire() {
        invalidateAllReplies()
        workspaceID = nil
        baselineGeneration = nil
        documentBackendGeneration = nil
    }

    private func invalidateAllReplies() {
        epoch = UUID()
        revisions.removeAll()
        queryInFlight = false
    }
}
