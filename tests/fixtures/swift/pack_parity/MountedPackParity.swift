import AppKit
import Foundation
import SwiftUI
import Synchronization
import TrainerCore

/// Core-only shared native mount. Each game supplies its own assertions and
/// actual isolated fixtures, not a second frontend or a fabricated readback.
@MainActor
final class MountedPackParity {
    let home: URL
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

    private struct Shell: View {
        let application: TrainerApplicationCoordinator
        @State private var preferred = true
        @State private var room = TrainerSidebarRoom()

        var body: some View {
            TrainerGamePages(application: application,
                             sidebarVisible: TrainerSidebarRoom.sidebar($preferred, in: $room), room: $room)
        }
    }

    init(home: URL, defaults: InMemoryDefaults) {
        self.home = home
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        self.localization = localization
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        self.application = application
        let book = LogBook()
        logs = book
        library = TrainerPackLibrary(application: application) { book.lines.append($0) }
        let hosted = NSHostingView(rootView: Shell(application: application)
            .trainerTheme(.standard).environmentObject(localization))
        // Enforce the shell's real minimum width without recomputing intrinsic
        // and maximum window constraints on every Worker status tick.
        hosted.sizingOptions = .minSize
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

    func wait(_ message: String, timeout: TimeInterval = 10, layout view: NSView? = nil,
              details: (() -> String)? = nil, _ ready: () -> Bool) {
        mark(message)
        let target = view ?? host
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            target.layoutSubtreeIfNeeded()
            if ready() { return }
            let before = Date()
            _ = RunLoop.current.run(mode: .default, before: before.addingTimeInterval(0.01))
            if Date().timeIntervalSince(before) < 0.001 {
                target.layoutSubtreeIfNeeded()
                if ready() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            }
        } while Date() < deadline
        fail("timed out: \(message)" + (details.map { "\n" + $0() } ?? ""))
    }

    func context(_ id: String) -> TrainerPackContext {
        guard let context = application.context(id: id) as? TrainerPackContext else {
            fail("missing verified standalone context: \(id)")
        }
        return context
    }

    @discardableResult
    func select(_ id: String, revisiting: Bool = false) -> TrainerPackContext {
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
        wait("unique enabled native press \(id)", layout: root) { self.control(id, in: root).map { $0.enabled && $0.press() } == true }
    }

    private func collectDescendants<T: NSView>(_ type: T.Type, in root: NSView,
                                               into found: inout [T], matches: (T) -> Bool) {
        guard !root.isHidden, root.alphaValue > 0, root.layer.map({ $0.opacity > 0 }) ?? true else { return }
        if let matching = root as? T, matches(matching) { found.append(matching) }
        for subview in root.subviews { collectDescendants(type, in: subview, into: &found, matches: matches) }
    }

    private func descendants<T: NSView>(_ type: T.Type, in root: NSView, matches: (T) -> Bool) -> [T] {
        // Core keeps an unselected game's page mounted, but transparent.
        guard !root.isHiddenOrHasHiddenAncestor else { return [] }
        var found: [T] = []
        collectDescendants(type, in: root, into: &found, matches: matches)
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
        wait("editable native field \(id)", layout: root) { self.field(id, in: root, showing: showing)?.isEnabled == true }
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
        popup(id, in: root)?.openedItems.flatMap { [$0] + ($0.submenu?.items ?? []) }.filter { $0.representedObject != nil } ?? []
    }

    func picked(_ id: String, in root: NSView? = nil) -> String? {
        (popup(id, in: root)?.cell as? NSPopUpButtonCell)?.menuItem?.title
    }

    func pick(_ option: String, in id: String, root: NSView? = nil) {
        // The model settles with its report. AppKit gets the new menu when SwiftUI updates.
        var ready: NSMenuItem?
        wait("enabled native choice \(option) in \(id)", layout: root) {
            guard self.popup(id, in: root)?.isEnabled == true else { return false }
            ready = self.options(id, in: root).first { $0.choiceID == option && $0.isEnabled }
            return ready != nil
        }
        guard let item = ready, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            fail("could not pick \(option) in \(id)")
        }
    }

    func changeLanguage(_ language: TrainerPresentationLanguage) {
        localization.language = language
        host.layoutSubtreeIfNeeded()
    }

    private func layoutLocalization(_ language: TrainerPresentationLanguage) -> TrainerLocalizationStore {
        let store = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: language)
        for context in application.contexts {
            let prefix = context.identity.presentationKeyPrefix
            guard !prefix.isEmpty else { continue }
            store.registerModulePresentation(prefix: prefix) { [localization] key, arguments, lang in
                localization.string(key, arguments: arguments, language: lang)
            }
        }
        return store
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
        for context in contexts { checkDefaultShortcuts(context.model, id: context.id) }
    }

    /// Core alone orders the default shortcuts, by the declared page. A released pack may still declare
    /// an order of its own, which Core admits and ignores.
    private func checkDefaultShortcuts(_ model: TrainerPackModel, id: String) {
        let workbench = model.workbench, declared = workbench.shortcuts
        // Only a run of released packs has no owners.
        if !MountedPackParityRegistry.cases.isEmpty {
            require(declared?.slots == nil && declared?.storageVersion == nil && declared?.actionPrefix == nil,
                    "\(id) declares a shortcut order or its old storage")
        }
        var order: [String] = []
        for row in workbench.rows {
            if row.kind == .speed { order += ["decreaseGameSpeed", "increaseGameSpeed"] } else if row.shortcut { order.append(row.id) }
            if let paired = row.pairedAction, paired.shortcut { order.append(paired.id) }
        }
        if workbench.session.disableAll != nil { order.append("disableAll") }
        let actual = model.shortcuts.entries.map { $0.action.rawValue }
        require(actual == order, "\(id) shortcuts \(actual) do not follow the page \(order)")
        let dedicated = ["decreaseGameSpeed": TrainerHotkeyLayout.decreaseSpeedChord,
                         "increaseGameSpeed": TrainerHotkeyLayout.increaseSpeedChord,
                         "disableAll": TrainerHotkeyLayout.disableAllChord]
        var next = 0
        for action in order {
            var expected = dedicated[action]
            if expected == nil {
                expected = HotkeyChord.defaultShortcut(index: next)
                next += 1
            }
            let chord = model.shortcuts.store.chord(.init(rawValue: action))
            require(chord == expected, "\(id) \(action) starts with \(chord.displayText), not \(expected?.displayText ?? "a key")")
        }
    }

    /// The combined installation exercises what separate owner journeys
    /// cannot: independently admitted actual Workers and retained native pages.
    func checkCoInstalled(ids: [String]) {
        var probes: [String: GamePackWorkbench.Row] = [:]
        var expected: [String: BackendValue] = [:]
        let posix = Locale(identifier: "en_US_POSIX")

        func agrees(_ actual: BackendValue?, with value: BackendValue) -> Bool {
            if let number = value.number { return actual?.number == number }
            return actual == value
        }

        /// Probe only state-bearing, available offline intent; never invent a
        /// mutable feature for an offline-only or read-only pack.
        func alternative(_ row: GamePackWorkbench.Row, model: TrainerPackModel,
                         current: BackendValue, occupied: [BackendValue]) -> BackendValue? {
            switch row.kind {
            case .speed:
                guard let speed = current.number else { return nil }
                let field = row.speedField, bounds = field.encodedBounds
                let samples = occupied.count + 2
                let spacing = field.step.map { NSDecimalNumber(decimal: $0).doubleValue / 100 }
                    ?? (bounds.upperBound - bounds.lowerBound) / Double(samples)
                let nearby: [Double] = (1...samples).map { speed + Double($0) * 0.25 }
                let grid: [Double] = (0...samples).map { bounds.lowerBound + Double($0) * spacing }
                let candidates = (nearby + grid + [bounds.upperBound]).compactMap { row.speedGesture($0) }.filter { $0 != speed }
                let used = occupied.compactMap(\.number)
                return (candidates.first(where: { !used.contains($0) }) ?? candidates.first).map { BackendValue(number: $0) }
            case .toggle:
                if case .bool(let enabled) = current { return .bool(!enabled) }
                return nil
            case .select:
                return model.choices(row.id).first { $0.isEnabled && current != .string($0.id) }.map { .string($0.id) }
            case .percent(let percent):
                let field = percent.field
                let lower = field.bounds.lowerBound, upper = field.bounds.upperBound
                let middle = lower + (field.step ?? (upper - lower) / 2)
                for points in [lower, middle, upper] {
                    if let value = try? field.parse(points.description, locale: posix), value != current.number {
                        return BackendValue(number: value)
                    }
                }
                return nil
            case .action:
                return nil
            }
        }

        // Each actual page owns a retained native scroll viewport. Logical
        // selection changes before SwiftUI renders the new page, and the old
        // viewport hides on the next main-queue turn. Common control IDs
        // are not enough to identify the selected native owner in that gap.
        var viewports: [String: NSScrollView] = [:]
        func nativeViewports(in node: NSView) -> [NSScrollView] {
            if let probe = node as? TrainerSectionViewportProbe.Probe, probe.owner != nil,
               let scroll = probe.enclosingScrollView, scroll.window === window {
                return [scroll]
            }
            return node.subviews.flatMap { nativeViewports(in: $0) }
        }
        func selectedViewport(_ id: String) -> NSScrollView {
            var selected: NSScrollView?
            wait("selected native viewport belongs to \(id)") {
                let mounted = nativeViewports(in: host)
                guard mounted.count == application.mountedGameIDs.count else { return false }
                let target: NSScrollView
                if let retained = viewports[id] {
                    guard mounted.contains(where: { $0 === retained }) else { return false }
                    target = retained
                } else {
                    let unassigned = mounted.filter { scroll in !viewports.values.contains(where: { $0 === scroll }) }
                    guard unassigned.count == 1 else { return false }
                    target = unassigned[0]
                }
                guard !target.isHiddenOrHasHiddenAncestor,
                      mounted.allSatisfy({ $0 === target || $0.isHiddenOrHasHiddenAncestor }) else { return false }
                selected = target
                return true
            }
            let owner = selected!
            viewports[id] = owner
            return owner
        }

        guard let first = application.selectedGameID, ids.contains(first) else { fail("no initial mounted game") }
        // Associate the automatically mounted first page before opening a
        // second one so every subsequent native viewport has one exact owner.
        for id in [first] + ids.filter({ $0 != first }) {
            let model = select(id).model
            _ = selectedViewport(id)
            require(!model.connected, "isolated installation unexpectedly attached a game")
            // Prefer the common speed field when present, otherwise one
            // available durable setting with a legal different value.
            let rows = model.workbench.rows
            let candidates = rows.filter { $0.kind == .speed } + rows.filter { $0.kind != .speed }
            for row in candidates {
                guard model.commands.rule(for: row.action.request(connected: false).command)?.supportsOfflineIntent == true else { continue }
                guard model.unavailableReason(row) == nil,
                      let value = model.state?.controls[row.id]?.value,
                      alternative(row, model: model, current: value, occupied: []) != nil else {
                    if row.kind == .speed { fail("declared offline speed is not editable") }
                    continue
                }
                probes[id] = row
                expected[id] = value
                break
            }
        }
        let contexts = Dictionary(uniqueKeysWithValues: ids.map { ($0, context($0)) })
        let lifecycles = contexts.mapValues { $0.session.lifecycleID }
        require(Set(contexts.values.map { $0.identity.presentationKeyPrefix }).count == ids.count,
                "co-installed packs share a presentation namespace")

        func checkIsolation() {
            for (id, value) in contexts {
                require(context(id) === value && lifecycles[id] == value.session.lifecycleID,
                        "co-installed \(id) recreated its context or Worker")
                require(!value.model.connected, "co-installed \(id) unexpectedly attached a game")
                if let row = probes[id], let wanted = expected[id] {
                    require(agrees(value.model.state?.controls[row.id]?.value, with: wanted),
                            "co-installed \(id) received another game's setting")
                }
            }
        }

        // Every pack inherits it from Core: work that settles redraws no
        // sidebar, and reaches another control only with something new for it.
        func expectQuiet(_ id: String, besides changed: GamePackWorkbench.Row? = nil) -> (String) -> Void {
            struct Shown: Equatable { let value: BackendValue?, reason: TrainerTextToken?, generation: UInt64 }
            final class Drawn { var games: [String] = [] }
            func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            settle()
            let game = contexts[id]!, model = game.model
            let rows = model.workbench.rows.filter {
                guard let changed else { return true }
                return $0 != changed && changed.options?.contains($0) != true && $0.options?.contains(changed) != true
            }
            func shown(_ row: GamePackWorkbench.Row) -> Shown {
                Shown(value: model.reading(row.id), reason: model.unavailableReason(row), generation: model.controlGeneration(row.id))
            }
            let told = Mutex(Set<String>()), sidebar = "the issues below the sections", drawn = Drawn()
            let issuesBefore = game.feedback.issues
            let statusBefore = model.connectionStatus
            let detailBefore = model.connectionDetailText
            let cardBefore = game.connectionStatusCard(onLaunch: model.launchActionFromHost).reading
            let before = rows.map { row in
                withObservationTracking { shown(row) } onChange: { told.withLock { _ = $0.insert(row.id) } }
            }
            withObservationTracking {
                _ = TrainerHostSidebarSectionStack(feedback: game.feedback, diagnostics: game.services.diagnostics) { EmptyView() }.body
            } onChange: { told.withLock { _ = $0.insert(sidebar) } }
            let sinks = contexts.map { other in other.value.objectWillChange.sink { drawn.games.append(other.key) } }
            return { work in
                settle()
                withExtendedLifetime(sinks) {}
                let told = told.withLock { $0 }
                let idle = zip(rows, before).filter { told.contains($0.0.id) && shown($0.0) == $0.1 }.map(\.0.id)
                let issuesAfter = game.feedback.issues
                self.require(issuesAfter == game.feedback.currentIssues,
                             "\(id): \(work) left a stale issue projection")
                let sameConnection = model.connectionStatus == statusBefore && model.connectionDetailText == detailBefore
                    && game.connectionStatusCard(onLaunch: model.launchActionFromHost).reading == cardBefore
                self.require(drawn.games.isEmpty && sameConnection && !told.contains(sidebar) && issuesAfter == issuesBefore,
                             "\(id): \(work) unexpectedly redrew the sidebar of \(drawn.games); issues \(issuesBefore) -> \(issuesAfter), "
                             + "error \(game.session.currentStatus.errorText); issue observer: \(told.contains(sidebar)); "
                             + "connection reading unchanged: \(sameConnection)")
                self.require(idle.isEmpty, "\(id): \(work) redrew controls that show the same: \(idle)")
            }
        }

        func numericField(_ row: GamePackWorkbench.Row, value: BackendValue) -> (String, String)? {
            guard let number = value.number else { return nil }
            switch row.kind {
            case .speed: return ("trainer.speed.\(row.id).field", row.speedField.editable(number))
            case .percent(let percent): return ("trainer.percent.\(row.id).field", percent.field.editable(number))
            default: return nil
            }
        }

        for id in ids {
            guard let row = probes[id], let current = expected[id] else { continue }
            let model = select(id, revisiting: true).model
            let page = selectedViewport(id)
            guard let target = alternative(row, model: model, current: current, occupied: Array(expected.values)) else {
                fail("co-installed probe lost its available alternative")
            }
            let quiet = expectQuiet(id, besides: row)
            // Use actual controls on the selected page, with the real Worker.
            if let (fieldID, text) = numericField(row, value: target) {
                type(text, in: fieldID, root: page)
            } else if row.kind == .toggle {
                let option = model.workbench.rows.contains { $0.options?.contains(row) == true }
                press((option ? "trainer.option." : "trainer.toggle.") + row.id, in: page)
            } else if case .string(let choice) = target {
                pick(choice, in: "trainer.select." + row.id, root: page)
            } else {
                fail("co-installed probe has no declared control")
            }
            wait("independent desired setting acknowledged \(row.id): \(current) -> \(target)", details: {
                ids.compactMap { owner in
                    guard let probe = probes[owner], let context = contexts[owner] else { return nil }
                    return "\(owner).\(probe.id) = \(String(describing: context.model.state?.controls[probe.id]?.value)), busy=\(context.model.status.busy)"
                }.joined(separator: "\n")
            }) {
                agrees(model.state?.controls[row.id]?.value, with: target) && !model.status.busy
            }
            expected[id] = target
            quiet("the setting \(row.id)")
            checkIsolation()
        }

        // A fresh real Worker receipt on every re-entry, including packs
        // with no editable field, cannot be satisfied by a retained UI value.
        for id in ids {
            let model = select(id, revisiting: true).model
            let page = selectedViewport(id)
            let observation = model.workbench.session.passiveRefresh ?? model.workbench.session.refresh
            func read() {
                var accepted = false
                var completed: Bool?
                model.send(observation, operation: "host.refreshStatus", interaction: .observation,
                           announceSuccess: false, reply: { reply in
                    accepted = reply.gameID == id && model.acceptsWorkbenchReceipt(reply)
                }, completion: { completed = $0 })
                wait("fresh isolated Worker receipt") { completed != nil && !model.status.busy }
                require(completed == true && accepted, "fresh receipt did not belong to \(id)")
            }
            // This command can describe an absent game differently than the
            // first scan did, so only its second answer is the same report.
            read()
            let quiet = expectQuiet(id)
            read()
            quiet("the same report again")
            checkIsolation()
            if let row = probes[id], let target = expected[id], let (fieldID, text) = numericField(row, value: target) {
                wait("retained page shows its own setting") { self.field(fieldID, in: page)?.stringValue == text }
            }
        }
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

extension MountedPackParity {
    func checkSaveQuitVeto(_ context: TrainerPackContext,
                           first: TrainerSaveEditorModel, firstWindow: NSWindow, row a: TrainerSaveEditorRow,
                           later: TrainerSaveEditorModel, laterWindow: NSWindow, otherRow b: TrainerSaveEditorRow) {
        first.updateTextDraft("first unsent draft", row: a, workspace: first.workspaceID)
        later.updateTextDraft("second unsent draft", row: b, workspace: later.workspaceID)
        func vote(_ key: String, editor: TrainerSaveEditorModel, window: NSWindow) {
            wait("native close vote for " + key) { editor.confirmingClose }
            answer("host.saveEditor.discardPrompt." + key, on: window)
        }
        firstWindow.performClose(nil)
        wait("first existing native close question") { first.confirmingClose }
        var unanimous: Bool?
        context.toolWindows.approveApplicationClose(keeping: [:]) { unanimous = $0 != nil }
        vote("discard", editor: first, window: firstWindow)
        vote("keep", editor: later, window: laterWindow)
        wait("later veto leaves both native windows") { unanimous == false && !first.confirmingClose && !later.confirmingClose }
        require(firstWindow.isVisible && laterWindow.isVisible && first.textDraft(a) == "first unsent draft"
                        && later.textDraft(b) == "second unsent draft",
                        "one approval or later veto discarded an unapproved physical document")
        firstWindow.performClose(nil)
        vote("discard", editor: first, window: firstWindow)
        wait("explicit first close releases workspace") { first.workspaceID == nil && !firstWindow.isVisible && !context.session.currentStatus.busy }
        laterWindow.performClose(nil)
        vote("discard", editor: later, window: laterWindow)
        wait("explicit second close releases workspace") { later.workspaceID == nil && !laterWindow.isVisible && !context.session.currentStatus.busy }
    }

    func pressSaveControl(_ key: String, in root: NSView, role: String = "AXButton") {
        let title = localization.string(key)
        wait("native Save control " + title, layout: root) {
            namedNativeControl(root, role: role, name: title)?.enabled == true
        }
        require(namedNativeControl(root, role: role, name: title)?.press() == true, "could not press " + title)
    }
    func saveTextEditor(_ title: String, in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.accessibilityIdentifier() == title { return text }
        return view.subviews.lazy.compactMap { self.saveTextEditor(title, in: $0) }.first
    }
    func typeSaveDraft(_ text: String, into field: NSTextView, in window: NSWindow) {
        require(window.makeFirstResponder(field), "could not focus actual typed Save editor")
        field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    }
    func checkTypedSaveCancellation(_ context: TrainerPackContext, save: TrainerSaveEditorModel,
                                    tool: NSWindow, appendable: TrainerSaveEditorRow) {
        save.detail(appendable.id, baseline: appendable.baselineGeneration)
        wait("native Advanced typed editor mounted") { tool.attachedSheet?.contentView != nil && save.editingRow?.id == appendable.id }
        let sheet = tool.attachedSheet!, sheetRoot = sheet.contentView!
        wait("the actual typed text view") { saveTextEditor(appendable.name, in: sheetRoot) != nil }
        let invalid = saveTextEditor(appendable.name, in: sheetRoot)!
        typeSaveDraft("invalid JSON draft", into: invalid, in: sheet)
        let selection = NSRange(location: 3, length: 4)
        invalid.setSelectedRange(selection)
        wait("native sheet protects its unsent draft") { save.hasUnsavedDrafts }
        var quitApproved: Bool?
        context.toolWindows.approveApplicationClose(keeping: [:]) { quitApproved = $0 != nil }
        wait("close approval requires a typed-draft decision") {
            save.confirmingClose && sheet.attachedSheet?.isVisible == true
        }
        let discardAlert = sheet.attachedSheet!
        require(discardAlert.defaultButtonCell?.title != localization.string("host.saveEditor.discardPrompt.discard"),
                "Discard Changes became the native default")
        FixtureSheetGesture.returnKey.send(toSheetOf: sheet)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        require(sheet.attachedSheet === discardAlert && save.confirmingClose && quitApproved == nil,
                "Return silently resolved the unsaved-document decision")
        FixtureSheetGesture.escape.send(toSheetOf: sheet)
        wait("quit refusal keeps original native typed sheet and draft") {
            quitApproved == false && !save.confirmingClose && tool.attachedSheet === sheet &&
                sheet.firstResponder === invalid && invalid.selectedRange() == selection && invalid.string == "invalid JSON draft"
        }
        pressSaveControl("host.done", in: sheetRoot)
        wait("invalid JSON cannot stage a physical table") {
            save.failures[.entry(appendable.byteID)] != nil && tool.attachedSheet === sheet && save.review.count == 0
        }
        pressSaveControl("host.cancel", in: sheetRoot)
        wait("native Cancel discards invalid draft") {
            tool.attachedSheet == nil && !save.hasUnsavedDrafts && !save.busy && save.failures[.entry(appendable.byteID)] == nil
        }
    }

    static func checkSpeedDraft(_ text: String, field: NSTextField, host: NSView, window: NSWindow,
                                frames: () -> [NSRect], unchanged: () -> Bool) {
        let resting = frames()
        precondition(window.makeFirstResponder(field))
        let draft = field.currentEditor() as! NSTextView
        draft.insertText(text, replacementRange: NSRange(location: 0, length: draft.string.utf16.count))
        precondition(draft.string == text && unchanged() &&
            ceil((text as NSString).size(withAttributes: [.font: draft.font!]).width) <= draft.visibleRect.width,
            "local speed draft clipped or dispatched")
        let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
        let editing = frames()
        precondition(resting.count == 3 && editing.count == resting.count && zip(resting, editing).allSatisfy { idle, live in
            !idle.isEmpty && !live.isEmpty && idle.minX >= bounds.minX - 1 && idle.maxX <= bounds.maxX + 1
                && abs(idle.minX - live.minX) <= 1 && abs(idle.minY - live.minY) <= 1
                && abs(idle.width - live.width) <= 1 && abs(idle.height - live.height) <= 1
        }, "speed editing displaced its slider or neighboring feature")
        draft.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    /// Run before every current-source owner, even if its own journey checks only game-specific controls.
    func checkStandardPackBaseline(_ context: TrainerPackContext) {
        let model = context.model, identity = context.identity, appearance = identity.presentation()
        for scale: CGFloat in [1, 2] {
            let icon = appearance.sidebarIcon(displayScale: scale)
            require(icon?.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil,
                    "sidebar icon cannot be decoded at scale \(scale)")
        }
        let theme = TrainerTheme.standard
        func headerHeight(_ width: CGFloat, localization: TrainerLocalizationStore) -> CGFloat {
            let card = TrainerSidebarCard(descriptor: identity.descriptor, presentation: appearance,
                statusIndicator: TrainerGameStatusIndicator(context: context), selected: false) { EmptyView() }
                .frame(width: width).trainerTheme(theme).environmentObject(localization)
            return NSHostingView(rootView: card).fittingSize.height
        }
        for language in TrainerPresentationLanguage.allCases {
            let store = layoutLocalization(language)
            let wide = headerHeight(theme.sidebarWidth * 2, localization: store)
            require(wide > 0 && headerHeight(theme.sidebarWidth - 2 * theme.sidebarPadding, localization: store) == wide,
                    "sidebar header wraps at product width in \(language)")
            guard let search = context.resolvedWorkbenchSearch(localization: store) else {
                fail("missing workbench search")
            }
            let actions = context.managementGroups(localization: store).flatMap(\.actions).map(\.id)
            require(actions.contains("diagnostics"), "missing diagnostics in management")
            Self.checkManagementSearch(search, context: context, localization: store,
                                       alternate: language == .en ? .zhCN : .en, expected: actions)
        }

        let prior = model.management.diagnosticReport
        model.management.diagnosticReport = nil
        model.runDiagnostics()
        wait("fresh diagnostic report") { !context.session.currentStatus.busy && !model.management.checks.isEmpty }
        model.management.diagnosticReport = prior

        func checkSpeed(_ factor: Double) -> Bool {
            let speed = model.state?.controls["gameSpeed"]
            return !context.session.currentStatus.busy && !model.connected && speed?.value?.number == factor &&
                speed?.readback?.kind == .setting && speed?.readback?.value == nil
        }
        guard let initial = model.state?.controls["gameSpeed"]?.value?.number, checkSpeed(initial) else {
            fail("initial offline speed must report only its saved setting")
        }
        guard let row = model.workbench.rows.first(where: { $0.id == "gameSpeed" }) else { fail("no speed row") }
        let field = row.speedField
        let choices = [1.5, 1, field.encodedBounds.lowerBound, field.encodedBounds.upperBound]
        guard let target = choices.first(where: {
            $0 != initial && (try? field.parse(field.editable($0), locale: Locale(identifier: "en_US_POSIX"))) == $0
        }) else { fail("no editable alternative speed") }
        for factor in [target, initial] {
            let percent = field.editable(factor)
            type(percent, in: "trainer.speed.gameSpeed.field")
            wait("offline speed \(percent)% saved without reporting a live effect") { checkSpeed(factor) }
        }
    }

    /// Check the production Pack page, not a substitute row: even a saved
    /// 16-character shortcut must fit the smallest supported native viewport.
    func checkNarrowControls(_ model: TrainerPackModel) {
        let originalSize = host.bounds.size, expanded = model.expandedSections.members
        let originalProfile = model.shortcuts.store.payload()
        let originalLanguage = localization.language
        model.expandedSections.members = Set(model.workbench.sections.map(\.id))

        let optionIDs = model.workbench.rows.compactMap { row -> String? in
            guard let picker = row.options?.last else { return nil }
            return "trainer.select." + picker.id
        }
        let speedID = "trainer.speed.gameSpeed.field"
        wait("real workbench controls mounted") {
            self.field(speedID)?.enclosingScrollView != nil
                && optionIDs.allSatisfy { self.popup($0) != nil }
                && self.window.contentMinSize.width > 0
        }
        let initialViewport = field(speedID)!.enclosingScrollView!
        let initialScroll = initialViewport.contentView.bounds.origin
        let regularViewportSize = initialViewport.bounds.size
        let minimum = window.contentMinSize.width
        require(minimum <= 720, "workbench minimum does not fit half a laptop desktop")

        var profile = originalProfile
        let editable = model.shortcuts.entries.filter { !model.shortcuts.isFixed($0) }
        var shortcutOwners: [String: String] = [:]
        for (index, entry) in editable.enumerated() {
            // Each real badge identifies its owner in geometry errors.
            let longLabel = String(repeating: "界", count: 15) + String(UnicodeScalar(0x4e00 + index)!)
            var values = model.shortcuts.store.chord(entry.action).payload
            values["keyLabel"] = longLabel
            guard let chord = HotkeyChord(payload: values) else { fail("test shortcut is not a legal saved chord") }
            profile[entry.action.rawValue] = chord.payload
            shortcutOwners[chord.displayText] = entry.action.rawValue
        }
        require(!editable.isEmpty && model.shortcuts.applyProfile(profile) == .applied, "cannot load legal long shortcuts")
        model.shortcutsChanged()
        func savedShortcutsIntact() -> Bool {
            editable.allSatisfy {
                guard let text = model.shortcutText($0.action.rawValue) else { return false }
                return shortcutOwners[text] == $0.action.rawValue
            }
        }
        require(savedShortcutsIntact(), "saved shortcuts did not reach the real workbench")
        // Both speed shortcuts are shown by every real Pack. The witnesses
        // follow their respective drawn badges rather than guessing an offset.
        let speedOwners: Set<String> = ["decreaseGameSpeed", "increaseGameSpeed"]
        require(speedOwners.isSubset(of: Set(shortcutOwners.values)), "missing real speed shortcuts")

        func receivesClicks(_ control: NSView) -> Bool {
            let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: host.superview)
            guard let hit = host.hitTest(point) else { return false }
            return hit === control || hit.isDescendant(of: control)
        }
        for language in TrainerPresentationLanguage.allCases {
            // A language change and a width transition are separate operations.
            // Test the actual native identities over the latter in both languages.
            changeLanguage(language)
            wait("regular workbench controls in " + language.rawValue, details: {
                "expected viewport: \(regularViewportSize), actual: \(String(describing: self.field(speedID)?.enclosingScrollView?.bounds.size))"
            }) {
                guard let viewport = self.field(speedID)?.enclosingScrollView else { return false }
                return abs(viewport.bounds.width - regularViewportSize.width) <= 1
                    && abs(viewport.bounds.height - regularViewportSize.height) <= 1
                    && optionIDs.allSatisfy { self.popup($0) != nil }
            }
            require(savedShortcutsIntact(), "language change lost saved shortcuts")
            let speed = field(speedID)!
            let viewport = speed.enclosingScrollView!, clip = viewport.contentView
            let retainedPickers = optionIDs.map { popup($0)! }
            func retained() -> Bool {
                field(speedID) === speed && speed.enclosingScrollView === viewport
                    && zip(optionIDs, retainedPickers).allSatisfy { popup($0.0) === $0.1 }
            }
            window.setContentSize(NSSize(width: minimum, height: 430))
            wait("real narrow viewport in " + language.rawValue, details: {
                "window: \(self.host.bounds.width) / \(minimum), document: \(clip.documentRect.width), clip: \(clip.bounds.width), horizontal: \(viewport.hasHorizontalScroller), native identity: \(retained())"
            }) {
                abs(self.host.bounds.width - minimum) < 1 && viewport.documentView != nil
                    && !viewport.hasHorizontalScroller && abs(clip.documentRect.width - clip.bounds.width) <= 1
                    && retained()
            }
            // After a language or width change, SwiftUI can restore its
            // scroll anchor asynchronously. Reveal the current rendered badge
            // (or the real speed field until its badges are exposed), not an
            // assumed offset captured before the page finishes reflowing.
            func center(_ screenRect: NSRect) {
                let rect = clip.convert(self.window.convertFromScreen(screenRect), from: nil)
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: rect.midY - clip.bounds.height / 2))
                viewport.reflectScrolledClipView(clip)
            }
            func speedFrame() -> NSRect { self.window.convertToScreen(speed.convert(speed.bounds, to: nil)) }
            center(speedFrame())
            var overflow: [(String, NSRect)] = [], nativeCount = 0, accessibilityCount = 0
            var screen = NSRect.zero, badgeFrames: [(String, NSRect)] = []
            var witnessedSpeedOwners: Set<String> = []
            wait("real narrow controls in " + language.rawValue, details: {
                "screen clip: \(screen), scroll: \(clip.bounds.origin), speed field: \(speedFrame()), native controls: \(nativeCount), accessibility nodes: \(accessibilityCount), badge frames: \(badgeFrames), witnessed speed badges: \(witnessedSpeedOwners), saved chords intact: \(savedShortcutsIntact()), overflow: \(overflow)"
            }) {
                screen = self.window.convertToScreen(clip.convert(clip.bounds, to: nil))
                let document = viewport.documentView!
                let controls = self.descendants(NSControl.self, in: document) {
                    $0 is NSPopUpButton || $0 is NSTextField
                }
                nativeCount = controls.count
                func outside(_ frame: NSRect) -> Bool {
                    !frame.isEmpty && (frame.minX < screen.minX - 1 || frame.maxX > screen.maxX + 1)
                }
                overflow = controls.compactMap {
                    let frame = self.window.convertToScreen($0.convert($0.bounds, to: nil))
                    return outside(frame) ? ($0.accessibilityIdentifier(), frame) : nil
                }
                // SwiftUI owns the AX hierarchy at the hosting root, not at its
                // AppKit scroll document. Inspect real drawn labels from that
                // same root used by our other native Pack journeys.
                let accessibility = nativeAccessibilityControls(self.host)
                accessibilityCount = accessibility.count
                badgeFrames = accessibility.compactMap {
                    guard $0.role == "AXButton", let owner = shortcutOwners[$0.text ?? ""],
                          $0.identifier == "trainer.shortcut.badge." + owner, !$0.frame.isEmpty else { return nil }
                    return (owner, $0.frame)
                }
                overflow += badgeFrames.compactMap { outside($0.1) ? ("shortcut " + $0.0, $0.1) : nil }
                overflow += accessibility.compactMap {
                    let frame = $0.frame
                    guard let id = $0.identifier, id.hasPrefix("trainer.action.") || id.hasPrefix("trainer.toggle.")
                        || id.hasPrefix("trainer.option.") || id.hasPrefix("trainer.lock.") || id.hasSuffix(".slider") else { return nil }
                    return outside(frame) ? (id, frame) : nil
                }
                let visible = badgeFrames.filter { screen.insetBy(dx: -1, dy: -1).contains($0.1) }.map { $0.0 }
                witnessedSpeedOwners.formUnion(speedOwners.intersection(visible))
                let remaining = speedOwners.subtracting(witnessedSpeedOwners)
                if !remaining.isEmpty && overflow.isEmpty {
                    // The visible witness must actually be inside the clip;
                    // merely reading a stored chord or an offscreen AX label is
                    // not enough. Re-select its current frame after reflow.
                    center(badgeFrames.first { remaining.contains($0.0) }?.1 ?? speedFrame())
                }
                return nativeCount > 0 && remaining.isEmpty && overflow.isEmpty
                    && retained() && savedShortcutsIntact()
            }

            for picker in retainedPickers where picker.isEnabled {
                picker.scrollToVisible(picker.bounds)
                wait("narrow option picker receives clicks") { receivesClicks(picker) }
            }
            speed.scrollToVisible(speed.bounds)
            wait("narrow speed editor receives clicks") { receivesClicks(speed) }
            require(window.makeFirstResponder(speed) && speed.currentEditor() is NSTextView,
                    "narrow speed editor cannot be edited")
            require(window.makeFirstResponder(nil), "cannot leave narrow speed editor")
            window.setContentSize(originalSize)
            wait("restored regular workbench retains native controls", details: {
                "expected viewport: \(regularViewportSize), actual: \(viewport.bounds.size), native identity: \(retained())"
            }) {
                self.host.bounds.size == originalSize && retained()
                    && abs(viewport.bounds.width - regularViewportSize.width) <= 1
                    && abs(viewport.bounds.height - regularViewportSize.height) <= 1
            }
        }

        if let paired = model.workbench.rows.first(where: { $0.pairedAction?.shortcut == true }),
           let action = paired.pairedAction {
            let id = "trainer.shortcut.badge." + action.id
            let originalSpeed = model.shortcutText("increaseGameSpeed")
            wait("the paired shortcut's native field") { self.field("trainer.percent." + paired.id + ".field") != nil }
            if let field = field("trainer.percent." + paired.id + ".field") { field.scrollToVisible(field.bounds) }
            wait("the paired action owns its shortcut badge") {
                self.control(id)?.role == "AXButton" && self.control(id)?.enabled == true
                    && self.control(id)?.text == model.shortcutText(action.id)
            }
            require(control("trainer.shortcut.badge." + paired.id) == nil, "the percentage field owns its paired action's shortcut")
            let originalBadgeWidth = control(id)!.frame.width
            press(id)
            wait("a paired shortcut records directly without changing its long badge width") {
                self.control(id)?.text == self.localization.localized("host.hotkeys.pressNew")
                    && abs((self.control(id)?.frame.width ?? 0) - originalBadgeWidth) < 1
            }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 105)!
            require(event.window === window, "the paired test key has no actual target window")
            NSApp.sendEvent(event)
            wait("the paired shortcut receives its own new chord") {
                model.shortcutText(action.id) == "F13" && self.control(id)?.text == "F13"
            }
            require(model.shortcutText("increaseGameSpeed") == originalSpeed, "a paired edit changed the speed shortcut")
        }
        require(model.shortcuts.applyProfile(originalProfile) == .applied, "cannot restore original shortcuts")
        model.shortcutsChanged()
        model.expandedSections.members = expanded
        changeLanguage(originalLanguage)
        let viewport = field(speedID)!.enclosingScrollView!
        viewport.contentView.scroll(to: initialScroll)
        viewport.reflectScrolledClipView(viewport.contentView)
    }

    /// Exercise the actual Pack declaration, section reveal and native scroll
    /// destination for a later metric rather than a synthetic search result.
    func checkGlobalSearchDestination(_ context: TrainerPackContext) {
        let model = context.model
        guard let section = model.workbench.sections.first(where: { section in
            section.groups.contains { if case .metrics(_, true, _) = $0 { return true }; return false }
        }), let metric = section.groups.flatMap({ group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, true, _) = group { return metrics }
            return []
        }).last(where: { $0.edit != nil && $0.style != .clock }),
        let catalog = context.resolvedWorkbenchSearch(localization: localization) else {
            fail("missing expandable search destination")
        }
        let expanded = model.expandedSections.members
        let title = localization.string(metric.title)
        let fieldID = switch metric.style {
        case .vital: title + ".current"
        case .count: title
        case .percent, .stat, .clock: "trainer.metric." + metric.id
        }
        let result = catalog.search(title, localization).first { $0.id == "control." + metric.id }
        require(result?.targetID == metric.id && result?.sectionID == section.id,
                "search omitted the actual declared metric destination")
        catalog.query.wrappedValue = title
        catalog.reveal(result!) { sectionID, control, fallback in
            context.navigation.navigate(to: sectionID, control: control, fallback: fallback)
        }
        wait("search opens and locates the late metric " + metric.id) {
            guard let field = self.field(fieldID), let clip = field.enclosingScrollView?.contentView else { return false }
            return context.navigation.selection == section.id && model.expandedSections.contains(section.id)
                && clip.bounds.minY > 150 && !field.visibleRect.isEmpty
        }
        require(catalog.query.wrappedValue.isEmpty, "search query remained after navigation")
        // The original field is hidden again when restoring the disclosure.
        // Observe the persistent viewport, not a disappearing native field.
        guard let clip = field(fieldID)?.enclosingScrollView?.contentView else { fail("search viewport disappeared") }
        model.expandedSections.members = expanded
        context.navigation.navigate(to: section.id)
        wait("section navigation returns after exact-control search") {
            clip.bounds.minY < 150
        }
    }

    static func checkManagementSearch(_ search: TrainerWorkbenchSearchCatalog, context: TrainerPackContext,
                                      localization: TrainerLocalizationStore, alternate: TrainerPresentationLanguage,
                                      expected: [String]) {
        let actions = context.managementGroups(localization: localization).flatMap(\.actions)
        let projected = search.search("", localization).filter { $0.sectionID == "management" }
        precondition(actions.map(\.id) == expected && projected.map(\.id) == expected.map { "management." + $0 })
        let baseline = context.model.state
        for (result, action) in zip(projected, actions) {
            precondition(result.title == action.title && result.icon == action.icon && result.canNavigate
                         && result.isAvailable == action.isEnabled
                         && result.unavailableReason == (action.isEnabled ? nil : action.searchUnavailableReason.map { localization.string($0) }))
            precondition(search.search(localization.string(action.searchTitleKey!, language: alternate), localization)
                .contains { $0.id == result.id })
            search.query.wrappedValue = result.title
            let group = context.managementGroups(localization: localization).first { $0.actions.contains(where: { $0.id == action.id }) }!
            let expectedTarget = group.pageTargetID(for: action.id)
            precondition(result.targetID == expectedTarget)
            search.reveal(result, navigate: { section, target, _ in precondition(section == "management" && target == expectedTarget) })
            precondition(search.query.wrappedValue.isEmpty && context.model.state == baseline && !context.session.currentStatus.busy)
        }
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

    /// Read fresh geometry for every sample. A full page can contain many
    /// editors, so resolve the visible native controls once per layout pass.
    private func drawn(_ editors: [GamePackWorkbench.ChoiceEditor], on page: NSView,
                       localization: TrainerLocalizationStore) -> [[Drawn]] {
        let theme = TrainerTheme.standard
        let fonts: [CGFloat: [NSAttributedString.Key: Any]] = [
            10: [.font: NSFont.systemFont(ofSize: 10)],
            11: [.font: NSFont.systemFont(ofSize: 11)],
            13: [.font: NSFont.systemFont(ofSize: 13)],
        ]
        func native(_ view: NSView) -> NSRect { view.superview!.convert(view.alignmentRect(forFrame: view.frame), to: page) }
        func shown(_ control: NativeAccessibilityControl) -> NSRect {
            page.convert(page.window!.convertFromScreen(control.frame), from: nil)
        }
        func width(_ text: String, _ size: CGFloat) -> CGFloat {
            ceil((text as NSString).size(withAttributes: fonts[size] ?? [.font: NSFont.systemFont(ofSize: size)]).width)
        }
        let actionIDs = Set(editors.flatMap(\.rows).map { "trainer.action." + $0.id })
        var buttons: [String: [NativeAccessibilityControl]] = [:]
        var texts: [(text: String, frame: NSRect)] = []
        for item in nativeAccessibilityControls(page) {
            if let id = item.identifier, actionIDs.contains(id) {
                buttons[id, default: []].append(item)
            }
            if item.role == "AXStaticText", let text = item.text, !text.isEmpty {
                texts.append((text, shown(item)))
            }
        }
        var menus: [String: [NSPopUpButton]] = [:]
        var fieldsByID: [String: [NSTextField]] = [:]
        var searches: [NSRect] = []
        if !page.isHiddenOrHasHiddenAncestor {
            func collectControls(in root: NSView) {
                guard !root.isHidden, root.alphaValue > 0, root.layer.map({ $0.opacity > 0 }) ?? true else { return }
                if let menu = root as? NSPopUpButton {
                    menus[menu.accessibilityIdentifier(), default: []].append(menu)
                } else if let field = root as? NSTextField {
                    let id = field.accessibilityIdentifier()
                    if !id.isEmpty { fieldsByID[id, default: []].append(field) }
                    if let placeholder = field.placeholderString, !placeholder.isEmpty, placeholder != id {
                        fieldsByID[placeholder, default: []].append(field)
                    }
                    if field.isEditable && !id.hasPrefix("trainer.") {
                        searches.append(native(field))
                    }
                }
                for subview in root.subviews { collectControls(in: subview) }
            }
            collectControls(in: page)
        }

        return editors.map { editor in
            var result: [Drawn] = []
            for input in editor.inputs {
                let id = "trainer.input." + input.id
                let choices = menus[id] ?? []
                if choices.count == 1, let menu = choices.first {
                    result.append(Drawn(name: input.id, frame: native(menu), needs: 144))
                } else {
                    let numbers = fieldsByID[id] ?? []
                    if numbers.count == 1, let number = numbers.first {
                        result.append(Drawn(name: input.id, frame: native(number), needs: theme.inlineFieldWidth))
                    }
                }
            }
            for row in editor.rows {
                for button in buttons["trainer.action." + row.id] ?? [] {
                    // Core lets a button's text shrink to 78%, and a tall button hold two lines of it.
                    let frame = shown(button), lines: CGFloat = frame.height > 32 ? 2 : 1
                    result.append(Drawn(name: row.id, frame: frame, needs: ceil(width(button.label ?? "", 13) * 0.78 / lines) + 8))
                }
            }
            // A caption can repeat the title, but only below it.
            let title = localization.string(editor.title)
            let heading = texts.filter { $0.text == title }.min { $0.frame.minY < $1.frame.minY }
            if let heading {
                result.append(Drawn(name: "title", frame: heading.frame, needs: width(title, 11)))
                let search = searches.min { abs($0.midY - heading.frame.midY) < abs($1.midY - heading.frame.midY) }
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
    }

    /// Check each mounted editor against its owner-declared line layout.
    private func violations(_ all: [Drawn], expected: [[String]], card: NSRect) -> [String] {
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
        if names != expected { found.append(text(names) + " instead of " + text(expected)) }
        for (index, item) in all.enumerated() {
            if item.frame.height < 10 || item.frame.width + 1 < item.needs { found.append("\(box(item)) is clipped, it needs \(Int(item.needs))") }
            if item.frame.minX < card.minX - 1 || item.frame.maxX > card.maxX + 1 { found.append("\(box(item)) leaves its card of \(Int(card.width))") }
            for other in all.dropFirst(index + 1) where item.frame.insetBy(dx: 1, dy: 1).intersects(other.frame.insetBy(dx: 1, dy: 1)) {
                found.append("\(box(item)) overlaps \(box(other))")
            }
        }
        return found
    }

    /// Every card of the pack shows the largest value its declaration allows with all its digits,
    /// and a computed reading without what single precision leaves behind.
    func checkMetricValues(_ source: TrainerPackModel) {
        let metrics = source.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, _, _) = group { return metrics.filter { $0.style != .clock } }
            return []
        }
        guard !metrics.isEmpty else { return }
        let model = TrainerPackModel(workbench: source.workbench, commands: source.commands, services: source.services)
        model.expandedSections.members = Set(source.workbench.sections.map(\.id))
        let store = layoutLocalization(.en), window = layoutWindow()
        let host = NSHostingView(rootView: page(model, width: 760, localization: store))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        /// A limit past any real number means the pack sets none.
        func largest(_ count: GamePackWorkbench.Count?) -> Double {
            count.map(\.maximum).flatMap { $0 <= 1e15 ? $0 : nil } ?? Double(Int32.max)
        }
        func check(_ name: String, _ value: (GamePackWorkbench.Metric) -> (reported: Double, shown: String)?,
                   maximum: (GamePackWorkbench.Metric) -> Double) {
            var controls: [String: Any] = [:], expected: [(id: String, text: String)] = []
            for metric in metrics {
                guard let value = value(metric) else { continue }
                var control: [String: Any] = ["value": value.reported]
                let title = store.string(metric.title)
                switch metric.style {
                case .vital:
                    expected.append((title + ".current", value.shown))
                    if let edit = metric.maximumEdit {
                        controls[edit.id] = ["value": maximum(metric)]
                        expected.append((title + ".maximum", BackendValue(number: maximum(metric)).numberText!))
                    } else { control["maximum"] = maximum(metric) }
                case .count: expected.append((title, value.shown))
                case .percent, .stat, .clock: expected.append(("trainer.metric." + metric.id, value.shown))
                }
                controls[metric.id] = control
            }
            var report: [String: Any] = ["connected": false, "controls": controls]
            if source.workbench.session.observedReadiness { report["connectionMode"] = "attachable" }
            model.applyBackendPayload([WorkbenchState.payloadKey: report])
            require(model.state?.controls.count == controls.count, "Core refused the report with \(name)")
            var missing: [String] = []
            wait("\(name) on every card", layout: host, details: { missing.joined(separator: "\n") }) {
                let fields = self.descendants(NSTextField.self, in: host) { _ in true }
                missing = expected.compactMap { id, text in
                    let matches = fields.filter { $0.accessibilityIdentifier() == id }
                    return matches.contains { showsEveryDigit($0, showing: text) } ? nil
                        : "\(id): \(text) not in full, shows \(matches.map { "\($0.stringValue) at \(Int($0.bounds.width))" })"
                }
                return missing.isEmpty
            }
        }
        check("the largest declared value", { metric in
            switch metric.edit?.bounds {
            case .percent(let percent)?:
                let largest = percent.field.encodedBounds.upperBound
                return (largest, percent.field.editable(largest))
            case .count(let count)?: return (largest(count), BackendValue(number: largest(count)).numberText!)
            case nil: return (largest(nil), BackendValue(number: largest(nil)).numberText!)
            }
        }, maximum: { largest($0.maximumEdit?.count) })
        check("a computed reading", { metric in
            switch metric.edit?.bounds {
            case .percent(let percent)?: return percent.field.unit == .factor ? (1.8499999046325684, "185") : (184.99997, "185")
            case .count(let count)?: return count.whole ? nil : (184.99997, "185")
            case nil: return nil
            }
        }, maximum: { _ in 200 })
    }

    private func layoutWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 4000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        return window
    }

    // Constrain the actual content independently of desktop size and scrollbar preferences.
    private func page(_ model: TrainerPackModel, width: CGFloat,
                      localization: TrainerLocalizationStore) -> some View {
        TrainerPackView(model: model).frame(width: width).environmentObject(localization).trainerTheme(.standard)
    }

    /// Some older dashboards fit four cards across even with their longest English header.
    /// Only pinned consumers that promise this layout opt in. Other groups can wrap.
    func checkReleasedMetricRows(_ model: TrainerPackModel, sectionID: String) {
        let groups = model.workbench.sections.filter { $0.id == sectionID }.flatMap(\.groups)
        let grids = groups.compactMap { group -> [GamePackWorkbench.Metric]? in
            if case .metrics(let metrics, collapsed: true, columns: 4) = group { return metrics }
            return nil
        }
        // The published pins have four primary cards ahead of the two rows
        // previously checked in the collapsed group. Witness all three rows
        // now that Core joins them, including the original eight controls.
        let rowCount = 3, columns = 4
        let checkedCount = rowCount * columns
        guard grids.count == 1, let metrics = grids.first, metrics.count >= checkedCount else {
            fail("expected a single expandable four-column grid with three rows in \(sectionID)")
        }
        let width: CGFloat = 760
        let store = layoutLocalization(.en)
        let expanded = model.expandedSections.members
        let window = layoutWindow()
        defer {
            window.contentView = nil
            window.close()
            model.expandedSections.members = expanded
        }
        model.expandedSections.insert(sectionID)
        let host = NSHostingView(rootView: page(model, width: width, localization: store))
        host.sizingOptions = []
        window.contentView = host
        let identifiers = metrics.prefix(checkedCount).map { metric in
            switch metric.style {
            case .vital: return store.string(metric.title) + ".current"
            case .count: return store.string(metric.title)
            case .percent, .stat, .clock: return "trainer.metric." + metric.id
            }
        }
        require(Set(identifiers).count == checkedCount, "\(sectionID) has ambiguous metric fields: \(identifiers)")
        var frames: [NSRect] = []
        wait("expanded \(sectionID) metrics at en-760", layout: host, details: { "\(identifiers): \(frames)" }) {
            let before = frames
            frames = identifiers.compactMap { key in
                guard let field = self.field(key, in: host) else { return nil }
                return field.convert(field.bounds, to: host)
            }
            return frames.count == checkedCount && before == frames && !frames.contains(where: \.isEmpty)
        }
        let left = host.bounds.midX - width / 2
        for start in stride(from: 0, to: checkedCount, by: columns) {
            let row = frames[start..<(start + columns)]
            let first = frames[start], last = frames[start + columns - 1]
            require(first.minX >= left - 1 && last.maxX <= left + width + 1
                    && row.allSatisfy { abs($0.midY - first.midY) <= 1 }
                    && zip(row, row.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 },
                    "\(sectionID) expected four columns at en-760, got \(row)")
        }
        for start in stride(from: columns, to: checkedCount, by: columns) {
            let previous = frames[start - columns]
            require(abs(previous.midY - frames[start].midY) >= previous.height,
                    "\(sectionID) expected separate rows at en-760, got \(frames)")
        }
    }

    /// Mount the real page in both languages at all supported content widths.
    func checkEditorLayouts(_ model: TrainerPackModel, state: String, lines: EditorLines) {
        let editors = model.workbench.editors, padding = TrainerTheme.standard.panelPadding
        require(Set(lines.keys) == Set(editors.map(\.id)), "\(state) names other editors than the pack declares")
        let window = layoutWindow()
        defer {
            window.contentView = nil
            window.close()
        }
        var measuredWidth: CGFloat?
        func layout(_ store: TrainerLocalizationStore, at width: CGFloat) -> some View {
            page(model, width: width, localization: store)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth = $0 }
        }
        func check(_ host: NSView, store: TrainerLocalizationStore, width: CGFloat) {
            var latest: [[Drawn]] = []
            wait("\(state) editors in \(store.language.rawValue) at \(Int(width)) points",
                 layout: host,
                 details: { "measured width: \(String(describing: measuredWidth))" }) {
                guard measuredWidth == width else { return false }
                let before = latest
                latest = drawn(editors, on: host, localization: store)
                return latest == before && !latest.contains { $0.isEmpty }
            }
            let card = NSRect(x: host.bounds.midX - width / 2, y: 0, width: width, height: host.bounds.height).insetBy(dx: padding, dy: 0)
            for (index, editor) in editors.enumerated() {
                var found = violations(latest[index], expected: lines[editor.id]!, card: card)
                if index + 1 < editors.count {
                    let bottom = latest[index].map { $0.frame.maxY }.max()!, next = latest[index + 1].map { $0.frame.minY }.min()!
                    if next - bottom < 2 * padding - 1 { found.append("runs out of its card into \(editors[index + 1].id)") }
                }
                layoutViolations += found.map { "\(editor.id), \(state), \(store.language.rawValue), \(Int(width)): \($0)" }
            }
        }
        for language in TrainerPresentationLanguage.allCases {
            let store = layoutLocalization(language)
            // Start each language with a fresh narrow page. Resize that same
            // mounted view and collect new native geometry at every width.
            measuredWidth = nil
            let host = NSHostingView(rootView: layout(store, at: 760))
            host.sizingOptions = []
            window.contentView = host
            defer { window.contentView = nil }
            autoreleasepool { check(host, store: store, width: 760) }
            for width: CGFloat in [843, 963] {
                autoreleasepool {
                    host.rootView = layout(store, at: width)
                    check(host, store: store, width: width)
                }
            }
        }
    }

    /// One run on the hosted Mac is expensive, so it reports the violations of every editor, state and width.
    func reportLayouts() {
        if !layoutViolations.isEmpty { fail("\(layoutViolations.count) editor layout violations\n" + layoutViolations.joined(separator: "\n")) }
    }
}

/// Owner assertions stay in their source modules. The fixture driver provides
/// a registry of the actual checked-out pack owners to this executable only.
@MainActor protocol MountedPackParityOwner {
    static func run(_ journey: MountedPackParity) throws
}

struct MountedPackParityCase {
    let id: String
    let run: @MainActor (MountedPackParity) throws -> Void

    @MainActor init<Owner: MountedPackParityOwner>(_ id: String, owner: Owner.Type) {
        self.id = id
        run = Owner.run
    }
}

@main
struct FourPackParityJourney {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count >= 3 else { throw CocoaError(.fileReadUnknown) }
        NSApplication.shared.setActivationPolicy(.accessory)
        prepareNativeFixture()
        let scope = CommandLine.arguments[2]
        let home = URL(fileURLWithPath: CommandLine.arguments[1])
        if scope == "compatibility-upgrade" {
            let ids = Array(CommandLine.arguments.dropFirst(3))
            guard !ids.isEmpty, Set(ids).count == ids.count else { throw CocoaError(.fileReadUnknown) }
            try ReleasedDataUpgrade.run(home: home, ids: ids)
            print("stage5_released_pack_upgrade_scope_ok")
            return
        }
        if scope == "compatibility" {
            let ids = Array(CommandLine.arguments.dropFirst(4))
            guard ids.count >= 2, Set(ids).count == ids.count else { throw CocoaError(.fileReadUnknown) }
            let sections = try JSONDecoder().decode([String: String].self, from: Data(CommandLine.arguments[3].utf8))
            guard Set(sections.keys).isSubset(of: ids) else { throw CocoaError(.fileReadUnknown) }
            let journey = MountedPackParity(home: home, defaults: InMemoryDefaults())
            journey.start(expected: Set(ids))
            journey.checkCoInstalled(ids: ids)
            if ids.contains("deadcells") {
                let context = journey.context("deadcells")
                let actions = context.managementGroups(localization: journey.localization).flatMap(\.actions)
                journey.require(!actions.contains { $0.id == "file-transform" },
                                "Released Dead Cells exposed the retired Workshop")
                if let search = context.resolvedWorkbenchSearch(localization: journey.localization) {
                    journey.require(!search.search("", journey.localization).contains { $0.id.contains("file-transform") },
                                    "Released Dead Cells retained a retired management search result")
                }
            }
            for id in ids {
                guard let section = sections[id] else { continue }
                journey.checkReleasedMetricRows(journey.select(id).model, sectionID: section)
                print("stage5_released_four_columns_en_760 \(id)")
            }
            journey.finish(expected: Set(ids))
            for id in ids { print("stage5_released_pack_compatible \(id)") }
            print("stage5_released_pack_compatibility_scope_ok")
            return
        }
        guard CommandLine.arguments.count == 3 else { throw CocoaError(.fileReadUnknown) }
        let allCases = MountedPackParityRegistry.cases
        if scope == "upgrade" {
            try ReleasedDataUpgrade.run(home: home, ids: allCases.map(\.id))
            print("stage5_pack_parity_scope_ok_upgrade")
            return
        }
        let cases = scope == "all" ? allCases : allCases.filter { $0.id == scope }
        guard !cases.isEmpty else { throw CocoaError(.fileReadUnknown) }
        let expected = Set(cases.map(\.id))
        let journey = MountedPackParity(home: home, defaults: InMemoryDefaults())
        journey.start(expected: expected)
        if scope == "all" {
            journey.checkCoInstalled(ids: cases.map(\.id))
            journey.finish(expected: expected)
            for entry in cases { print("stage5_pack_coinstall_ok \(entry.id)") }
        } else {
            let entry = cases[0]
            journey.changeLanguage(.en)
            let context = journey.select(entry.id)
            journey.mark("shared pack checks")
            journey.checkStandardPackBaseline(context)
            journey.checkMetricValues(context.model)
            journey.checkNarrowControls(context.model)
            journey.checkGlobalSearchDestination(context)
            journey.mark("journey begins")
            try autoreleasepool { try entry.run(journey) }
            journey.reportLayouts()
            journey.mark("journey ended")
            journey.finish(expected: expected)
            print("stage5_pack_parity_ok \(entry.id)")
        }
        print("stage5_pack_parity_scope_ok_\(scope)")
    }
}
