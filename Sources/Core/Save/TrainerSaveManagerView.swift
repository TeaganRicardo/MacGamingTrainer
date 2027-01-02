import Observation
import SwiftUI

/// What the player is doing in one Manager window. None of it is inventory, and
/// each row follows only its own part.
@MainActor @Observable
final class TrainerSaveManagerDesk {
    /// A name being typed. Only its text field follows the text.
    @MainActor @Observable
    final class Rename: Identifiable {
        nonisolated let id = UUID()
        let snapshot: TrainerSaveSnapshot
        var text: String

        init(snapshot: TrainerSaveSnapshot, text: String) {
            self.snapshot = snapshot
            self.text = text
        }
    }

    struct Review: Identifiable {
        enum Subject {
            case restore(TrainerSaveSnapshot)
            case retention
        }
        let id = UUID()
        let subject: Subject
    }

    private(set) var selectedIDs: Set<String> = []
    private let selection = TrainerPackFlags()
    private(set) var isRenaming = false
    @ObservationIgnored private(set) var rename: Rename?
    private let renames = TrainerKeyedFields<Data, Rename>(same: ===)
    /// Names that were sent and not confirmed yet.
    private let sentNames = TrainerKeyedFields<String, String>.inputValues()
    var review: Review?
    var snapshotsToDelete: [TrainerSaveSnapshot]?
    var leftoverToDelete: TrainerSaveLeftover?
    @ObservationIgnored var revealedRequest: UUID?

    var reviewing: Bool { review != nil || snapshotsToDelete != nil || leftoverToDelete != nil }

    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    func select(_ ids: Set<String>) {
        guard ids != selectedIDs else { return }
        selectedIDs = ids
        selection.members = ids
    }

    func rename(of snapshot: TrainerSaveSnapshot) -> Rename? { renames[snapshot.byteID] }

    func begin(_ next: Rename?) {
        rename = next
        isRenaming = next != nil
        renames.replace(with: next.map { [$0.snapshot.byteID: $0] } ?? [:])
    }

    func name(of snapshot: TrainerSaveSnapshot, language: TrainerPresentationLanguage) -> String {
        sentNames[snapshot.id] ?? snapshot.displayName(for: language.rawValue)
    }

    func send(_ name: String?, for id: String) { sentNames[id] = name }

    func keepOnly(_ model: TrainerSaveManagerModel) {
        let current = Set(model.snapshots.map(\.byteID))
        select(selectedIDs.filter { current.contains(Data($0.utf8)) })
        sentNames.removeAll { !current.contains(Data($0.utf8)) }
        if let rename, !model.isCurrent(rename.snapshot) { begin(nil) }
    }
}

private enum NoticeTarget: Hashable {
    case top, retry(UUID?), cancel(UUID?), show, clear(UUID), delete(UUID)
}

private func bytes(_ value: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary)
}

@MainActor
private extension TrainerPendingRestore {
    func text(in model: TrainerSaveManagerModel, _ localization: TrainerLocalizationStore) -> String {
        if let version = newerSchemaVersion {
            return localization.localized("host.save.pendingNewer", arguments: [version])
        }
        if unreadable { return localization.localized("host.save.error.stagedUnreadable") }
        if indeterminate {
            return localization.localized("host.save.pendingIndeterminate")
        }
        let snapshotID = snapshotID!
        let name = model.snapshots.first(where: { $0.id.utf8.elementsEqual(snapshotID.utf8) })?
            .displayName(for: localization.language.rawValue) ?? snapshotID
        let key = backupUnavailable ? "host.save.pendingUnavailable"
            : canRetryWhileRunning ? "host.save.pendingRetry" : "host.save.pendingWaiting"
        return localization.localized(key, arguments: [name])
    }
}

/// The window only arranges its parts. Each part follows its own share of the
/// inventory and of the desk, so a keystroke, a selected row or a new notice
/// leaves the other rows, their menus and the scroll positions alone.
struct TrainerSaveManagerView: View {
    let model: TrainerSaveManagerModel
    var managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)? = nil
    var currentEditor: TrainerManagementAction? = nil
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State var desk = TrainerSaveManagerDesk()

    var body: some View {
        TrainerSheetScaffold(title: localization.localized("host.saveManagement"), icon: TrainerSemanticIcon.Tool.saveManagement, width: 780) {
            TrainerSaveManagerToolbar(model: model, desk: desk)
        } content: {
            TrainerSaveManagerNotices(model: model, desk: desk)
                // Keep short summaries compact and leave space for backup history.
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)

            TrainerSection(title: localization.localized("host.save.history"), icon: TrainerSemanticIcon.Tool.saveHistory) {
                if let currentEditor {
                    TrainerSaveManagerEditorButton(model: model, desk: desk, action: currentEditor)
                }
            } content: {
                VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                    TrainerSaveManagerSelectionActions(model: model, desk: desk)
                    TrainerSaveManagerMissingReveal(model: model)
                    ScrollViewReader { proxy in
                        ScrollView {
                            TrainerSaveManagerHistory(model: model, desk: desk, managedBackupEditor: managedBackupEditor)
                        }
                        .modifier(TrainerSaveManagerReveal(model: model, desk: desk, proxy: proxy))
                    }
                }
                .frame(minHeight: 320, maxHeight: 540)
            }
        } footer: {
            TrainerSaveManagerFooter(model: model, desk: desk)
        }
        .modifier(TrainerSaveManagerDismissal(model: model, desk: desk))
        .modifier(TrainerSaveManagerQuestions(model: model, desk: desk))
        .modifier(TrainerSaveManagerUpkeep(model: model, desk: desk))
    }
}

private struct TrainerSaveManagerToolbar: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if model.busy { TrainerLoadingIndicator() }
        Button { model.reveal() } label: { Label(localization.localized("host.save.openFolder"), trainerIcon: TrainerSemanticIcon.Tool.saveFolder) }
            .disabled(model.busy)
        Button { model.refresh() } label: { Label(localization.localized("host.refresh"), trainerIcon: .refresh) }
            .disabled(model.busy)
        Button {
            guard !desk.reviewing, !model.busy, model.retention?.writtenByNewerVersion == false else { return }
            desk.review = .init(subject: .retention)
        } label: {
            Label(localization.localized("host.save.retention.title"), trainerIcon: TrainerSemanticIcon.Tool.retention)
        }
        // The sheet would show and save this version's defaults over the newer policy.
        .disabled(model.busy || model.retention?.writtenByNewerVersion != false)
        TrainerPrimaryActionButton(
            title: localization.localized("host.save.createBackup"),
            enabled: !model.busy,
            widthRole: .sheet,
            action: { model.backup() }
        )
    }
}

// MARK: Notices

private struct TrainerSaveManagerNotices: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    @Environment(\.trainerTheme) private var theme
    @FocusState private var focusedNotice: NoticeTarget?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: theme.sheetSpacing) {
                    TrainerSaveManagerFeedback(model: model)
                    TrainerSaveManagerPendingRestore(model: model, focusedNotice: $focusedNotice)
                    TrainerSaveManagerRecoveryCopies(model: model, focusedNotice: $focusedNotice)
                    TrainerSaveManagerLeftovers(model: model, desk: desk, kind: "setAsideRestore",
                                                text: "host.save.leftover.setAsideRestore", focusedNotice: $focusedNotice)
                    TrainerSaveManagerLeftovers(model: model, desk: desk, kind: "interruptedCapture",
                                                text: "host.save.leftover.interruptedCapture", focusedNotice: $focusedNotice)
                    TrainerSaveManagerUnconfirmedWrites(model: model, focusedNotice: $focusedNotice)
                    TrainerSaveManagerUsage(model: model)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .id(NoticeTarget.top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(TrainerSaveManagerNoticeReveal(model: model, proxy: proxy))
            .onChange(of: focusedNotice) { _, control in
                if let control { proxy.scrollTo(control) }
            }
        }
    }
}

/// Reveal each new result or keyboard target once. A persistent
/// warning or focus must not pull a manual scroll back.
private struct TrainerSaveManagerNoticeReveal: ViewModifier {
    let model: TrainerSaveManagerModel
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .onChange(of: [model.error, model.notice, model.observationWarning]) { old, new in
                if new.contains(where: { !$0.isEmpty && !old.contains($0) }) {
                    proxy.scrollTo(NoticeTarget.top, anchor: .top)
                }
            }
            .onChange(of: model.unconfirmedWrites.map(\.id)) { old, new in
                if let id = new.last, !old.contains(id) { proxy.scrollTo(NoticeTarget.clear(id)) }
            }
    }
}

private struct TrainerSaveManagerFeedback: View {
    let model: TrainerSaveManagerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if !model.error.isEmpty {
            TrainerMessageBanner(text: localization.presentation(model.error, arguments: model.errorArguments), icon: .warning, color: theme.warning)
        } else if !model.notice.isEmpty {
            TrainerMessageBanner(text: localization.presentation(model.notice, arguments: model.noticeArguments), icon: .success, color: theme.success)
        }
        if !model.observationWarning.isEmpty {
            TrainerMessageBanner(text: localization.localized(model.observationWarning), icon: .warning, color: theme.warning)
        }
    }
}

private struct TrainerSaveManagerPendingRestore: View {
    let model: TrainerSaveManagerModel
    let focusedNotice: FocusState<NoticeTarget?>.Binding
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if let pending = model.pendingRestore {
            let reviewID = model.pendingReviewID
            let color = pending.needsAttention ? theme.warning : theme.deferred
            TrainerInlineNotice(color: color) {
                HStack(spacing: theme.compactControlSpacing) {
                    TrainerGlyph(TrainerSemanticIcon.Tool.saveHistory)
                    Text(pending.text(in: model, localization))
                        .font(.caption)
                        .foregroundStyle(color)
                    Spacer()
                    if pending.canRetryWhileRunning, !pending.blocksRestore, pending.snapshotID != nil {
                        Button(localization.localized("host.save.retryRestore")) {
                            model.retryStaged(reviewID: reviewID)
                        }
                        .disabled(model.busy || reviewID == nil)
                        .focused(focusedNotice, equals: .retry(reviewID))
                        .id(NoticeTarget.retry(reviewID))
                    }
                    if pending.newerSchemaVersion == nil && !pending.unreadable {
                        Button(localization.localized(pending.indeterminate ? "host.clearStatus" : "host.cancel")) {
                            model.cancelStaged(reviewID: reviewID)
                        }
                        .disabled(model.busy || reviewID == nil)
                        .focused(focusedNotice, equals: .cancel(reviewID))
                        .id(NoticeTarget.cancel(reviewID))
                    }
                }
            }
            // AppKit must not reuse an old Retry or Cancel for a new queue.
            .id(reviewID)
        }
    }
}

private struct TrainerSaveManagerRecoveryCopies: View {
    let model: TrainerSaveManagerModel
    let focusedNotice: FocusState<NoticeTarget?>.Binding
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if !model.recoveryPaths.isEmpty {
            TrainerInlineNotice(color: theme.warning) {
                HStack(alignment: .top, spacing: theme.compactControlSpacing) {
                    TrainerGlyph(.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localization.localized("host.save.recoveryCopiesWarning"))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                        Text(model.recoveryPaths.joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(localization.localized("host.show")) { model.revealRecoveryCopies() }
                        .disabled(model.busy)
                        .focused(focusedNotice, equals: .show)
                        .id(NoticeTarget.show)
                }
            }
        }
    }
}

private struct TrainerSaveManagerLeftovers: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let kind: String
    let text: String
    let focusedNotice: FocusState<NoticeTarget?>.Binding
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let items = model.leftovers.filter { $0.kind == kind }
        if !items.isEmpty {
            TrainerInlineNotice(color: theme.warning) {
                HStack(alignment: .top, spacing: theme.compactControlSpacing) {
                    TrainerGlyph(.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localization.localized(text))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                        ForEach(items) { item in
                            HStack(spacing: theme.compactControlSpacing) {
                                Text(item.path.isEmpty ? item.name : item.path)
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                Text(item.storageBytes.map(bytes) ?? localization.localized("host.save.usage.sizeUnknown"))
                                    .font(.caption)
                                Spacer()
                                Button(localization.localized("host.delete"), role: .destructive) {
                                    guard !desk.reviewing, model.canDeleteLeftover(item) else { return }
                                    desk.leftoverToDelete = item
                                }
                                .disabled(!model.canDeleteLeftover(item))
                                .focused(focusedNotice, equals: .delete(item.id))
                            }
                            .foregroundStyle(.secondary)
                            .id(NoticeTarget.delete(item.id))
                        }
                    }
                }
            }
        }
    }
}

private struct TrainerSaveManagerUnconfirmedWrites: View {
    let model: TrainerSaveManagerModel
    let focusedNotice: FocusState<NoticeTarget?>.Binding
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        ForEach(model.unconfirmedWrites) { write in
            TrainerInlineNotice(color: theme.warning) {
                HStack(alignment: .top, spacing: theme.compactControlSpacing) {
                    TrainerGlyph(.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localization.localized(write.operation)).font(.caption.bold())
                        Text(localization.localized("host.save.error.writeUnconfirmed"))
                            .font(.caption)
                    }
                    .foregroundStyle(theme.warning)
                    Spacer()
                    Button(localization.localized("host.clearStatus")) {
                        model.acknowledgeUnconfirmedWrite(id: write.id)
                    }
                    .focused(focusedNotice, equals: .clear(write.id))
                }
            }
            .id(NoticeTarget.clear(write.id))
        }
    }
}

private struct TrainerSaveManagerUsage: View {
    let model: TrainerSaveManagerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if let usage = model.storageUsage {
            VStack(alignment: .leading, spacing: 4) {
                Text(localization.localized(usage.snapshotCount == 1 ? "host.save.usage.totalOne" : "host.save.usage.total",
                                            arguments: [String(usage.snapshotCount), bytes(usage.snapshotBytes)]))
                Text(localization.localized(usage.automaticCount == 1 ? "host.save.usage.automaticOne" : "host.save.usage.automatic",
                                            arguments: [String(usage.automaticCount), bytes(usage.automaticBytes),
                                                        String(usage.protectedCount), bytes(usage.protectedBytes)]))
                Text(localization.localized("host.save.usage.recovery", arguments: [String(usage.recoveryCount), bytes(usage.recoveryBytes)]))
                if usage.interruptedCount > 0 {
                    Text(localization.localized("host.save.usage.interrupted", arguments: [String(usage.interruptedCount), bytes(usage.interruptedBytes)]))
                }
                if usage.unknownSizes > 0 {
                    Text(localization.localized("host.save.usage.unknown")).foregroundStyle(theme.warning)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let retention = model.retention {
            if retention.overBudget {
                TrainerMessageBanner(text: localization.localized("host.save.retention.overBudget"), icon: .warning, color: theme.warning)
            }
            if !retention.warning.isEmpty {
                TrainerMessageBanner(text: localization.localized("host.save.retention.warning." + retention.warning), icon: .warning, color: theme.warning)
            }
        }
    }
}

// MARK: History

private struct TrainerSaveManagerEditorButton: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let action: TrainerManagementAction
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        Button(action: action.perform) {
            Label(action.searchTitleKey.map { localization.string($0) } ?? action.title, trainerIcon: action.icon)
        }
        .disabled(model.busy || desk.reviewing || !action.isEnabled)
        .accessibilityIdentifier("trainer.save.openEditor")
    }
}

private struct TrainerSaveManagerSelectionActions: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if !desk.selectedIDs.isEmpty {
            let deletable = desk.selectedIDs.filter(model.canDelete)
            HStack(spacing: theme.compactControlSpacing) {
                Text(localization.localized("host.selectedCount", arguments: [String(desk.selectedIDs.count)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    guard !desk.reviewing, !model.busy, !deletable.isEmpty,
                          desk.selectedIDs.filter(model.canDelete) == deletable else { return }
                    let targets = model.snapshots.filter { deletable.contains($0.id) && $0.newerSchemaVersion == nil }
                    guard targets.count == deletable.count else { return }
                    desk.snapshotsToDelete = targets
                } label: {
                    Label(localization.localized("host.deleteSelected"), trainerIcon: .trash)
                }
                .disabled(model.busy || deletable.isEmpty)
            }
            .trainerPanel(padding: 14)
        }
    }
}

private struct TrainerSaveManagerMissingReveal: View {
    let model: TrainerSaveManagerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if let target = model.revealRequest, !model.busy, model.error.isEmpty,
           !model.snapshots.contains(where: { $0.byteID == target.byteID }) {
            TrainerMessageBanner(
                text: localization.localized("host.save.backupNotFound", arguments: [target.snapshotID]),
                icon: .warning, color: theme.warning
            )
        }
    }
}

private struct TrainerSaveManagerHistory: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)?
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if model.snapshots.isEmpty {
            // A list that could not be read is not an empty one.
            if model.error.isEmpty { TrainerEmptyState(text: localization.localized("host.save.empty")) }
        } else {
            LazyVStack(spacing: 1) {
                ForEach(model.snapshots, id: \.byteID) { snapshot in
                    TrainerSaveManagerRow(model: model, desk: desk, snapshot: snapshot, managedBackupEditor: managedBackupEditor)
                        .overlay { TrainerSaveManagerRevealMark(model: model, byteID: snapshot.byteID) }
                        .id(snapshot.byteID)
                }
            }
            .trainerGroupedRows()
        }
    }
}

private struct TrainerSaveManagerReveal: ViewModifier {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .onChange(of: model.revealRequest, initial: true) { _, _ in reveal() }
            .onChange(of: model.snapshots) { _, _ in reveal() }
            .onChange(of: model.busy) { _, _ in reveal() }
    }

    private func reveal() {
        guard let target = model.revealRequest, target.id != desk.revealedRequest,
              !model.busy, model.error.isEmpty,
              model.snapshots.contains(where: { $0.byteID == target.byteID }) else { return }
        proxy.scrollTo(target.byteID, anchor: .center)
        desk.revealedRequest = target.id
    }
}

private struct TrainerSaveManagerRevealMark: View {
    let model: TrainerSaveManagerModel
    let byteID: Data
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        if model.revealRequest?.byteID == byteID {
            RoundedRectangle(cornerRadius: theme.controlCornerRadius)
                .strokeBorder(theme.accent, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Summary lines are independent display entries, not an account or slot identity.
struct TrainerSaveBackupDetails: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let details: [String]

    @MainActor
    static func displayLines(_ details: [String], localization: TrainerLocalizationStore) -> [String] {
        // Save descriptions may reserve their last line for the number of omitted summaries.
        let omitted = details.last.flatMap { line -> Int? in
            guard line.first == "+", let count = Int(line.dropFirst()), count > 0,
                  line == "+\(count)" else { return nil }
            return count
        }
        let summaries = omitted == nil ? details : Array(details.dropLast())
        // Two entries can have the same slot name. A display-order number distinguishes
        // those lines without implying that we know the underlying account.
        var lines = summaries.count > 1 ? summaries.enumerated().map { "\($0.offset + 1). \($0.element)" } : summaries
        if let omitted {
            lines.append(localization.localized(omitted == 1 ? "host.save.summaryOmittedOne" : "host.save.summaryOmitted",
                                                arguments: [String(omitted)]))
        }
        return lines
    }

    var body: some View {
        let lines = Self.displayLines(details, localization: localization)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { entry in
                Text(entry.element)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help((lines + [localization.localized("host.save.summaryAvailability")]).joined(separator: "\n"))
    }
}

/// What the backup is. Its controls follow their own state.
private struct TrainerSaveManagerRow: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let snapshot: TrainerSaveSnapshot
    let managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)?
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerRow(minimumHeight: 82, opacity: snapshot.valid ? 1 : 0.72) {
            HStack(alignment: .center, spacing: 14) {
                TrainerSaveManagerRowSelection(model: model, desk: desk, snapshot: snapshot)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TrainerSaveManagerRowName(model: model, desk: desk, snapshot: snapshot)
                        if snapshot.hot {
                            TrainerPillBadge(text: localization.localized("host.save.hotBackup"), color: theme.info)
                        }
                    }

                    HStack(spacing: 6) {
                        if !snapshot.createdAt.isEmpty {
                            Text(snapshot.createdAt.replacingOccurrences(of: "T", with: " "))
                            Text("·")
                        }
                        Text(localization.localized(snapshot.fileCount == 1 ? "host.save.fileCountOne" : "host.save.fileCount",
                                                    arguments: [String(snapshot.fileCount)]))
                        Text("·")
                        Text(snapshot.storageBytes.map(bytes) ?? localization.localized("host.save.usage.sizeUnknown"))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Text(localization.localized("host.save.origin." + snapshot.origin) +
                         (snapshot.origin == "automaticPreEdit" && (snapshot.protected || !snapshot.retentionEligible)
                          ? " · " + localization.localized(snapshot.protected ? "host.save.protected" : "host.save.recoveryProtected") : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    let localizedDetails = snapshot.displayDetails(for: localization.language.rawValue)
                    if !localizedDetails.isEmpty {
                        TrainerSaveBackupDetails(details: localizedDetails)
                    }

                    if !snapshot.valid {
                        Text(snapshot.unavailableText(localization))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 12)

                TrainerSaveManagerRowRestore(model: model, desk: desk, snapshot: snapshot)
                TrainerSaveManagerRowMenu(model: model, desk: desk, snapshot: snapshot, managedBackupEditor: managedBackupEditor)
                    // AppKit may keep tracking the old menu across a list update.
                    // Never retarget that menu to the replacement row.
                    .id(snapshot.observationID)
            }
        }
    }
}

private extension TrainerSaveSnapshot {
    @MainActor
    func unavailableText(_ localization: TrainerLocalizationStore) -> String {
        guard let version = newerSchemaVersion else { return localization.localized("host.save.invalidBackup") }
        return localization.localized("host.save.newerBackup", arguments: [version])
    }
}

private struct TrainerSaveManagerRowSelection: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let snapshot: TrainerSaveSnapshot
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerSelectionControl(
            selected: desk.isSelected(snapshot.id),
            enabled: !model.busy && snapshot.newerSchemaVersion == nil,
            helpText: localization.localized("host.save.bulkSelectionHelp"),
            identifier: "trainer.save.select." + snapshot.id
        ) {
            guard !desk.reviewing, !model.busy else { return }
            desk.select(desk.selectedIDs.symmetricDifference([snapshot.id]))
        }
    }
}

private struct TrainerSaveManagerRowName: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let snapshot: TrainerSaveSnapshot
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if let draft = desk.rename(of: snapshot) {
            TrainerSaveManagerRenameField(model: model, desk: desk, draft: draft)
                .id(draft.id)
        } else {
            Text(desk.name(of: snapshot, language: localization.language))
                .font(.headline.weight(.semibold))
                .lineLimit(1)
                .onTapGesture(count: 2) { desk.beginRename(snapshot, in: model, language: localization.language) }
                .help(localization.localized("host.save.doubleClickRename"))
        }
    }
}

private struct TrainerSaveManagerRenameField: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    @Bindable var draft: TrainerSaveManagerDesk.Rename
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerInlineNameEditor(
            text: $draft.text,
            placeholder: localization.localized("host.save.namePlaceholder"),
            onCommit: { desk.commit(draft, in: model, language: localization.language) },
            onCancel: { if desk.rename === draft { desk.begin(nil) } }
        )
    }
}

extension TrainerSaveManagerDesk {
    func beginRename(_ snapshot: TrainerSaveSnapshot, in model: TrainerSaveManagerModel, language: TrainerPresentationLanguage) {
        guard !reviewing, !model.busy, model.isCurrent(snapshot) else { return }
        begin(Rename(snapshot: snapshot, text: name(of: snapshot, language: language)))
    }

    func commit(_ draft: Rename, in model: TrainerSaveManagerModel, language: TrainerPresentationLanguage) {
        guard rename === draft else { return }
        begin(nil)
        let clean = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reviewing, !clean.isEmpty, model.isCurrent(draft.snapshot),
              !clean.utf8.elementsEqual(name(of: draft.snapshot, language: language).utf8) else { return }
        let id = draft.snapshot.id
        send(clean, for: id)
        model.rename(draft.snapshot, name: clean) { _ in self.send(nil, for: id) }
    }
}

private struct TrainerSaveManagerRowRestore: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let snapshot: TrainerSaveSnapshot
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private var issue: String? {
        if !snapshot.valid { return snapshot.unavailableText(localization) }
        guard model.isCurrent(snapshot) else { return localization.localized("host.save.error.incomplete") }
        guard let pending = model.pendingRestore, pending.blocksRestore else { return nil }
        return pending.text(in: model, localization)
    }

    var body: some View {
        let issue = issue
        Button(localization.localized("host.restore")) {
            guard !desk.reviewing, model.canRestore(snapshot) else { return }
            desk.review = .init(subject: .restore(snapshot))
        }
        .buttonStyle(.bordered)
        .disabled(model.busy || issue != nil)
        .help(issue ?? "")
    }
}

private struct TrainerSaveManagerRowMenu: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    let snapshot: TrainerSaveSnapshot
    let managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)?
    @Environment(\.trainerToolWindows) private var toolWindows
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerOverflowMenu(enabled: !model.busy) {
            if let managedBackupEditor {
                Button {
                    guard !desk.reviewing, !model.busy, snapshot.valid, model.isCurrent(snapshot) else { return }
                    toolWindows.open("managed-backup-editor-" + snapshot.id,
                                     localization.localized("host.save.edit") + " · " + desk.name(of: snapshot, language: localization.language)) {
                        managedBackupEditor(snapshot)
                    }
                } label: {
                    Label(localization.localized("host.save.edit"), trainerIcon: .edit)
                }
                .disabled(!snapshot.valid || !model.isCurrent(snapshot))
            }
            if snapshot.valid && snapshot.origin == "automaticPreEdit" && snapshot.retentionEligible {
                Button {
                    guard !desk.reviewing else { return }
                    model.protect(snapshot, protected: !snapshot.protected)
                } label: {
                    Label(localization.localized(snapshot.protected ? "host.save.allowAutomaticCleanup" : "host.save.keepBackup"), trainerIcon: snapshot.protected ? .unlock : .lock)
                }
                .disabled(!model.isCurrent(snapshot))
            }
            if snapshot.newerSchemaVersion == nil {
                Button {
                    desk.beginRename(snapshot, in: model, language: localization.language)
                } label: {
                    Label(localization.localized("host.rename"), trainerIcon: .edit)
                }
                .disabled(!model.isCurrent(snapshot))
            }
            Button {
                model.reveal(id: snapshot.id)
            } label: {
                Label(localization.localized("host.showInFinder"), trainerIcon: TrainerSemanticIcon.Tool.saveFolder)
            }
            if snapshot.newerSchemaVersion == nil {
                Divider()
                Button(role: .destructive) {
                    guard !desk.reviewing, !model.busy, model.canDelete(snapshot.id),
                          model.isCurrent(snapshot) else { return }
                    desk.snapshotsToDelete = [snapshot]
                } label: {
                    Label(localization.localized("host.delete"), trainerIcon: .trash)
                }
                .disabled(!model.canDelete(snapshot.id))
            }
        }
    }
}

// MARK: The window

/// Done and Escape close the window under the same condition.
private struct TrainerSaveManagerClose: DynamicProperty {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.trainerCloseToolWindow) private var closeWindow

    @MainActor
    func callAsFunction(_ model: TrainerSaveManagerModel, _ desk: TrainerSaveManagerDesk) {
        guard !model.busy, desk.rename == nil, !desk.reviewing else { return }
        if let closeWindow { closeWindow() } else { dismiss() }
    }
}

private struct TrainerSaveManagerFooter: View {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    private let close = TrainerSaveManagerClose()
    @EnvironmentObject private var localization: TrainerLocalizationStore

    init(model: TrainerSaveManagerModel, desk: TrainerSaveManagerDesk) {
        self.model = model
        self.desk = desk
    }

    var body: some View {
        HStack {
            Spacer()
            TrainerPrimaryActionButton(
                title: localization.localized("host.done"),
                enabled: !model.busy && !desk.isRenaming,
                widthRole: .sheet,
                action: { close(model, desk) }
            )
            .keyboardShortcut(.defaultAction)
        }
    }
}

private struct TrainerSaveManagerDismissal: ViewModifier {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk
    private let close = TrainerSaveManagerClose()

    init(model: TrainerSaveManagerModel, desk: TrainerSaveManagerDesk) {
        self.model = model
        self.desk = desk
    }

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(model.busy || desk.isRenaming)
            .trainerSheetEscape(enabled: !model.busy && !desk.isRenaming && !desk.reviewing) { close(model, desk) }
    }
}

/// Keeps what the player is doing bound to the backups that are still listed.
private struct TrainerSaveManagerUpkeep: ViewModifier {
    let model: TrainerSaveManagerModel
    let desk: TrainerSaveManagerDesk

    func body(content: Content) -> some View {
        content.onChange(of: model.snapshots, initial: true) { _, _ in desk.keepOnly(model) }
    }
}

private struct TrainerSaveManagerQuestions: ViewModifier {
    let model: TrainerSaveManagerModel
    @Bindable var desk: TrainerSaveManagerDesk
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private var deleteTitle: String {
        localization.localized((desk.snapshotsToDelete?.count ?? 0) > 1 ? "host.save.deleteSelectedTitle" : "host.save.deleteTitle")
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $desk.review) { current in
                // A retired accessibility action must not close or authorize a
                // new review, even if the user reopens the exact same backup.
                let presented = Binding(
                    get: { desk.review?.id == current.id },
                    set: { if !$0 && desk.review?.id == current.id { desk.review = nil } }
                )
                Group {
                    switch current.subject {
                    case .restore(let snapshot):
                        TrainerSaveRestoreConfirmationView(model: model, snapshot: snapshot, isPresented: presented)
                    case .retention:
                        TrainerSaveRetentionSettings(model: model, isPresented: presented)
                    }
                }
                .id(current.id)
                .trainerTheme(theme)
            }
            .alert(deleteTitle, isPresented: Binding(
                get: { desk.snapshotsToDelete != nil }, set: { if !$0 { desk.snapshotsToDelete = nil } }
            ), presenting: desk.snapshotsToDelete) { snapshots in
                Button(localization.localized("host.cancel"), role: .cancel) {}
                Button(localization.localized("host.deletePermanently"), role: .destructive) {
                    let ids = Set(snapshots.map(\.id))
                    guard !model.busy, !ids.isEmpty, ids.allSatisfy(model.canDelete),
                          snapshots.allSatisfy(model.isCurrent) else { return }
                    desk.select(desk.selectedIDs.subtracting(ids))
                    model.delete(ids: ids)
                }
            } message: { snapshots in
                Text(snapshots.count > 1
                     ? localization.localized("host.save.deleteSelectedMessage", arguments: [String(snapshots.count)])
                     : localization.localized("host.save.deleteOneMessage"))
            }
            .alert(localization.localized("host.save.leftover.deleteTitle"), isPresented: Binding(
                get: { desk.leftoverToDelete != nil }, set: { if !$0 { desk.leftoverToDelete = nil } }
            ), presenting: desk.leftoverToDelete) { item in
                Button(localization.localized("host.cancel"), role: .cancel) {}
                Button(localization.localized("host.deletePermanently"), role: .destructive) {
                    model.deleteLeftover(item)
                }
            } message: { item in
                Text(localization.localized("host.save.leftover.deleteMessage", arguments: [item.name]))
            }
    }
}

private struct TrainerSaveRestoreConfirmationView: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: TrainerSaveManagerModel
    let snapshot: TrainerSaveSnapshot
    @Binding var isPresented: Bool
    @State private var preserveCurrent = true

    private var restoreEnabled: Bool {
        isPresented && model.canRestore(snapshot)
    }

    private func onCancel() { isPresented = false }

    private func onRestore() {
        guard restoreEnabled else { return }
        isPresented = false
        model.restore(id: snapshot.id, preserveCurrent: preserveCurrent)
    }

    var body: some View {
        let restoreHelp = localization.localized("host.save.restoreExplanation")
        TrainerSheetScaffold(title: localization.localized("host.save.restoreTitle"), icon: .undo, width: 460) {
            EmptyView()
        } content: {
            TrainerSection(title: localization.localized("host.save.restoreOptions"), icon: .undo) {
                VStack(spacing: 1) {
                    TrainerRow {
                        Text(snapshot.displayName(for: localization.language.rawValue))
                            .font(.headline.weight(.semibold))
                    }
                    .help(restoreHelp)
                    TrainerRow {
                        VStack(alignment: .leading, spacing: 4) {
                            TrainerCheckboxControl(
                                title: localization.localized("host.save.preserveCurrent"),
                                isOn: preserveCurrent,
                                onChange: { preserveCurrent = $0 }
                            )
                            Text(localization.localized("host.save.preserveCurrentQueued"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .trainerGroupedRows()
            }
        } footer: {
            HStack {
                Spacer()
                TrainerSecondaryActionButton(title: localization.localized("host.cancel"), widthRole: .sheet,
                                             role: .cancel, action: onCancel)
                TrainerPrimaryActionButton(title: localization.localized("host.restore"), enabled: restoreEnabled,
                                           widthRole: .sheet, action: onRestore)
                    .help(restoreHelp)
            }
        }
        .trainerSheetEscape(perform: onCancel)
    }
}
