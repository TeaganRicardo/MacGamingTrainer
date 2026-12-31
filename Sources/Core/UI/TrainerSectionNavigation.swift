import Observation

/// One retained workbench owns its section selection and pending scroll request.
/// A newer request replaces the previous one. Hiding a page retires pending
/// work and finishes an active jump before its viewport becomes hidden.
@MainActor @Observable
final class TrainerSectionNavigation {
    struct Request: Equatable {
        let destination: String
        let generation: UInt
    }

    // The sidebar reads selection, the viewport reads request. Posting or
    // retiring a request need not rebuild the section buttons.
    private(set) var selection: String?
    private(set) var request: Request? {
        // A wheel event can arrive before SwiftUI resumes the viewport task.
        didSet { viewport?.updateInputMonitoring() }
    }
    @ObservationIgnored weak var viewport: TrainerSectionScroll?
    @ObservationIgnored private(set) var isVisible = true
    @ObservationIgnored private var generation: UInt = 0
    @ObservationIgnored private var activeScroll: (request: Request, finish: () -> Void)?

    func navigate(to destination: String) {
        guard isVisible else { return }
        // Keep the original jump's momentum, even if a different destination
        // was queued in between. Once the user interrupts or the jump ends,
        // clicking the selected section must be able to return to it.
        if activeScroll?.request.destination == destination {
            if request != nil { request = nil }
            return
        }
        generation &+= 1
        request = Request(destination: destination, generation: generation)
    }

    func consume(_ candidate: Request, finishScroll: (() -> Void)? = nil) -> Bool {
        guard isVisible, candidate == request else { return false }
        if selection != candidate.destination { selection = candidate.destination }
        request = nil
        activeScroll = finishScroll.map { (candidate, $0) }
        return true
    }

    func didFinishScroll(_ candidate: Request) {
        guard activeScroll?.request == candidate else { return }
        activeScroll = nil
    }

    func cancelRequest(_ candidate: Request) {
        guard candidate == request else { return }
        request = nil
    }

    func setVisible(_ visible: Bool) {
        if !visible {
            // An unchanged write would still redraw the page being hidden.
            if request != nil { request = nil }
            let finish = activeScroll?.finish
            activeScroll = nil
            // The context calls this before changing page presentation. Resolve
            // the current jump to its selected destination without animation,
            // rather than retaining a location between two sections.
            finish?()
        }
        isVisible = visible
    }
}
