import Observation

/// One retained workbench owns its section selection and pending scroll request.
/// A newer request replaces the previous one. Hiding a page retires pending
/// work and finishes an active jump before its viewport becomes hidden.
@MainActor @Observable
final class TrainerSectionNavigation {
    struct Request: Equatable {
        let destination: String // Sidebar selection remains a section.
        let target: String
        let fallback: String?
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
    @ObservationIgnored private var activeScroll: (request: Request, target: String, finish: () -> Void)?

    static func controlTarget(_ id: String) -> String { "control." + id }

    func navigate(to destination: String) {
        navigate(to: destination, control: nil, fallback: nil)
    }

    func navigate(to destination: String, control: String?, fallback: String?) {
        guard isVisible else { return }
        let target = control.map(Self.controlTarget) ?? destination
        let fallback = fallback.map(Self.controlTarget)
        // Keep the original jump's momentum, even if a different destination
        // was queued in between. Once the user interrupts or the jump ends,
        // clicking the selected section must be able to return to it.
        if activeScroll?.request.destination == destination && activeScroll?.target == target {
            if request != nil { request = nil }
            return
        }
        generation &+= 1
        request = Request(destination: destination, target: target, fallback: fallback, generation: generation)
    }

    func consume(_ candidate: Request, actualTarget: String? = nil, finishScroll: (() -> Void)? = nil) -> Bool {
        guard isVisible, candidate == request else { return false }
        if selection != candidate.destination { selection = candidate.destination }
        request = nil
        activeScroll = finishScroll.map { (candidate, actualTarget ?? candidate.target, $0) }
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
