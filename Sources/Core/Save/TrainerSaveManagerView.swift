import SwiftUI

struct TrainerSaveManagerView: View {
    @ObservedObject var model: TrainerSaveManagerModel
    var managedBackupEditor: (@MainActor (TrainerSaveSnapshot) -> TrainerToolWindowContent)? = nil
    var currentEditor: TrainerManagementAction? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.trainerToolWindows) private var toolWindows
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private struct RenameDraft: Identifiable {
        let id = UUID()
        let snapshot: TrainerSaveSnapshot
        var text: String
    }

    @State private var selectedIDs: Set<String> = []
    @State private var revealedRequest: UUID?
    @State private var rename: RenameDraft?
    @State private var pendingRenameNames: [String: String] = [:]
    @State private var review: Review?
    @State private var snapshotsToDelete: [TrainerSaveSnapshot]?
    @State private var leftoverToDelete: TrainerSaveLeftover?

    private enum NoticeTarget: Hashable {
        case top, retry(UUID?), cancel(UUID?), show, clear(UUID), delete(UUID)
    }
    @FocusState private var focusedNotice: NoticeTarget?

    private struct Review: Identifiable {
        enum Subject {
            case restore(TrainerSaveSnapshot)
            case retention
        }
        let id = UUID()
        let subject: Subject
    }

    private var reviewing: Bool {
        review != nil || snapshotsToDelete != nil || leftoverToDelete != nil
    }

    private var statusContent: some View {
        VStack(alignment: .leading, spacing: theme.sheetSpacing) {
            if !model.error.isEmpty {
                TrainerMessageBanner(text: localization.presentation(model.error, arguments: model.errorArguments), icon: .warning, color: theme.warning)
            } else if !model.notice.isEmpty {
                TrainerMessageBanner(text: localization.presentation(model.notice, arguments: model.noticeArguments), icon: .success, color: theme.success)
            }
            if !model.observationWarning.isEmpty {
                TrainerMessageBanner(text: localization.localized(model.observationWarning), icon: .warning, color: theme.warning)
            }

            if let pending = model.pendingRestore {
                let reviewID = model.pendingReviewID
                let color = pending.needsAttention ? theme.warning : theme.deferred
                TrainerInlineNotice(color: color) {
                    HStack(spacing: theme.compactControlSpacing) {
                        TrainerGlyph(TrainerSemanticIcon.Tool.saveHistory)
                        Text(pendingRestoreText(pending))
                            .font(.caption)
                            .foregroundStyle(color)
                        Spacer()
                        if pending.canRetryWhileRunning, !pending.blocksRestore, pending.snapshotID != nil {
                            Button(localization.localized("host.save.retryRestore")) {
                                model.retryStaged(reviewID: reviewID)
                            }
                            .disabled(model.busy || reviewID == nil)
                            .focused($focusedNotice, equals: .retry(reviewID))
                            .id(NoticeTarget.retry(reviewID))
                        }
                        if pending.newerSchemaVersion == nil && !pending.unreadable {
                            Button(localization.localized(pending.indeterminate ? "host.clearStatus" : "host.cancel")) {
                                model.cancelStaged(reviewID: reviewID)
                            }
                            .disabled(model.busy || reviewID == nil)
                            .focused($focusedNotice, equals: .cancel(reviewID))
                            .id(NoticeTarget.cancel(reviewID))
                        }
                    }
                }
                // AppKit must not reuse an old Retry or Cancel for a new queue.
                .id(reviewID)
            }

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
                            .focused($focusedNotice, equals: .show)
                            .id(NoticeTarget.show)
                    }
                }
            }

            leftoverNotice("setAsideRestore", text: "host.save.leftover.setAsideRestore")
            leftoverNotice("interruptedCapture", text: "host.save.leftover.interruptedCapture")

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
                        .focused($focusedNotice, equals: .clear(write.id))
                    }
                }
                .id(NoticeTarget.clear(write.id))
            }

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
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        TrainerSheetScaffold(title: localization.localized("host.saveManagement"), icon: TrainerSemanticIcon.Tool.saveManagement, width: 780) {
            if model.busy { TrainerLoadingIndicator() }
            Button { model.reveal() } label: { Label(localization.localized("host.save.openFolder"), trainerIcon: TrainerSemanticIcon.Tool.saveFolder) }
                .disabled(model.busy)
            Button { model.refresh() } label: { Label(localization.localized("host.refresh"), trainerIcon: .refresh) }
                .disabled(model.busy)
            Button {
                guard !reviewing, !model.busy, model.retention?.writtenByNewerVersion == false else { return }
                review = Review(subject: .retention)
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
        } content: {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    statusContent.id(NoticeTarget.top)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Reveal each new result or keyboard target once. A persistent
                // warning or focus must not pull a manual scroll back.
                .onChange(of: [model.error, model.notice, model.observationWarning]) { old, new in
                    if new.contains(where: { !$0.isEmpty && !old.contains($0) }) {
                        proxy.scrollTo(NoticeTarget.top, anchor: .top)
                    }
                }
                .onChange(of: model.unconfirmedWrites.map(\.id)) { old, new in
                    if let id = new.last, !old.contains(id) { proxy.scrollTo(NoticeTarget.clear(id)) }
                }
                .onChange(of: focusedNotice) { _, control in
                    if let control { proxy.scrollTo(control) }
                }
            }
            // Keep short summaries compact and leave space for backup history.
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)

            TrainerSection(title: localization.localized("host.save.history"), icon: TrainerSemanticIcon.Tool.saveHistory) {
                if let currentEditor {
                    Button(action: currentEditor.perform) {
                        Label(currentEditor.searchTitleKey.map { localization.string($0) } ?? currentEditor.title, trainerIcon: currentEditor.icon)
                    }
                    .disabled(model.busy || reviewing || !currentEditor.isEnabled)
                    .accessibilityIdentifier("trainer.save.openEditor")
                }
            } content: {
                VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                    if !selectedIDs.isEmpty {
                        selectionActions
                    }

                    if let target = model.revealRequest, !model.busy, model.error.isEmpty,
                       !model.snapshots.contains(where: { $0.byteID == target.byteID }) {
                        TrainerMessageBanner(
                            text: localization.localized("host.save.backupNotFound", arguments: [target.snapshotID]),
                            icon: .warning, color: theme.warning
                        )
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            if model.snapshots.isEmpty {
                                // A list that could not be read is not an empty one.
                                if model.error.isEmpty { TrainerEmptyState(text: localization.localized("host.save.empty")) }
                            } else {
                                LazyVStack(spacing: 1) {
                                    ForEach(model.snapshots, id: \.byteID) { snapshot in
                                        snapshotRow(snapshot)
                                            .overlay {
                                                if model.revealRequest?.byteID == snapshot.byteID {
                                                    RoundedRectangle(cornerRadius: theme.controlCornerRadius)
                                                        .strokeBorder(theme.accent, lineWidth: 1)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                            .id(snapshot.byteID)
                                    }
                                }
                                .trainerGroupedRows()
                            }
                        }
                        .onChange(of: model.revealRequest, initial: true) { _, _ in revealBackup(proxy) }
                        .onChange(of: model.snapshots) { _, _ in revealBackup(proxy) }
                        .onChange(of: model.busy) { _, _ in revealBackup(proxy) }
                    }
                }
                .frame(minHeight: 320, maxHeight: 540)
            }
        } footer: {
            HStack {
                Spacer()
                TrainerPrimaryActionButton(
                    title: localization.localized("host.done"),
                    enabled: !model.busy && rename == nil,
                    widthRole: .sheet,
                    action: closeSheet
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .interactiveDismissDisabled(model.busy || rename != nil)
        .trainerSheetDoneGestures(
            enabled: !model.busy && rename == nil && !reviewing,
            outsideWindowClicks: true,
            perform: closeSheet
        )
        .sheet(item: $review) { current in
            // A retired accessibility action must not close or authorize a
            // new review, even if the user reopens the exact same backup.
            let presented = Binding(
                get: { review?.id == current.id },
                set: { if !$0 && review?.id == current.id { review = nil } }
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
            get: { snapshotsToDelete != nil }, set: { if !$0 { snapshotsToDelete = nil } }
        ), presenting: snapshotsToDelete) { snapshots in
            Button(localization.localized("host.cancel"), role: .cancel) {}
            Button(localization.localized("host.deletePermanently"), role: .destructive) {
                let ids = Set(snapshots.map(\.id))
                guard !model.busy, !ids.isEmpty, ids.allSatisfy(model.canDelete),
                      snapshots.allSatisfy(model.isCurrent) else { return }
                selectedIDs.subtract(ids)
                model.delete(ids: ids)
            }
        } message: { snapshots in
            Text(snapshots.count > 1
                 ? localization.localized("host.save.deleteSelectedMessage", arguments: [String(snapshots.count)])
                 : localization.localized("host.save.deleteOneMessage"))
        }
        .alert(localization.localized("host.save.leftover.deleteTitle"), isPresented: Binding(
            get: { leftoverToDelete != nil }, set: { if !$0 { leftoverToDelete = nil } }
        ), presenting: leftoverToDelete) { item in
            Button(localization.localized("host.cancel"), role: .cancel) {}
            Button(localization.localized("host.deletePermanently"), role: .destructive) {
                model.deleteLeftover(item)
            }
        } message: { item in
            Text(localization.localized("host.save.leftover.deleteMessage", arguments: [item.name]))
        }
        .onChange(of: model.snapshots, initial: true) { _, snapshots in
            let current = Set(snapshots.map(\.byteID))
            selectedIDs = selectedIDs.filter { current.contains(Data($0.utf8)) }
            pendingRenameNames = pendingRenameNames.filter { current.contains(Data($0.key.utf8)) }
            if let rename, !model.isCurrent(rename.snapshot) { self.rename = nil }
        }
    }

    @ViewBuilder
    private func leftoverNotice(_ kind: String, text: String) -> some View {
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
                                    guard !reviewing, model.canDeleteLeftover(item) else { return }
                                    leftoverToDelete = item
                                }
                                .disabled(!model.canDeleteLeftover(item))
                                .focused($focusedNotice, equals: .delete(item.id))
                            }
                            .foregroundStyle(.secondary)
                            .id(NoticeTarget.delete(item.id))
                        }
                    }
                }
            }
        }
    }

    private var selectionActions: some View {
        let deletable = selectedIDs.filter(model.canDelete)
        return HStack(spacing: theme.compactControlSpacing) {
            Text(localization.localized("host.selectedCount", arguments: [String(selectedIDs.count)]))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) {
                guard !reviewing, !model.busy, !deletable.isEmpty,
                      selectedIDs.filter(model.canDelete) == deletable else { return }
                let targets = model.snapshots.filter { deletable.contains($0.id) && $0.newerSchemaVersion == nil }
                guard targets.count == deletable.count else { return }
                snapshotsToDelete = targets
            } label: {
                Label(localization.localized("host.deleteSelected"), trainerIcon: .trash)
            }
            .disabled(model.busy || deletable.isEmpty)
        }
        .trainerPanel(padding: 14)
    }

    private func revealBackup(_ proxy: ScrollViewProxy) {
        guard let target = model.revealRequest, target.id != revealedRequest,
              !model.busy, model.error.isEmpty,
              model.snapshots.contains(where: { $0.byteID == target.byteID }) else { return }
        proxy.scrollTo(target.byteID, anchor: .center)
        revealedRequest = target.id
    }

    @ViewBuilder
    private func snapshotRow(_ snapshot: TrainerSaveSnapshot) -> some View {
        TrainerRow(minimumHeight: 82, opacity: snapshot.valid ? 1 : 0.72) {
            HStack(alignment: .center, spacing: 14) {
                TrainerSelectionControl(
                    selected: selectedIDs.contains(snapshot.id),
                    enabled: !model.busy && snapshot.newerSchemaVersion == nil,
                    helpText: localization.localized("host.save.bulkSelectionHelp"),
                    identifier: "trainer.save.select." + snapshot.id
                ) {
                    toggleSelection(snapshot.id)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if let draft = rename, draft.snapshot.byteID == snapshot.byteID {
                            TrainerInlineNameEditor(
                                text: Binding(
                                    get: { rename?.id == draft.id ? rename?.text ?? "" : draft.text },
                                    set: { if rename?.id == draft.id { rename?.text = $0 } }
                                ),
                                placeholder: localization.localized("host.save.namePlaceholder"),
                                onCommit: { commitRename(draft.id) },
                                onCancel: { if rename?.id == draft.id { rename = nil } }
                            )
                            .id(draft.id)
                        } else {
                            Text(displayName(for: snapshot))
                                .font(.headline.weight(.semibold))
                                .lineLimit(1)
                                .onTapGesture(count: 2) { beginRename(snapshot) }
                                .help(localization.localized("host.save.doubleClickRename"))
                        }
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
                        Text(localizedDetails.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if !snapshot.valid {
                        Text(unavailableText(for: snapshot))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 12)

                let issue = restoreIssue(snapshot)
                Button(localization.localized("host.restore")) {
                    guard !reviewing, model.canRestore(snapshot) else { return }
                    review = Review(subject: .restore(snapshot))
                }
                .buttonStyle(.bordered)
                .disabled(model.busy || issue != nil)
                .help(issue ?? "")

                TrainerOverflowMenu(enabled: !model.busy) {
                    if let managedBackupEditor {
                        Button {
                            guard !reviewing, !model.busy, snapshot.valid, model.isCurrent(snapshot) else { return }
                            toolWindows.open("managed-backup-editor-" + snapshot.id,
                                             localization.localized("host.save.edit") + " · " + displayName(for: snapshot)) {
                                managedBackupEditor(snapshot)
                            }
                        } label: {
                            Label(localization.localized("host.save.edit"), trainerIcon: .edit)
                        }
                        .disabled(!snapshot.valid || !model.isCurrent(snapshot))
                    }
                    if snapshot.valid && snapshot.origin == "automaticPreEdit" && snapshot.retentionEligible {
                        Button {
                            guard !reviewing else { return }
                            model.protect(snapshot, protected: !snapshot.protected)
                        } label: {
                            Label(localization.localized(snapshot.protected ? "host.save.allowAutomaticCleanup" : "host.save.keepBackup"), trainerIcon: snapshot.protected ? .unlock : .lock)
                        }
                        .disabled(!model.isCurrent(snapshot))
                    }
                    if snapshot.newerSchemaVersion == nil {
                        Button {
                            beginRename(snapshot)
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
                            guard !reviewing, !model.busy, model.canDelete(snapshot.id),
                                  model.isCurrent(snapshot) else { return }
                            snapshotsToDelete = [snapshot]
                        } label: {
                            Label(localization.localized("host.delete"), trainerIcon: .trash)
                        }
                        .disabled(!model.canDelete(snapshot.id))
                    }
                }
                // AppKit may keep tracking the old menu across a list update.
                // Never retarget that menu to the replacement row.
                .id(snapshot.observationID)
            }
        }
    }

    private func bytes(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary)
    }

    private var deleteTitle: String {
        localization.localized((snapshotsToDelete?.count ?? 0) > 1 ? "host.save.deleteSelectedTitle" : "host.save.deleteTitle")
    }

    private func unavailableText(for snapshot: TrainerSaveSnapshot) -> String {
        guard let version = snapshot.newerSchemaVersion else { return localization.localized("host.save.invalidBackup") }
        return localization.localized("host.save.newerBackup", arguments: [version])
    }

    private func restoreIssue(_ snapshot: TrainerSaveSnapshot) -> String? {
        if !snapshot.valid { return unavailableText(for: snapshot) }
        guard model.isCurrent(snapshot) else { return localization.localized("host.save.error.incomplete") }
        guard let pending = model.pendingRestore, pending.blocksRestore else { return nil }
        return pendingRestoreText(pending)
    }

    private func pendingRestoreText(_ pending: TrainerPendingRestore) -> String {
        if let version = pending.newerSchemaVersion {
            return localization.localized("host.save.pendingNewer", arguments: [version])
        }
        if pending.unreadable { return localization.localized("host.save.error.stagedUnreadable") }
        if pending.indeterminate {
            return localization.localized("host.save.pendingIndeterminate")
        }
        let snapshotID = pending.snapshotID!
        let name = model.snapshots.first(where: { $0.id.utf8.elementsEqual(snapshotID.utf8) })?
            .displayName(for: localization.language.rawValue) ?? snapshotID
        let key = pending.backupUnavailable ? "host.save.pendingUnavailable"
            : pending.canRetryWhileRunning ? "host.save.pendingRetry" : "host.save.pendingWaiting"
        return localization.localized(key, arguments: [name])
    }

    private func toggleSelection(_ id: String) {
        guard !reviewing, !model.busy else { return }
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func displayName(for snapshot: TrainerSaveSnapshot) -> String {
        pendingRenameNames[snapshot.id] ?? snapshot.displayName(for: localization.language.rawValue)
    }

    private func beginRename(_ snapshot: TrainerSaveSnapshot) {
        guard !reviewing, !model.busy, model.isCurrent(snapshot) else { return }
        rename = RenameDraft(snapshot: snapshot, text: displayName(for: snapshot))
    }

    private func commitRename(_ draftID: UUID) {
        guard let draft = rename, draft.id == draftID else { return }
        rename = nil
        let clean = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reviewing, !clean.isEmpty, model.isCurrent(draft.snapshot),
              !clean.utf8.elementsEqual(displayName(for: draft.snapshot).utf8) else { return }
        let id = draft.snapshot.id
        pendingRenameNames[id] = clean
        model.rename(draft.snapshot, name: clean) { _ in
            pendingRenameNames.removeValue(forKey: id)
        }
    }

    private func closeSheet() {
        guard !model.busy, rename == nil, !reviewing else { return }
        if let closeWindow { closeWindow() } else { dismiss() }
    }
}

private struct TrainerSaveRestoreConfirmationView: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @ObservedObject var model: TrainerSaveManagerModel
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
                Button(localization.localized("host.cancel"), action: onCancel)
                    .keyboardShortcut(.defaultAction)
                TrainerPrimaryActionButton(title: localization.localized("host.restore"), enabled: restoreEnabled,
                                           widthRole: .sheet, action: onRestore)
                    .help(restoreHelp)
            }
        }
        .trainerSheetDoneGestures(perform: onCancel)
    }
}
