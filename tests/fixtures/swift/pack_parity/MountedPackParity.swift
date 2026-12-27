import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Core-only shared native mount. Each game supplies its own assertions and
/// actual isolated fixtures, not a second frontend or a fabricated readback.
@MainActor
final class MountedPackParity {
    let home: URL
    let defaults: InMemoryDefaults
    let localization: TrainerLocalizationStore
    let application: TrainerApplicationCoordinator
    let library: TrainerPackLibrary
    let host: NSView
    let window: NSWindow
    private var activeGame = "startup"
    private let started = Date()
    private final class LogBook { var lines: [String] = [] }
    private let logs: LogBook
    private var layoutViolations: [String] = []

    init(home: URL, defaults: InMemoryDefaults) {
        self.home = home
        self.defaults = defaults
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        self.localization = localization
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        self.application = application
        let book = LogBook()
        logs = book
        let protectedShortcuts = TrainerProductMigrations.prepareShortcutStorage(defaults: defaults)
        library = TrainerPackLibrary(application: application, defaults: defaults,
                                     protectedShortcutNamespaces: protectedShortcuts) { book.lines.append($0) }
        let hosted = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization))
        host = hosted
        window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosted
        window.orderBack(nil)
        require(home.resolvingSymlinksInPath().path == BackendDataLayout.home.resolvingSymlinksInPath().path, "fixture HOME was not selected")
    }

    func fail(_ message: String) -> Never {
        fputs("FAIL [\(activeGame)]: \(message)\n\(logs.lines.joined(separator: "\n"))\n", stderr)
        exit(1)
    }

    func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fail(message) }
    }

    /// The watchdog prints the last step, and when it began, if the time runs out.
    func mark(_ step: String) {
        guard let path = ProcessInfo.processInfo.environment["MGT_FIXTURE_PHASE_FILE"] else { return }
        let seconds = Int(Date().timeIntervalSince(started))
        try? "\(seconds)s \(activeGame): \(step)".write(toFile: path, atomically: true, encoding: .utf8)
    }

    func wait(_ message: String, timeout: TimeInterval = 10, _ ready: () -> Bool) {
        mark(message)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            host.layoutSubtreeIfNeeded()
            if ready() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        } while Date() < deadline
        fail("timed out: \(message)")
    }

    func context(_ id: String) -> TrainerGameContext<TrainerPackGame> {
        guard let context = application.context(id: id)?.typed(as: TrainerPackGame.self) else {
            fail("missing verified standalone context: \(id)")
        }
        return context
    }

    @discardableResult
    func select(_ id: String, revisiting: Bool = false) -> TrainerGameContext<TrainerPackGame> {
        activeGame = revisiting ? "\(id) again" : id
        let value = context(id)
        application.selectedGameID = id
        wait("mounted page and actual Worker observation") {
            self.application.selectedGameID == id && self.application.mountedGameIDs.contains(id) &&
                value.session.currentStatus.backendAvailable && value.model.state != nil && !value.session.currentStatus.busy
        }
        require(value.session.hasTargetOwnership, "standalone context did not acquire its own target identity")
        require(application.contexts.allSatisfy { context($0.id).pageVisibility.isVisible == ($0.id == id) },
                "retained page visibility belongs to a different context")
        return value
    }

    /// During a page change never pick an arbitrary match on a retired page.
    /// A temporary ambiguity waits under the caller's normal semantic deadline.
    func control(_ id: String, in root: NSView? = nil) -> NativeAccessibilityControl? {
        let matches = nativeAccessibilityControls(root ?? host).filter { $0.identifier == id }
        return matches.count == 1 ? matches[0] : nil
    }

    func shows(_ text: String, in root: NSView? = nil) -> Bool {
        nativeAccessibilityControls(root ?? host).contains { $0.role == "AXStaticText" && $0.text == text }
    }

    func press(_ id: String, in root: NSView? = nil) {
        wait("unique enabled native press \(id)") { self.control(id, in: root).map { $0.enabled && $0.press() } == true }
    }

    private func descendants<T: NSView>(_ type: T.Type, in root: NSView, matches: (T) -> Bool) -> [T] {
        // Core keeps an unselected game's page mounted, but transparent.
        guard !root.isHiddenOrHasHiddenAncestor, root.alphaValue > 0, root.layer.map({ $0.opacity > 0 }) ?? true else { return [] }
        var found: [T] = []
        if let matching = root as? T, matches(matching) { found.append(matching) }
        found += root.subviews.flatMap { descendants(type, in: $0, matches: matches) }
        return found
    }

    /// `showing` tells rows with the same name apart.
    func field(_ id: String, in root: NSView? = nil, showing text: String? = nil) -> NSTextField? {
        let matches = descendants(NSTextField.self, in: root ?? host) {
            ($0.accessibilityIdentifier() == id || $0.placeholderString == id) && (text == nil || $0.stringValue == text)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func type(_ text: String, in id: String, root: NSView? = nil, showing: String? = nil) {
        wait("editable native field \(id)") { self.field(id, in: root, showing: showing)?.isEnabled == true }
        let target = field(id, in: root, showing: showing)!
        guard let targetWindow = target.window, targetWindow.makeFirstResponder(target),
              let editor = target.currentEditor() as? NSTextView else { fail("could not edit \(id)") }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        require(targetWindow.makeFirstResponder(nil), "could not leave native field \(id)")
    }

    /// Clicks a button of the question that covers `window`. The accessible cell
    /// of an alert's button can ignore a press and answers false either way.
    func answer(_ key: String, on window: NSWindow) {
        let title = localization.string(key)
        func button() -> NSButton? {
            window.attachedSheet?.contentView.flatMap { root in
                descendants(NSButton.self, in: root) { $0.title == title && $0.isEnabled }.first
            }
        }
        wait("native question's button " + title) { button() != nil }
        let question = window.attachedSheet
        button()?.performClick(nil)
        wait("the answered question closes") { window.attachedSheet !== question }
    }

    func popup(_ id: String, in root: NSView? = nil) -> NSPopUpButton? {
        let matches = descendants(NSPopUpButton.self, in: root ?? host) { $0.accessibilityIdentifier() == id }
        return matches.count == 1 ? matches[0] : nil
    }

    func options(_ id: String, in root: NSView? = nil) -> [NSMenuItem] {
        popup(id, in: root)?.itemArray.flatMap { [$0] + ($0.submenu?.items ?? []) }.filter { $0.representedObject != nil } ?? []
    }

    func picked(_ id: String, in root: NSView? = nil) -> String? {
        (popup(id, in: root)?.cell as? NSPopUpButtonCell)?.menuItem?.title
    }

    func pick(_ option: String, in id: String, root: NSView? = nil) {
        wait("enabled native picker \(id)") { self.popup(id, in: root)?.isEnabled == true }
        guard let item = options(id, in: root).first(where: { $0.representedObject as? String == option }),
              item.isEnabled, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            fail("could not pick \(option) in \(id)")
        }
    }

    func changeLanguage(_ language: TrainerPresentationLanguage) {
        localization.language = language
        host.layoutSubtreeIfNeeded()
    }

    func start(expected: Set<String>) {
        library.start()
        wait("all independently verified packs installed", timeout: 50) {
            let actual = Set(self.application.contexts.map(\.id))
            let installed = Set(self.library.rows.compactMap { $0.status == .installed ? $0.gameID : nil })
            return actual == expected && installed == expected && self.library.rows.count == expected.count
        }
        let contexts = expected.map(context)
        require(Set(contexts.map { ObjectIdentifier($0) }).count == expected.count, "contexts shared across games")
        require(Set(contexts.map { ObjectIdentifier($0.session) }).count == expected.count, "backend sessions shared across games")
    }

    func finish(expected: Set<String>) {
        require(application.mountedGameIDs == expected, "not all production pack pages were mounted")
        let contexts = Dictionary(uniqueKeysWithValues: expected.map { ($0, context($0)) })
        let lifecycles = contexts.mapValues { $0.session.lifecycleID }
        for id in expected.sorted() {
            let value = select(id, revisiting: true)
            require(contexts[id] === value && lifecycles[id] == value.session.lifecycleID,
                    "returning to mounted \(id) recreated its context or Worker")
        }
        activeGame = "shared quit"
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("all real Workers retired", timeout: 30) {
            approved == true && contexts.values.allSatisfy { !$0.session.isStarted }
        }
        window.contentView = nil
        window.close()
    }
}

/// Where the declared compound editors draw their controls. Each game says which of its controls share a line.
extension MountedPackParity {
    /// The lines of each editor by its ID, from top to bottom and from left to right: input and action IDs,
    /// and `title` and `search` for the header's own parts.
    typealias EditorLines = [String: [[String]]]

    private struct Drawn: Equatable {
        /// An input or action ID, or the text of a caption.
        let name: String
        let frame: NSRect
        /// The narrowest frame that still shows all of it.
        let needs: CGFloat
        var isCaption = false
    }

    /// The controls and captions of one editor, in the coordinates of its mounted page.
    private func drawn(_ editor: GamePackWorkbench.ChoiceEditor, on page: NSView,
                       accessible: [NativeAccessibilityControl]) -> [Drawn] {
        let theme = TrainerTheme.standard
        func native(_ view: NSView) -> NSRect { view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: page) }
        func shown(_ control: NativeAccessibilityControl) -> NSRect {
            page.convert(page.window!.convertFromScreen(control.frame), from: nil)
        }
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width)
        }
        var result: [Drawn] = []
        for input in editor.inputs {
            let id = "trainer.input." + input.id
            if let menu = popup(id, in: page) {
                result.append(Drawn(name: input.id, frame: native(menu), needs: 144))
            } else if let number = field(id, in: page) {
                result.append(Drawn(name: input.id, frame: native(number), needs: theme.inlineFieldWidth))
            }
        }
        for row in editor.rows {
            for button in accessible where button.identifier == "trainer.action." + row.id {
                // Core lets a button's text shrink to 78%, and a tall button hold two lines of it.
                let frame = shown(button), lines: CGFloat = frame.height > 32 ? 2 : 1
                result.append(Drawn(name: row.id, frame: frame, needs: ceil(width(button.label ?? "", 13) * 0.78 / lines) + 8))
            }
        }
        // A caption can repeat the title, but only below it.
        let title = localization.string(editor.title)
        let texts = accessible.filter { $0.role == "AXStaticText" && $0.text?.isEmpty == false }.map { (text: $0.text!, frame: shown($0)) }
        let heading = texts.filter { $0.text == title }.min { $0.frame.minY < $1.frame.minY }
        if let heading {
            result.append(Drawn(name: "title", frame: heading.frame, needs: width(title, 11)))
            let search = descendants(NSTextField.self, in: page) { $0.isEditable && !$0.accessibilityIdentifier().hasPrefix("trainer.") }
                .map(native).min { abs($0.midY - heading.frame.midY) < abs($1.midY - heading.frame.midY) }
            if editor.searchInput != nil, let search {
                result.append(Drawn(name: "search", frame: search.insetBy(dx: -theme.controlPadding, dy: 0), needs: 100))
            }
        }
        let top = result.map { $0.frame.minY }.min() ?? 0, bottom = result.map { $0.frame.maxY }.max() ?? 0
        for item in texts where item.frame != heading?.frame && item.frame.midY > top && item.frame.midY < bottom {
            result.append(Drawn(name: item.text, frame: item.frame, needs: width(item.text, 10), isCaption: true))
        }
        return result
    }

    /// Everything wrong with one drawn editor. Without `expected` its lines may wrap.
    private func violations(_ all: [Drawn], expected: [[String]]?, card: NSRect) -> [String] {
        var lines: [[Drawn]] = []
        for control in all.filter({ !$0.isCaption }).sorted(by: { $0.frame.midY < $1.frame.midY }) {
            if let first = lines.last?.first, abs(first.frame.midY - control.frame.midY) < 8 {
                lines[lines.count - 1].append(control)
            } else { lines.append([control]) }
        }
        let names = lines.map { line in line.sorted { $0.frame.minX < $1.frame.minX }.map(\.name) }
        func text(_ lines: [[String]]) -> String { "\(lines.count) lines [" + lines.map { $0.joined(separator: " ") }.joined(separator: " | ") + "]" }
        func box(_ item: Drawn) -> String {
            let frame = item.frame.integral
            return "\(item.name) (x \(Int(frame.minX - card.minX)) y \(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)))"
        }
        var found: [String] = []
        if let expected, names != expected { found.append(text(names) + " instead of " + text(expected)) }
        for (index, item) in all.enumerated() {
            if item.frame.height < 10 || item.frame.width + 1 < item.needs { found.append("\(box(item)) is clipped, it needs \(Int(item.needs))") }
            if item.frame.minX < card.minX - 1 || item.frame.maxX > card.maxX + 1 { found.append("\(box(item)) leaves its card of \(Int(card.width))") }
            for other in all.dropFirst(index + 1) where item.frame.insetBy(dx: 1, dy: 1).intersects(other.frame.insetBy(dx: 1, dy: 1)) {
                found.append("\(box(item)) overlaps \(box(other))")
            }
        }
        return found
    }

    /// Mounts the real page in both languages at the three supported content widths, and the editors alone where
    /// their lines have to wrap: the page itself is never narrower than 760 points.
    func checkEditorLayouts(_ model: TrainerPackModel, state: String, lines: EditorLines) {
        let editors = model.workbench.editors, padding = TrainerTheme.standard.panelPadding
        require(Set(lines.keys) == Set(editors.map(\.id)), "\(state) names other editors than the pack declares")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 4000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer {
            window.contentView = nil
            window.close()
            changeLanguage(.en)
        }
        func check<Page: View>(_ page: Page, width: CGFloat, lines: EditorLines?) {
            let host = NSHostingView(rootView: page.frame(width: width).environmentObject(localization).trainerTheme(.standard))
            host.sizingOptions = []
            window.contentView = host
            var latest: [[Drawn]] = []
            wait("\(state) editors in \(localization.language.rawValue) at \(Int(width)) points") {
                host.layoutSubtreeIfNeeded()
                let accessible = nativeAccessibilityControls(host), before = latest
                latest = editors.map { drawn($0, on: host, accessible: accessible) }
                return latest == before && !latest.contains { $0.isEmpty }
            }
            let card = NSRect(x: host.bounds.midX - width / 2, y: 0, width: width, height: host.bounds.height).insetBy(dx: padding, dy: 0)
            for (index, editor) in editors.enumerated() {
                var found = violations(latest[index], expected: lines?[editor.id], card: card)
                if index + 1 < editors.count {
                    let bottom = latest[index].map { $0.frame.maxY }.max()!, next = latest[index + 1].map { $0.frame.minY }.min()!
                    if next - bottom < 2 * padding - 1 { found.append("runs out of its card into \(editors[index + 1].id)") }
                }
<<<<<<< HEAD
                if let pictures {
                    let shown = latest[index].reduce(NSRect.null) { $0.union($1.frame) }
                    let area = NSRect(x: card.minX - padding, y: shown.minY - 30, width: width, height: shown.height + 60).intersection(host.bounds).integral
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: area)!
                    host.cacheDisplay(in: area, to: bitmap)
                    let name = [activeGame, editor.id, state, localization.language.rawValue, String(Int(width))].joined(separator: "-")
                    try! bitmap.representation(using: .png, properties: [:])!
                        .write(to: URL(fileURLWithPath: pictures).appendingPathComponent(name + ".png"))
                }
=======
>>>>>>> fix/2281-compact-pack-editors
                layoutViolations += found.map { "\(editor.id), \(state), \(localization.language.rawValue), \(Int(width)): \($0)" }
            }
        }
        for language in TrainerPresentationLanguage.allCases {
            changeLanguage(language)
            for width: CGFloat in [760, 843, 963] { check(TrainerPackView(model: model), width: width, lines: lines) }
            check(VStack(spacing: 0) { ForEach(editors) { TrainerPackChoiceEditor(model: model, editor: $0) } }, width: 560, lines: nil)
        }
    }

<<<<<<< HEAD
    /// The folder for a picture of every checked editor. With it, violations are listed and the run goes on.
    private var pictures: String? { ProcessInfo.processInfo.environment["MGT_LAYOUT_PICTURES"] }

    /// One run on the hosted Mac is expensive, so it reports the violations of every editor, state and width.
    func reportLayouts() {
        if pictures != nil {
            print("LAYOUT \(activeGame): \(layoutViolations.count) violations")
            layoutViolations.forEach { print("LAYOUT \(activeGame), \($0)") }
            layoutViolations = []
        }
=======
    /// One run on the hosted Mac is expensive, so it reports the violations of every editor, state and width.
    func reportLayouts() {
>>>>>>> fix/2281-compact-pack-editors
        if !layoutViolations.isEmpty { fail("\(layoutViolations.count) editor layout violations\n" + layoutViolations.joined(separator: "\n")) }
    }
}

/// Owner assertions stay in their source modules. The fixture driver provides
/// a registry of the actual checked-out pack owners to this executable only.
@MainActor protocol MountedPackParityOwner {
    static func prepareDefaults(_ defaults: UserDefaults)
    static func run(_ journey: MountedPackParity) throws
}

extension MountedPackParityOwner {
    static func prepareDefaults(_ defaults: UserDefaults) {}
}

struct MountedPackParityCase {
    let id: String
    let prepare: @MainActor (UserDefaults) -> Void
    let run: @MainActor (MountedPackParity) throws -> Void

    @MainActor init<Owner: MountedPackParityOwner>(_ id: String, owner: Owner.Type) {
        self.id = id
        prepare = Owner.prepareDefaults
        run = Owner.run
    }
}

@main
struct FourPackParityJourney {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw CocoaError(.fileReadUnknown) }
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        let allCases = MountedPackParityRegistry.cases
        let scope = CommandLine.arguments[2]
        let home = URL(fileURLWithPath: CommandLine.arguments[1])
        if scope == "upgrade" {
            try ReleasedDataUpgrade.run(home: home, ids: allCases.map(\.id))
            print("stage5_pack_parity_scope_ok_upgrade")
            return
        }
        let cases = scope == "all" ? allCases : allCases.filter { $0.id == scope }
        guard !cases.isEmpty else { throw CocoaError(.fileReadUnknown) }
        let expected = Set(cases.map(\.id))
        let defaults = InMemoryDefaults()
        for entry in cases { entry.prepare(defaults) }
        let journey = MountedPackParity(home: home, defaults: defaults)
        journey.start(expected: expected)
        for entry in cases {
            journey.changeLanguage(.en)
            journey.select(entry.id)
            journey.mark("journey begins")
            try entry.run(journey)
            journey.reportLayouts()
            journey.mark("journey ended")
            print("stage5_pack_parity_ok \(entry.id)")
        }
        journey.finish(expected: expected)
        print("stage5_pack_parity_scope_ok_\(scope)")
    }
}
