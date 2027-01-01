import Foundation
import SwiftUI
import AppKit
import TrainerCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var application: TrainerApplicationCoordinator?
    private var terminationInFlight = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The product is dark-only. Declare that once at the AppKit boundary:
        // NSWindow, sheet, panel and NSMenu all inherit this appearance, so a
        // native control can never resolve the system light bezel merely
        // because its hosting window was created outside the SwiftUI scene.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let application else { return .terminateNow }
        guard !terminationInFlight else { return .terminateLater }
        terminationInFlight = true
        application.prepareForTermination { [weak self] approved in
            DispatchQueue.main.async {
                self?.terminationInFlight = false
                sender.reply(toApplicationShouldTerminate: approved)
            }
        }
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    // This delegate replaces SwiftUI's own, so windowToolbarFullScreenVisibility
    // has no effect on the main window.
    func window(_ window: NSWindow,
                willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        // Respect AppKit's proposed menu-bar policy and only request toolbar
        // auto-hide for the compatible full-screen presentation.
        guard proposedOptions.contains([.fullScreen, .autoHideMenuBar]) else { return proposedOptions }
        return proposedOptions.union(.autoHideToolbar)
    }
}

private struct WindowCloseBridge: NSViewRepresentable {
    let delegate: AppDelegate
    let application: TrainerApplicationCoordinator
    let title: String

    final class HookView: NSView {
        weak var closeDelegate: AppDelegate?
        var title = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }

        func configureWindow() {
            window?.delegate = closeDelegate
            window?.title = title
            // Setting the same colour again still redraws every view in the window.
            if window?.backgroundColor != .clear { window?.backgroundColor = .clear }
        }
    }

    func makeNSView(context: Context) -> HookView {
        delegate.application = application
        let view = HookView()
        view.closeDelegate = delegate
        view.title = title
        return view
    }

    func updateNSView(_ view: HookView, context: Context) {
        delegate.application = application
        view.closeDelegate = delegate
        view.title = title
        view.configureWindow()
    }
}

/// Keeps the coordinator for the app scene without observing it: this object never
/// publishes, so a coordinator publication does not rebuild the window scene.
private final class ApplicationOwner: ObservableObject {
    let coordinator: TrainerApplicationCoordinator
    let packs: TrainerPackLibrary
    init(_ coordinator: TrainerApplicationCoordinator, packs: TrainerPackLibrary) {
        self.coordinator = coordinator
        self.packs = packs
    }
}

/// Follows the coordinator for the window title alone.
private struct WindowTitleBridge: View {
    let delegate: AppDelegate
    let application: TrainerApplicationCoordinator
    let appDisplayName: String

    var body: some View {
        WindowCloseBridge(
            delegate: delegate, application: application,
            title: application.context(id: application.selectedGameID).map { "\($0.descriptor.displayName) · \(appDisplayName)" } ?? appDisplayName
        )
    }
}

@main struct TrainerApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var owner: ApplicationOwner
    @StateObject private var localization: TrainerLocalizationStore

    private var application: TrainerApplicationCoordinator { owner.coordinator }

    private var appDisplayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mac Gaming Trainer"
    }

    init() {
        let localization = TrainerLocalizationStore(
            defaultLanguage: .preferred(from: Locale.preferredLanguages))
        _localization = StateObject(wrappedValue: localization)
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        let packs = TrainerPackLibrary(application: application)
        packs.start()
        _owner = StateObject(wrappedValue: ApplicationOwner(application, packs: packs))
    }

    var body: some Scene {
        Window(appDisplayName, id: "main") {
            TrainerMainWindow(application: application)
                .modifier(TrainerPacksPresentation(library: owner.packs))
                .trainerTheme(.standard)
                .environmentObject(localization)
                .environment(\.trainerUnifiedTopBar, true)
                .toolbarBackground(.hidden, for: .windowToolbar)
                .background(WindowTitleBridge(delegate: delegate, application: application, appDisplayName: appDisplayName)
                    .frame(width: 0, height: 0))
                .onAppear { delegate.application = application }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1160, height: 860)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
            TrainerSidebarCommands(localization: localization)
            TrainerPacksCommands(library: owner.packs, localization: localization)
            TrainerLanguageCommands(localization: localization)
            TrainerSelectedGameCommands(application: application, localization: localization)
        }
    }
}
