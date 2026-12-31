import AppKit
import Observation
import QuartzCore

/// All cards share one display tick. A new selection starts from the
/// fractions actually on screen, including a third card mid-reversal.
@MainActor
@Observable
final class TrainerSidebarDisclosure {
    private var source: [String: CGFloat] = [:]
    private var destination: String?
    private var progress: CGFloat = 1
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var start: CFTimeInterval = 0

    init(_ selection: String?) {
        destination = selection
    }

    func fraction(of id: String) -> CGFloat {
        // A closed card need not observe every change to progress.
        let target: CGFloat = id == destination ? 1 : 0
        guard let from = source[id] else { return target }
        return from + (target - from) * progress
    }

    func select(_ game: String?) {
        guard game != destination else { return }
        var current: [String: CGFloat] = [:]
        for id in source.keys {
            let value = fraction(of: id)
            if value > 0 { current[id] = value }
        }
        if let destination { current[destination] = fraction(of: destination) }
        if let game { current[game] = fraction(of: game) }
        source = current
        destination = game
        progress = 0
        displayLink?.invalidate()
        guard let screen = NSApp.mainWindow?.screen ?? NSScreen.main else { finish(); return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        displayLink = link
        // Mounting a previously unopened workbench can take longer than
        // the entire disclosure. Begin after its synchronous layout.
        DispatchQueue.main.async { [weak self, weak link] in
            guard let self, let link, self.displayLink === link else { return }
            self.start = CACurrentMediaTime()
            link.add(to: .main, forMode: .common)
            // A screen can stop delivering frames when it goes to sleep.
            DispatchQueue.main.asyncAfter(deadline: .now() + TrainerMotion.duration(.disclosure)) { [weak self, weak link] in
                guard let self, let link, self.displayLink === link else { return }
                self.finish()
            }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard link === displayLink else { return }
        advance(elapsed: link.targetTimestamp - start)
    }

    func advance(elapsed: TimeInterval) {
        guard displayLink != nil else { return }
        let next = TrainerMotion.disclosureProgress(elapsed: elapsed)
        if next >= 1 { finish() }
        else if next > progress { progress = next }
    }

    func finish() {
        displayLink?.invalidate()
        displayLink = nil
        progress = 1
        source = [:]
    }
}
