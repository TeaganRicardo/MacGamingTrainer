import AppKit
import Combine
import Observation
import SwiftUI
import Synchronization

private extension TrainerModuleVersion {
    init<Module: FixtureWorkbench>(_ version: String, makeContext: @escaping @MainActor () -> FixtureGameContext<Module>) {
        self.init(id: Module.descriptor.id, version: version, presentationKeyPrefix: Module.presentationKeyPrefix) {
            makeContext()
        }
    }
}

private protocol GameSpec {
    static var id: String { get }
    static var prefix: String { get }
}
private enum Alpha: GameSpec { static let id = "alpha_set", prefix = "alphaSet." }
private enum Beta: GameSpec { static let id = "beta_set", prefix = "betaSet." }
private enum Gamma: GameSpec { static let id = "gamma_set", prefix = "gammaSet." }
private enum Delta: GameSpec { static let id = "delta_set", prefix = "deltaSet." }
/// A version may overlap the prefix of the one it replaces, but not another game's.
private enum MovedAlpha: GameSpec { static let id = "alpha_set", prefix = "alphaSet.moved." }
private enum BetaPrefixAlpha: GameSpec { static let id = "alpha_set", prefix = "betaSet.child." }
private enum OverlappingGame: GameSpec { static let id = "gamma_set", prefix = "alphaSet.child." }
private enum HostPrefixGame: GameSpec { static let id = "gamma_set", prefix = "host.gamma." }
private enum MalformedGame: GameSpec { static let id = "gamma_set", prefix = "gamma" }

private final class SetModel: TrainerHostModel {
    let services: TrainerModuleServices
    let version: String
    var connected = false
    var connectionStatus: TrainerConnectionStatus = .disconnected
    var connectionDetailText = TrainerTextToken(key: "")
    var hostActionsEnabled = true
    var hasPendingPagePresentation = false
    /// What its quit step sends, one after the other, as a real module resets and detaches.
    var quitCommands = ["reset"]
    lazy var hotkeys = services.makeHotkeys { _ in }

    init(services: TrainerModuleServices, version: String) {
        self.services = services
        self.version = version
    }
    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func refreshFromHost() {}
    func backendDidStart() { services.session.send("status", operation: "status", announceSuccess: false) }
    func prepareForTermination(completion: @escaping () -> Void) {
        guard services.session.isRunning, !quitCommands.isEmpty else { completion(); return }
        services.session.send(quitCommands.removeFirst(), operation: "quit", announceSuccess: false,
                              completion: { _ in self.prepareForTermination(completion: completion) })
    }
}

private enum SetModule<Spec: GameSpec>: FixtureWorkbench {
    static var descriptor: GameModuleDescriptor {
        GameModuleDescriptor(id: Spec.id, displayName: Spec.id, targetProcessName: Spec.id,
            targetBundleIdentifier: "test." + Spec.id, expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: false)
    }
    static var presentation: TrainerGamePresentation { TrainerGamePresentation() }
    static var presentationKeyPrefix: String { Spec.prefix }
    static func makeModel(services: TrainerModuleServices) -> SetModel { SetModel(services: services, version: "") }
    static func makeContent(model: SetModel) -> some View { SetPage(id: Spec.id) }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
        "text of " + key
    }
}

private struct SetPage: View {
    let id: String
    @State private var draft = ""
    var body: some View { TrainerTextField(title: id, text: $draft, accessibilityIdentifier: id) }
}

/// What must be gone once a game has left the App.
private struct Departed {
    weak var context: AnyObject?
    weak var model: SetModel?
    weak var session: TrainerBackendSession?
    var released: Bool { context == nil && model == nil && session == nil }
}

@MainActor
func verifyChangeableGameSet(python: URL, worker: URL) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let folder = worker.deletingLastPathComponent()
    let defaults = InMemoryDefaults()
    let localization = TrainerLocalizationStore(defaults: defaults)
    let application = TrainerApplicationCoordinator(contexts: [], localization: localization, sidebarDefaults: defaults)
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: TrainerGamePages(application: application)
        .trainerTheme(.standard).environmentObject(localization))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    var observed: [String: TrainerTargetObservation] = [:]
    func runGame(_ id: String, pid: pid_t?, launch: UInt = 0) {
        observed[id] = TrainerTargetObservation(isRunning: pid != nil, launchGeneration: launch, processIdentifier: pid)
    }
    var followsWorkspace = false
    var built = 0
    weak var stopping: TrainerBackendSession?
    func game<Spec: GameSpec>(_ spec: Spec.Type, _ version: String) -> TrainerModuleVersion {
        TrainerModuleVersion(version) { () -> FixtureGameContext<SetModule<Spec>> in
            built += 1
            check(stopping?.isStarted != true, "the next version was built beside the old worker")
            let session = TrainerBackendSession(
                client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.05)),
                acquireTargetOwnership: {
                    try TrainerTargetOwnership.acquire(directory: folder.appendingPathComponent("owners"),
                        processName: Spec.id, bundleIdentifier: "")
                })
            return FixtureGameContext(
                session: session, backendScriptURL: worker,
                logSink: TrainerLogSink(url: folder.appendingPathComponent(UUID().uuidString)),
                targetMonitor: followsWorkspace
                    ? TrainerTargetProcessMonitor(processName: Spec.id, bundleIdentifier: "test." + Spec.id)
                    : TrainerTargetProcessMonitor(snapshot: {
                        observed[Spec.id] ?? TrainerTargetObservation(isRunning: false, launchGeneration: 0)
                    }),
                startsBackendOnDemand: true, version: version,
                makeModel: { SetModel(services: $0, version: version) })
        }
    }
    func context<Spec: GameSpec>(_ spec: Spec.Type) -> FixtureGameContext<SetModule<Spec>> {
        guard let found = application.context(id: Spec.id) as? FixtureGameContext<SetModule<Spec>> else { fail("missing \(Spec.id)") }
        return found
    }
    func departing<Spec: GameSpec>(_ spec: Spec.Type) -> Departed {
        let current = context(spec)
        return Departed(context: current, model: current.model, session: current.session)
    }
    func idle<Spec: GameSpec>(_ spec: Spec.Type) {
        waitUntil(message: "\(Spec.id) worker is idle") {
            application.context(id: Spec.id)?.canTerminate == true
        }
    }
    func request<Spec: GameSpec>(_ spec: Spec.Type, _ command: String) -> (done: Bool, failure: String?) {
        var done: Bool?, failure: String?
        context(spec).session.send(command, operation: command, announceSuccess: false,
                                   failed: { failure = $0.presentation }, completion: { done = $0 })
        waitUntil(message: "\(command) settles") { done != nil }
        return (done!, failure)
    }
    /// Run a change that must finish, and prove that the old version is gone.
    func change<Spec: GameSpec>(_ spec: Spec.Type, to next: TrainerModuleVersion? = nil, meanwhile: () -> Void = {}) {
        idle(spec)
        let old = departing(spec)
        stopping = old.session
        var result: TrainerGameChangeRefusal??
        if let next { application.replaceGame(with: next) { result = .some($0) } }
        else { application.removeGame(id: Spec.id) { result = .some($0) } }
        meanwhile()
        waitUntil(message: "\(Spec.id) changes") { result != nil }
        check(result! == nil, "an idle game refused its change: \(String(describing: result!))")
        if next == nil {
            pump(0.05)
            autoreleasepool {
                host.layoutSubtreeIfNeeded()
                check(field(Spec.id) == nil, "a removed page animated out instead of leaving at once")
            }
        }
        waitUntil(message: "the old \(Spec.id) is released") {
            autoreleasepool { host.layoutSubtreeIfNeeded() }
            return old.released
        }
    }
    func refusal(_ start: (@escaping (TrainerGameChangeRefusal?) -> Void) -> Void) -> TrainerGameChangeRefusal? {
        var result: TrainerGameChangeRefusal??
        start { result = .some($0) }
        guard let result else { fail("a refused change did not answer at once") }
        return result
    }
    func field(_ id: String, in view: NSView? = nil) -> NSTextField? {
        let view = view ?? host
        if let found = view as? NSTextField, found.accessibilityIdentifier() == id { return found }
        return view.subviews.lazy.compactMap { field(id, in: $0) }.first
    }
    // Outside a run-loop turn nothing drains the views that layout and a search
    // autorelease, and they would keep a departed page alive.
    func waitPage(_ message: String, _ condition: () -> Bool) {
        autoreleasepool { waitWindow(host, message: message, condition) }
    }

    recordPhase("game-set.add")
    check(application.selectedGameID == nil && application.context(id: nil) == nil, "an App without games selected one")
    check(application.addGame(game(Alpha.self, "1")) == nil && application.addGame(game(Beta.self, "1")) == nil,
          "a new game was refused")
    check(application.contexts.map(\.id) == [Alpha.id, Beta.id] && application.contexts.map(\.moduleVersion) == ["1", "1"]
          && application.selectedGameID == Alpha.id && application.mountedGameIDs == [Alpha.id]
          && context(Alpha.self).session.isStarted && !context(Beta.self).session.isStarted,
          "adding games did not select only the first, or started an unselected worker")
    check(localization.string("alphaSet.name") == "text of alphaSet.name", "an added game registered no text")
    waitPage("the added page mounted") { field(Alpha.id) != nil }

    recordPhase("game-set.refusals")
    let installed = application.contexts.map(ObjectIdentifier.init)
    built = 0
    check(application.addGame(game(Alpha.self, "2")) == .alreadyInstalled, "add replaced an installed game")
    check(application.addGame(game(OverlappingGame.self, "1")) == .presentationPrefix
          && application.addGame(game(HostPrefixGame.self, "1")) == .presentationPrefix
          && application.addGame(game(MalformedGame.self, "1")) == .presentationPrefix, "a bad prefix was accepted")
    idle(Alpha.self)
    check(refusal { application.replaceGame(with: game(BetaPrefixAlpha.self, "2"), completion: $0) } == .presentationPrefix
          && refusal { application.replaceGame(with: game(Alpha.self, "1"), completion: $0) } == .alreadyInstalled
          && refusal { application.replaceGame(with: game(OverlappingGame.self, "1"), completion: $0) } == .notInstalled
          && refusal { application.removeGame(id: "gamma_set", completion: $0) } == .notInstalled,
          "a change with nothing valid to change was accepted")
    let release = folder.appendingPathComponent("release-game-set")
    context(Alpha.self).session.send("wait", params: ["release": release.path], operation: "hold", announceSuccess: false)
    check(refusal { application.replaceGame(with: game(Alpha.self, "2"), completion: $0) } == .busy
          && refusal { application.removeGame(id: Alpha.id, completion: $0) } == .busy, "a running request was interrupted")
    try Data().write(to: release)
    idle(Alpha.self)
    context(Alpha.self).model.connected = true
    check(refusal { application.replaceGame(with: game(Alpha.self, "2"), completion: $0) } == .connected,
          "a connected game was replaced")
    context(Alpha.self).model.connected = false

    // The caller records a change only when nothing else can refuse it.
    var records = 0
    func record(_ done: Bool) -> () -> Bool { { records += 1; return done } }
    context(Alpha.self).model.connected = true
    check(refusal { application.replaceGame(with: game(Alpha.self, "2"), record: record(true), completion: $0) } == .connected
          && records == 0, "a refused change was recorded")
    context(Alpha.self).model.connected = false
    check(refusal { application.replaceGame(with: game(Alpha.self, "2"), record: record(false), completion: $0) } == .notRecorded
          && records == 1 && built == 0 && application.stoppingGameID == nil && request(Alpha.self, "unrecorded").done,
          "a change that could not be recorded went ahead")

    // A tool window with unsaved work asks the player. Keeping it keeps this version.
    var decide: ((Bool) -> Void)?
    var windowsClosed = 0
    func openTool(asks: Bool) {
        context(Alpha.self).toolWindows.open(id: "draft", title: "draft", localization: localization, theme: .standard) {
            TrainerToolWindowContent(approveClose: { _, answer in
                if asks { decide = answer }
                return !asks
            }, onClose: { windowsClosed += 1 }) { Text("draft") }
        }
    }
    openTool(asks: true)
    var kept: TrainerGameChangeRefusal??
    application.replaceGame(with: game(Alpha.self, "2"), record: record(true)) { kept = .some($0) }
    check(kept == nil && decide != nil && application.addGame(game(OverlappingGame.self, "1")) == .anotherChangeRunning,
          "a change did not wait for the player, or a second one started beside it")
    check(request(Alpha.self, "while-asking").done, "the old version stopped working while its window asked")
    decide?(false)
    check(kept == .some(.toolWindowKept) && records == 1 && context(Alpha.self).toolWindows.interactionEnabled && windowsClosed == 0,
          "keeping a window did not keep its game")
    check(built == 0 && application.contexts.map(ObjectIdentifier.init) == installed && request(Alpha.self, "still-works").done
          && localization.string("alphaSet.name") == "text of alphaSet.name",
          "a refused change built a context or altered the installed games")
    decide = nil

    recordPhase("game-set.replace")
    autoreleasepool {
        let page = field(Alpha.id)!
        check(window.makeFirstResponder(page), "could not edit the page")
        (page.currentEditor() as! NSTextView).insertText("old draft", replacementRange: NSRange(location: 0, length: 0))
        check(page.stringValue == "old draft", "the page has no draft to lose")
    }
    // A view or closure can keep the old shortcuts alive after the swap.
    let chord = HotkeyChord(keyCode: 80, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier
                            | HotkeyChord.shiftModifier | HotkeyChord.commandModifier, keyLabel: "F19")
    let oldHotkeys = context(Alpha.self).model.hotkeys
    check(oldHotkeys.register([HotkeyBinding(actionID: "old", chord: chord)]) == nil, "the fixture shortcut is taken")
    recordPhase("game-set.sidebar-order")
    autoreleasepool {
        let alpha = context(Alpha.self), beta = context(Beta.self)
        let editor = field(Alpha.id)?.currentEditor()
        let changed = Mutex(false)
        _ = withObservationTracking { application.sidebarGames } onChange: { changed.withLock { $0 = true } }
        var broadcasts = 0
        let observation = application.objectWillChange.sink { broadcasts += 1 }
        check(!application.moveGame(alpha, relativeTo: alpha, after: true)
              && !application.moveGame(alpha, relativeTo: beta, after: false)
              && !application.moveGame(beta, relativeTo: alpha, after: true)
              && !application.hasCustomSidebarOrder && !changed.withLock { $0 }, "a no-op drag customized the sidebar")
        check(application.moveGame(beta, relativeTo: alpha, after: false)
              && changed.withLock { $0 } && broadcasts == 0, "a reorder missed the sidebar or invalidated the workspace")
        observation.cancel()
        pump(0.05)
        host.layoutSubtreeIfNeeded()
        check(application.sidebarGames.map(\.id) == [Beta.id, Alpha.id] && application.hasCustomSidebarOrder
              && application.contexts.map(ObjectIdentifier.init) == installed && application.selectedGameID == Alpha.id
              && application.mountedGameIDs == [Alpha.id] && !beta.session.isStarted && field(Beta.id) == nil
              && alpha.toolWindows.hasOpenWindows && windowsClosed == 0 && editor != nil
              && field(Alpha.id)?.currentEditor() === editor && field(Alpha.id)?.stringValue == "old draft",
              "reordering disturbed the edited page, tool window or unselected game")
        let competitor = GlobalHotkeys(gameID: Alpha.id) { _ in }
        check(competitor.register([HotkeyBinding(actionID: "competing", chord: chord)]) != nil,
              "moving an unselected game released the selected game's shortcut")
    }

    var previous: TrainerGameContext? = context(Alpha.self)
    var approved: TrainerGameChangeRefusal??
    let replaced = departing(Alpha.self)
    stopping = replaced.session
    application.replaceGame(with: game(Alpha.self, "2"), record: record(true)) { approved = .some($0) }
    check(records == 1, "a change was recorded while the player was still asked")
    check(!application.moveGame(previous!, relativeTo: context(Beta.self), after: false),
          "the order changed during a replacement decision")
    decide?(true)
    decide = nil
    check(records == 2, "an approved change was not recorded once")
    check(application.context(id: Alpha.id) == nil && application.stoppingGameID == Alpha.id && built == 0,
          "a stopping game still took work, or its next version was built beside it")
    application.resetSidebarOrder()
    check(application.hasCustomSidebarOrder && !application.moveGame(previous!, relativeTo: context(Beta.self), after: false),
          "a stopping game took a move or reset")
    waitUntil(message: "the game is replaced") { approved != nil }
    check(application.sidebarGames.first === context(Beta.self) && application.sidebarGames.last === context(Alpha.self)
          && !application.moveGame(previous!, relativeTo: context(Beta.self), after: false)
          && !application.moveGame(context(Beta.self), relativeTo: previous!, after: true),
          "a replacement lost its position or inherited a stale drag")
    previous = nil
    application.resetSidebarOrder()
    check(!application.hasCustomSidebarOrder && application.sidebarGames.map(\.id) == [Alpha.id, Beta.id]
          && !context(Beta.self).session.isStarted, "reset did not restore the default order in place")
    check(approved! == nil && windowsClosed == 1 && application.stoppingGameID == nil,
          "an approved replacement failed or left its tool window open")
    check(application.contexts.map(\.id) == [Alpha.id, Beta.id] && application.contexts.map(\.moduleVersion) == ["2", "1"]
          && application.contexts.map(ObjectIdentifier.init)[1] == installed[1]
          && application.selectedGameID == Alpha.id && context(Alpha.self).model.version == "2",
          "replacing one game moved it, changed the selection or touched another game")
    check(context(Alpha.self).session.hasTargetOwnership, "the old version still owned the game's target")
    check(context(Alpha.self).model.hotkeys.register([HotkeyBinding(actionID: "new", chord: chord)]) == nil,
          "the old version still held its shortcut")
    GlobalHotkeys.selectGame(nil)
    GlobalHotkeys.selectGame(Alpha.id)
    check(context(Alpha.self).model.hotkeys.register([HotkeyBinding(actionID: "new", chord: chord)]) == nil,
          "selecting the game gave its shortcut back to the old version")
    withExtendedLifetime(oldHotkeys) {}
    context(Alpha.self).model.hotkeys.register([])
    waitPage("the new page replaced the old one") {
        field(Alpha.id)?.stringValue.isEmpty == true
    }
    waitUntil(message: "the replaced version is released") { replaced.released }
    idle(Alpha.self)
    check(request(Alpha.self, "new-version").done, "the new version has no working worker")
    change(Alpha.self, to: game(MovedAlpha.self, "3"))
    check(localization.string("alphaSet.moved.name") == "text of alphaSet.moved.name"
          && localization.string("alphaSet.name") == "alphaSet.name", "the old version's text stayed registered")
    change(MovedAlpha.self, to: game(Alpha.self, "4"))

    recordPhase("game-set.unknown-outcome")
    func expectLock(_ locked: Bool, _ message: String) {
        idle(Alpha.self)
        // Automatic connection reads the status, so it must be right before any request.
        check(context(Alpha.self).backendStatus.requiresTargetRestart == locked, "status: " + message)
        let result = request(Alpha.self, "write")
        check(context(Alpha.self).backendStatus.requiresTargetRestart == locked && result.done == !locked
              && result.failure == (locked ? "host.backend.error.targetRestartRequired" : nil), message)
    }
    runGame(Alpha.id, pid: 501)
    context(Alpha.self).targetMonitor.refresh()
    check(!request(Alpha.self, "unknown-reply").done, "the fixture reply was not unknown")
    let locked = ObjectIdentifier(context(Alpha.self))
    check(refusal { application.replaceGame(with: game(Alpha.self, "5"), completion: $0) } == .targetRestartRequired
          && refusal { application.removeGame(id: Alpha.id, completion: $0) } == .targetRestartRequired
          && ObjectIdentifier(context(Alpha.self)) == locked, "a change dropped the restart lock of a running game")
    expectLock(true, "a refused change released the restart lock")
    // An exited game no longer pins its version. The next one stays locked until
    // it sees a new process, as this one would.
    runGame(Alpha.id, pid: nil)
    change(Alpha.self, to: game(Alpha.self, "5"))
    expectLock(true, "a change released the lock without a new game process")
    runGame(Alpha.id, pid: 501)
    context(Alpha.self).targetMonitor.refresh()
    expectLock(true, "the locked process returned unlocked")
    runGame(Alpha.id, pid: 502)
    context(Alpha.self).targetMonitor.refresh()
    expectLock(false, "a game that restarted after a change stayed locked")
    check(!request(Alpha.self, "unknown-reply").done, "the fixture reply was not unknown")
    runGame(Alpha.id, pid: nil)
    change(Alpha.self)
    runGame(Alpha.id, pid: 503)
    check(application.addGame(game(Alpha.self, "5")) == nil, "a removed game could not return")
    expectLock(false, "a game that restarted while it was removed stayed locked")

    // The game can start while its old version shuts down.
    func restartWhileStopping(as pid: pid_t, launch: UInt) -> () -> Void {
        let monitor = context(Alpha.self).targetMonitor
        return { runGame(Alpha.id, pid: pid, launch: launch); monitor.refresh() }
    }
    runGame(Alpha.id, pid: nil)
    context(Alpha.self).targetMonitor.refresh()
    context(Alpha.self).model.quitCommands = ["reset", "unknown-reply"]
    change(Alpha.self, to: game(Alpha.self, "5a"), meanwhile: restartWhileStopping(as: 511, launch: 1))
    expectLock(true, "a lock that began after the game restarted was kept for the process before it")
    runGame(Alpha.id, pid: nil, launch: 1)
    context(Alpha.self).targetMonitor.refresh()
    change(Alpha.self, to: game(Alpha.self, "5b"), meanwhile: restartWhileStopping(as: 512, launch: 2))
    expectLock(false, "a lock that began before the game restarted was kept for the new process")
    // A request already sent when the game starts can have reached it.
    runGame(Alpha.id, pid: nil, launch: 2)
    context(Alpha.self).targetMonitor.refresh()
    context(Alpha.self).model.quitCommands = ["unknown-reply"]
    change(Alpha.self, to: game(Alpha.self, "5c"), meanwhile: restartWhileStopping(as: 513, launch: 3))
    expectLock(true, "a reply lost while the game started left the new process open to writes")
    runGame(Alpha.id, pid: 514, launch: 4)
    context(Alpha.self).targetMonitor.refresh()
    // A version that never saw the game cannot lock one that starts after it has left.
    runGame(Alpha.id, pid: nil, launch: 4)
    context(Alpha.self).targetMonitor.refresh()
    change(Alpha.self, to: game(Alpha.self, "5d"))
    application.selectedGameID = Alpha.id
    context(Alpha.self).model.quitCommands = ["unknown-reply"]
    change(Alpha.self)
    runGame(Alpha.id, pid: 515, launch: 5)
    check(application.addGame(game(Alpha.self, "5e")) == nil, "a removed game could not return")
    expectLock(false, "a game that started while it was removed was locked")

    // The shutdown of an idle game can itself lose a reply. The lock follows the process.
    for replaces in [true, false] {
        let first: pid_t = replaces ? 504 : 506
        runGame(Alpha.id, pid: first)
        context(Alpha.self).targetMonitor.refresh()
        idle(Alpha.self)
        context(Alpha.self).model.quitCommands = ["unknown-reply"]
        let next = game(Alpha.self, replaces ? "6" : "7")
        if replaces { change(Alpha.self, to: next) } else {
            change(Alpha.self)
            check(application.addGame(next) == nil, "a removed game could not return")
        }
        expectLock(true, "a new context could write to a game whose last outcome is unknown")
        context(Alpha.self).restartBackend()
        waitUntil(message: "worker restarted") { !context(Alpha.self).backendStatus.busy }
        expectLock(true, "a worker restart released the lock")
        runGame(Alpha.id, pid: first + 1, launch: 1)
        context(Alpha.self).targetMonitor.refresh()
        expectLock(false, "a restarted game stayed locked")
    }
    runGame(Alpha.id, pid: nil)
    context(Alpha.self).targetMonitor.refresh()

    recordPhase("game-set.remove")
    // Alpha returned to the end of the list, after its removal selected Beta.
    check(application.contexts.map(\.id) == [Beta.id, Alpha.id] && application.selectedGameID == Beta.id
          && context(Beta.self).session.isStarted, "removing the selected game did not select and start the next one")
    waitPage("the next page mounted") { field(Beta.id) != nil }
    application.selectedGameID = Alpha.id
    change(Alpha.self)
    check(application.contexts.map(\.id) == [Beta.id] && application.selectedGameID == Beta.id
          && application.mountedGameIDs == [Beta.id], "removing the last game in the list did not select the one before it")
    check(localization.string("alphaSet.name") == "alphaSet.name", "a removed game's text stayed registered")
    change(Beta.self)
    check(application.contexts.isEmpty && application.selectedGameID == nil && application.mountedGameIDs.isEmpty,
          "removing the only game left a selection")
    waitPage("the last page left") { field(Beta.id) == nil && field(Alpha.id) == nil }

    recordPhase("game-set.sidebar-neighbors")
    check(application.addGame(game(Alpha.self, "1")) == nil && application.addGame(game(Beta.self, "1")) == nil
          && application.addGame(game(Gamma.self, "1")) == nil
          && application.moveGame(context(Beta.self), relativeTo: context(Gamma.self), after: true),
          "could not move a game after its neighbor")
    change(Alpha.self)
    check(application.selectedGameID == Gamma.id && !context(Beta.self).session.isStarted,
          "removing a selection ignored its next visible neighbor")
    check(application.addGame(game(Delta.self, "1")) == nil && application.addGame(game(Alpha.self, "2")) == nil
          && application.contexts.map(\.id) == [Beta.id, Gamma.id, Delta.id, Alpha.id]
          && application.sidebarGames.map(\.id) == [Alpha.id, Gamma.id, Beta.id, Delta.id]
          && application.selectedGameID == Gamma.id && !context(Alpha.self).session.isStarted,
          "a reinstall lost its place, a new game was not appended or the selection changed")
    check(TrainerSidebarOrder(contexts: application.contexts.reversed(), defaults: defaults).games.map(\.id)
          == application.sidebarGames.map(\.id), "the updated order depended on discovery order after restart")
    application.selectedGameID = Delta.id
    change(Delta.self)
    check(application.selectedGameID == Beta.id && !context(Alpha.self).session.isStarted,
          "the last visible game did not fall back to its visual predecessor")
    application.resetSidebarOrder()
    check(!TrainerSidebarOrder(contexts: [], defaults: defaults).isCustom, "a reset left a saved custom order")
    change(Gamma.self)
    change(Alpha.self)
    change(Beta.self)

    recordPhase("game-set.running-at-launch")
    runGame(Beta.id, pid: 41201)
    application.openGamesAtLaunch {
        check(application.addGame(game(Alpha.self, "1")) == nil && application.addGame(game(Beta.self, "1")) == nil
              && application.selectedGameID == nil, "opening the first games selected one too early")
    }
    check(application.selectedGameID == Beta.id && application.mountedGameIDs == [Beta.id]
          && !context(Alpha.self).session.isStarted, "the App did not open on the game that was already running")
    runGame(Beta.id, pid: nil)
    context(Beta.self).targetMonitor.refresh()
    change(Beta.self)
    change(Alpha.self)

    recordPhase("game-set.game-in-front")
    followsWorkspace = true
    check(application.addGame(game(Alpha.self, "1")) == nil && application.addGame(game(Beta.self, "1")) == nil,
          "could not add the games to play")
    /// Registration answers only the game that holds the keys.
    func holdsKeys<Spec: GameSpec>(_ spec: Spec.Type) -> Bool {
        var holds = false
        GlobalHotkeys(gameID: Spec.id, registrationChanged: { _ in holds = true }) { _ in }.register([])
        return holds
    }
    func comesToFront<Spec: GameSpec>(_ spec: Spec.Type, pid: pid_t) {
        autoreleasepool {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                userInfo: [NSWorkspace.applicationUserInfoKey:
                    FakeRunningApp(pid: pid, bundle: "test." + Spec.id, url: nil, name: Spec.id)])
        }
    }
    func returnToApp() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
    comesToFront(Gamma.self, pid: 41300)
    check(application.selectedGameID == Alpha.id && holdsKeys(Alpha.self), "a game without a module moved the page")
    comesToFront(Beta.self, pid: 41301)
    check(application.selectedGameID == Beta.id && holdsKeys(Beta.self) && !holdsKeys(Alpha.self),
          "the page and keys did not follow the game in front")
    waitPage("the page of the game in front") { field(Beta.id) != nil }
    // What the player has open stays open. The keys must still never reach the other game.
    func stays(_ held: String, packChanges: Bool = false, _ release: () -> Void) {
        comesToFront(Alpha.self, pid: 41302)
        check(application.selectedGameID == Beta.id && holdsKeys(Alpha.self) && !holdsKeys(Beta.self),
              "\(held) lost its page or kept the other game's keys")
        if packChanges {
            // Installing or retiring an unrelated Pack can re-publish the
            // selected page while the foreground game still owns the keys.
            check(application.addGame(game(Gamma.self, "1")) == nil && application.selectedGameID == Beta.id
                  && holdsKeys(Alpha.self) && !holdsKeys(Beta.self), "a background Pack installation stole the foreground keys")
            change(Gamma.self, to: game(Gamma.self, "2"))
            check(application.selectedGameID == Beta.id && holdsKeys(Alpha.self) && !holdsKeys(Beta.self),
                  "a background Pack replacement stole the foreground keys")
            change(Gamma.self)
            check(application.selectedGameID == Beta.id && holdsKeys(Alpha.self) && !holdsKeys(Beta.self),
                  "a background Pack removal stole the foreground keys")
        }
        returnToApp()
        release()
        check(application.selectedGameID == Beta.id && holdsKeys(Beta.self), "the page shown in the App did not get its keys back")
    }
    autoreleasepool {
        let page = field(Beta.id)!
        check(window.makeFirstResponder(page), "could not edit the page in front")
        (page.currentEditor() as! NSTextView).insertText("draft", replacementRange: NSRange(location: 0, length: 0))
        stays("an edit", packChanges: true) {
            check(page.currentEditor() != nil && page.stringValue == "draft", "a game in front ended an edit")
            window.makeFirstResponder(nil)
        }
    }
    // The selected model can request a sheet before SwiftUI mounts it.
    // A game activation in that gap must not dismiss the pending question.
    check(window.attachedSheet == nil, "the pending-presentation fixture already has a native sheet")
    context(Beta.self).model.hasPendingPagePresentation = true
    stays("a not yet attached presentation") { context(Beta.self).model.hasPendingPagePresentation = false }

    // Use the selected workbench's actual native window, never a synthetic
    // spare window that happens to be in NSApp.windows.
    check(context(Beta.self).navigation.viewport?.workbenchWindow === window, "the selected page does not own its mounted window")
    // AppKit autoreleases the page it puts a sheet on, as the field above.
    autoreleasepool {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet)
        waitUntil(message: "the selected page's actual sheet opens") { window.attachedSheet === sheet }
        stays("a sheet") {
            window.endSheet(sheet)
            sheet.orderOut(nil)
            waitUntil(message: "the sheet closes") { window.attachedSheet == nil }
        }
        sheet.close()
    }

    // A retained unrelated window's sheet is not a presentation of either
    // selected page and must not pin their foreground switching.
    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    let otherSheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    otherSheet.isReleasedWhenClosed = false
    other.orderFront(nil)
    other.beginSheet(otherSheet)
    waitUntil(message: "the unrelated window's sheet opens") { other.attachedSheet === otherSheet }
    comesToFront(Alpha.self, pid: 41302)
    check(application.selectedGameID == Alpha.id && holdsKeys(Alpha.self), "an unrelated sheet pinned the selected page")
    other.endSheet(otherSheet)
    otherSheet.orderOut(nil)
    waitUntil(message: "the unrelated sheet closes") { other.attachedSheet == nil }
    otherSheet.close(); other.close()
    comesToFront(Beta.self, pid: 41301)
    check(application.selectedGameID == Beta.id && holdsKeys(Beta.self), "the selected workbench did not follow the next foreground game")

    let recording = GlobalHotkeys.beginShortcutCapture()
    comesToFront(Alpha.self, pid: 41302)
    check(application.selectedGameID == Beta.id, "a shortcut recording lost its page")
    GlobalHotkeys.endShortcutCapture(recording)
    check(holdsKeys(Alpha.self), "the keys of the game in front did not return after a recording")
    comesToFront(Alpha.self, pid: 41302)
    check(application.selectedGameID == Alpha.id && holdsKeys(Alpha.self), "a released page did not follow the next game")
    change(Alpha.self)
    check(application.selectedGameID == Beta.id && !holdsKeys(Beta.self),
          "removing the foreground game rebound its keys to the retained page")
    change(Beta.self)
    comesToFront(Beta.self, pid: 41301)
    check(application.selectedGameID == nil, "a removed game came back with its process")
    returnToApp()
    followsWorkspace = false

    recordPhase("game-set.quit")
    check(application.addGame(game(Alpha.self, "1")) == nil && application.addGame(game(Beta.self, "1")) == nil
          && application.addGame(game(Gamma.self, "1")) == nil
          && application.moveGame(context(Gamma.self), relativeTo: context(Alpha.self), after: false),
          "an empty App took no new games or order")
    idle(Alpha.self)
    var removal: TrainerGameChangeRefusal??, quit: Bool?
    let departingAlpha = context(Alpha.self)
    application.removeGame(id: Alpha.id) { removal = .some($0) }
    application.prepareForTermination { quit = $0 }
    check(quit == nil && !application.terminationRequested, "quit did not wait for the game that is stopping")
    check(!application.moveGame(departingAlpha, relativeTo: context(Beta.self), after: true),
          "a drag finished while quit waited for removal")
    waitUntil(message: "quit follows the removal") { quit != nil }
    check(removal == .some(nil) && quit == true && application.contexts.map(\.id) == [Beta.id, Gamma.id]
          && application.addGame(game(Alpha.self, "1")) == .quitting, "quit and a removal did not finish in order")
    application.resetSidebarOrder()
    check(application.sidebarGames.map(\.id) == [Gamma.id, Beta.id]
          && !application.moveGame(context(Beta.self), relativeTo: context(Gamma.self), after: false),
          "a move or reset went through after quit")
    recordPhase("game-set.complete")
    print("changeable_game_set_ok")
}
