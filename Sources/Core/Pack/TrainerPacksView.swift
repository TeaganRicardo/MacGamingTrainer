import SwiftUI

/// The installed game modules, what each one waits for, and why one was refused.
package struct TrainerPacksView: View {
    @ObservedObject private var library: TrainerPackLibrary
    @FocusState private var focusedRemoval: TrainerPackLibrary.Row.Removal?
    private let dismiss: () -> Void
    private let presentationID: UUID
    private var active: Bool { library.isPresented && library.sheetLifetime.accepts(presentationID) }
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    package init(library: TrainerPackLibrary, dismiss: @escaping () -> Void) {
        _library = ObservedObject(wrappedValue: library)
        self.dismiss = dismiss
        self.presentationID = library.sheetLifetime.id
    }

    private func done() {
        guard active else { return }
        dismiss()
    }

    // A drop or Finder copy can move the focused row. Follow changes of
    // position while leaving ordinary manual scrolling alone.
    private var focusedIndex: Int? {
        guard let focusedRemoval else { return nil }
        return library.rows.firstIndex { $0.removal == focusedRemoval }
    }

    package var body: some View {
        TrainerSheetScaffold(title: localization.localized("host.modules.title"), icon: .box, width: 620) {
            EmptyView()
        } content: {
            if library.unlisted {
                TrainerInlineNotice(color: theme.warning) { Text(localization.localized("host.modules.unavailable")) }
            }
            if let notice = library.notice {
                TrainerInlineNotice(color: theme.warning) { Text(localization.string(notice)) }
            }
            if !library.rows.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView { moduleRows }
                        .onChange(of: focusedIndex) {
                            if let focusedRemoval { proxy.scrollTo(focusedRemoval) }
                        }
                }
                .layoutPriority(-1)
            }
            Text(localization.localized("host.modules.hint")).foregroundStyle(.secondary)
        } footer: {
            HStack(spacing: TrainerTheme.inlineGroupSpacing) {
                TrainerSecondaryActionButton(title: localization.localized("host.modules.showFolder")) {
                    guard active else { return }
                    library.showFolder()
                }
                if library.unlisted {
                    TrainerSecondaryActionButton(title: localization.localized("host.refresh")) {
                        guard active else { return }
                        library.retryListing()
                    }
                }
                TrainerDownloadsLink()
                Spacer(minLength: 0)
                TrainerPrimaryActionButton(title: localization.localized("host.done"), widthRole: .sheet, action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        // Size short lists to their rows. On a laptop, let only the list
        // shrink so the warning, retry and dismissal stay on screen.
        .frame(maxHeight: 650)
        .fixedSize(horizontal: false, vertical: true)
        .trainerSheetEscape(perform: done)
        .dropDestination(for: URL.self) { urls, _ in
            guard active, !urls.isEmpty else { return false }
            library.install(urls)
            return true
        }
    }

    private var moduleRows: some View {
        VStack(alignment: .leading, spacing: theme.sheetSpacing) {
            // Retire the native Remove button when the item changes in
            // this presentation, even when its visible labels do not.
            ForEach(library.rows, id: \.removal) { row in
                HStack(spacing: theme.rowContentSpacing) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.version.map { row.name + " · " + $0 } ?? row.name).font(.headline)
                        Text(statusText(row)).font(.caption)
                            .foregroundStyle(row.status == .installed ? Color.secondary : theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help(row.detail ?? "")
                    Spacer(minLength: 0)
                    TrainerSecondaryActionButton(title: localization.localized("host.control.remove"),
                                                 enabled: !library.unlisted && !row.status.isRemoving, role: .destructive) {
                        guard active, !library.unlisted, !row.status.isRemoving else { return }
                        library.remove(row)
                    }
                    .focused($focusedRemoval, equals: row.removal)
                    .accessibilityIdentifier("host.modules.remove.\(row.id)")
                }
                .padding(theme.listCardPadding)
                .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
            }
        }
    }

    private func statusText(_ row: TrainerPackLibrary.Row) -> String {
        func waiting(_ key: String, _ arguments: [String], _ hold: TrainerGameHold?) -> String {
            ([localization.localized(key, arguments: arguments)] + (hold.map { [localization.string($0.token)] } ?? []))
                .joined(separator: " ")
        }
        return switch row.status {
        case .installed: localization.localized("host.modules.installed")
        case .starting: localization.localized("host.modules.starting")
        case .updating(let version, let hold): waiting("host.modules.updating", [version], hold)
        case .removing(let hold): waiting("host.modules.removing", [], hold)
        case .refused(let reason): localization.string(reason)
        }
    }
}

extension TrainerPackLibrary.Status {
    var isRemoving: Bool { if case .removing = self { true } else { false } }
}

extension TrainerGameHold {
    var token: TrainerTextToken {
        let reason = switch self {
        case .connected: "connected"
        case .toolWindow: "toolWindow"
        case .saveUnconfirmed: "saveUnconfirmed"
        case .editing: "editing"
        case .gameRunning, .targetRestartRequired: "gameRunning"
        case .quitting, .changing, .busy: "busy"
        }
        return TrainerTextToken(key: "host.modules.hold." + reason)
    }
}

/// Shows the modules sheet and takes modules dropped anywhere on the window.
package struct TrainerPacksPresentation: ViewModifier {
    @ObservedObject var library: TrainerPackLibrary

    package init(library: TrainerPackLibrary) { _library = ObservedObject(wrappedValue: library) }

    package func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                library.install(urls)
                library.isPresented = true
                return !urls.isEmpty
            }
            .sheet(isPresented: $library.isPresented) {
                TrainerPacksView(library: library) { library.isPresented = false }
            }
    }
}

package struct TrainerPacksCommands: Commands {
    @ObservedObject private var library: TrainerPackLibrary
    @ObservedObject private var localization: TrainerLocalizationStore

    package init(library: TrainerPackLibrary, localization: TrainerLocalizationStore) {
        _library = ObservedObject(wrappedValue: library)
        _localization = ObservedObject(wrappedValue: localization)
    }

    package var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(localization.localized("host.modules.menu")) { library.isPresented = true }
        }
    }
}
