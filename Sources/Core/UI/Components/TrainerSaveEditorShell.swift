import AppKit
import SwiftUI

package struct TrainerSaveEditorDocumentOption: Identifiable, Equatable {
    package let id: String
    package let title: String
    fileprivate var byteID: Data { Data(id.utf8) }

    package init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

private struct TrainerSaveEditorDraftProtectionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var trainerSaveEditorDraftProtection: Bool {
        get { self[TrainerSaveEditorDraftProtectionKey.self] }
        set { self[TrainerSaveEditorDraftProtectionKey.self] = newValue }
    }
}

package struct TrainerSaveEditorWindowHeader: View {
    @Environment(\.trainerSaveEditorDraftProtection) private var protectsDrafts
    @Environment(\.trainerTheme) private var theme

    let title: String
    var subtitle: String? = nil
    let busy: Bool
    let refreshTitle: String?
    let refreshEnabled: Bool
    let doneTitle: String
    let doneEnabled: Bool
    let onRefresh: (() -> Void)?
    let onDone: () -> Void

    package init(title: String, subtitle: String? = nil, busy: Bool, refreshTitle: String?, refreshEnabled: Bool, doneTitle: String, doneEnabled: Bool, onRefresh: (() -> Void)?, onDone: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.busy = busy
        self.refreshTitle = refreshTitle
        self.refreshEnabled = refreshEnabled
        self.doneTitle = doneTitle
        self.doneEnabled = doneEnabled
        self.onRefresh = onRefresh
        self.onDone = onDone
    }

    package var body: some View {
        HStack(spacing: theme.sectionSpacing) {
            TrainerGlyph(TrainerSemanticIcon.Tool.saveEditor)
                .font(.title3)
                .foregroundStyle(theme.accent)
            Text(title)
                .font(.title3.weight(.semibold))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if busy {
                TrainerLoadingIndicator()
            }
            Spacer()
            if let refreshTitle, let onRefresh {
                Button(action: onRefresh) {
                    TrainerGlyph(.refresh)
                }
                .buttonStyle(.borderless)
                .disabled(!refreshEnabled)
                .help(refreshTitle)
                .accessibilityIdentifier(refreshTitle)
                .trainerTextEditingCancelRegion(protectsDrafts)
            }
            Button(doneTitle, action: onDone)
                .disabled(!doneEnabled)
                .trainerTextEditingCancelRegion(protectsDrafts)
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.sectionSpacing)
    }
}

/// The same document selector serves the unified bar and the sticky write target.
package struct TrainerSaveEditorDocumentPicker: View {
    @Environment(\.trainerSaveEditorDraftProtection) private var protectsDrafts
    @Environment(\.trainerTheme) private var theme
    let label: String
    let placeholder: String
    @Binding var selection: String
    let options: [TrainerSaveEditorDocumentOption]
    let enabled: Bool
    let cancelsEditing: Bool
    let accessibilityIdentifier: String?

    package init(label: String, placeholder: String, selection: Binding<String>,
                 options: [TrainerSaveEditorDocumentOption], enabled: Bool, cancelsEditing: Bool = false,
                 accessibilityIdentifier: String? = nil) {
        self.label = label
        self.placeholder = placeholder
        self._selection = selection
        self.options = options
        self.enabled = enabled
        self.cancelsEditing = cancelsEditing
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    private var picker: some View {
        // String tags equate different on-disk spellings. A file absent
        // from the listing must not check a replacement or swallow its click.
        let selected = Binding<Data>(
            get: {
                let id = Data(selection.utf8)
                return options.contains { $0.id.utf8.elementsEqual(id) } ? id : Data()
            },
            set: { selection = String(decoding: $0, as: UTF8.self) }
        )
        return Picker(label, selection: selected) {
            Text(placeholder).tag(Data())
            ForEach(options, id: \.byteID) { option in Text(option.title).tag(option.byteID) }
        }
        .labelsHidden()
        .trainerPicker(.form, state: enabled ? .interactive : .unavailable)
        .trainerTextEditingCancelRegion(cancelsEditing && protectsDrafts)
    }

    package var body: some View {
        HStack(spacing: theme.compactControlSpacing) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if let accessibilityIdentifier { picker.accessibilityIdentifier(accessibilityIdentifier) }
            else { picker }
        }
    }
}

package struct TrainerSaveEditorDocumentBar: View {
    @Environment(\.trainerTheme) private var theme
    let source: TrainerSaveEditorDocumentPicker
    let sourceRefreshTitle: String
    let sourceRefreshIdentifier: String
    let sourceEnabled: Bool
    let onRefreshSources: () -> Void
    let target: TrainerSaveEditorDocumentPicker?

    package init(sourceLabel: String, sourcePlaceholder: String, sourceSelection: Binding<String>,
                 sources: [TrainerSaveEditorDocumentOption], sourceEnabled: Bool,
                 sourceRefreshTitle: String, onRefreshSources: @escaping () -> Void,
                 targetLabel: String, targetPlaceholder: String, targetSelection: Binding<String>,
                 targets: [TrainerSaveEditorDocumentOption], targetEnabled: Bool) {
        self.init(source: .init(label: sourceLabel, placeholder: sourcePlaceholder, selection: sourceSelection,
                                options: sources, enabled: sourceEnabled, cancelsEditing: true),
                  sourceRefreshTitle: sourceRefreshTitle, sourceEnabled: sourceEnabled, onRefreshSources: onRefreshSources,
                  target: .init(label: targetLabel, placeholder: targetPlaceholder, selection: targetSelection,
                                options: targets, enabled: targetEnabled))
    }

    /// A sticky target may instead live next to Apply in the shared review header.
    /// The optional accessibility identifier belongs to the native refresh button.
    package init(source: TrainerSaveEditorDocumentPicker, sourceRefreshTitle: String,
                 sourceEnabled: Bool, onRefreshSources: @escaping () -> Void,
                 accessibilityIdentifier sourceRefreshIdentifier: String? = nil,
                 target: TrainerSaveEditorDocumentPicker? = nil) {
        self.source = source
        self.sourceRefreshTitle = sourceRefreshTitle
        self.sourceRefreshIdentifier = sourceRefreshIdentifier ?? sourceRefreshTitle
        self.sourceEnabled = sourceEnabled
        self.onRefreshSources = onRefreshSources
        self.target = target
    }

    package var body: some View {
        HStack(spacing: theme.sectionSpacing) {
            source
            Button(action: onRefreshSources) {
                TrainerGlyph(.refresh)
            }
            .buttonStyle(.borderless)
            .disabled(!sourceEnabled)
            .help(sourceRefreshTitle)
            .accessibilityIdentifier(sourceRefreshIdentifier)
            if let target {
                Divider().frame(height: 20)
                target
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
    }
}

package struct TrainerSaveEditorWorkbenchBar<Scope: View, Trailing: View>: View {
    @Environment(\.trainerTheme) private var theme

    @Binding var search: String
    let searchPlaceholder: String
    let clearLabel: String
    let searchEnabled: Bool
    let loading: Bool
    let onSubmit: () -> Void
    let scope: Scope
    let trailing: Trailing

    package init(
        search: Binding<String>,
        searchPlaceholder: String,
        clearLabel: String,
        searchEnabled: Bool,
        loading: Bool,
        onSubmit: @escaping () -> Void,
        @ViewBuilder scope: () -> Scope,
        @ViewBuilder trailing: () -> Trailing
    ) {
        _search = search
        self.searchPlaceholder = searchPlaceholder
        self.clearLabel = clearLabel
        self.searchEnabled = searchEnabled
        self.loading = loading
        self.onSubmit = onSubmit
        self.scope = scope()
        self.trailing = trailing()
    }

    package var body: some View {
        HStack(spacing: theme.sectionSpacing) {
            TrainerSearchField(
                text: $search,
                placeholder: searchPlaceholder,
                clearLabel: clearLabel,
                onSubmit: onSubmit
            )
            .disabled(!searchEnabled)

            if loading {
                TrainerLoadingIndicator()
            }

            scope
            trailing
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.sectionSpacing)
    }
}

package enum TrainerSaveEditorWorkspacePresentation {
    case split
    case alternate(reviewing: Bool)
}

package struct TrainerSaveEditorWorkspace<Results: View, Paging: View, Review: View>: View {
    @Environment(\.trainerTheme) private var theme

    let identity: AnyHashable?
    let hasReview: Bool
    let busy: Bool
    let showsPaging: Bool
    let presentation: TrainerSaveEditorWorkspacePresentation
    let results: Results
    let paging: Paging
    let review: Review

    package init(
        identity: AnyHashable?,
        hasReview: Bool,
        busy: Bool,
        showsPaging: Bool,
        presentation: TrainerSaveEditorWorkspacePresentation = .split,
        @ViewBuilder results: () -> Results,
        @ViewBuilder paging: () -> Paging,
        @ViewBuilder review: () -> Review
    ) {
        self.identity = identity
        self.hasReview = hasReview
        self.busy = busy
        self.showsPaging = showsPaging
        self.presentation = presentation
        self.results = results()
        self.paging = paging()
        self.review = review()
    }

    package var body: some View {
        switch presentation {
        case .split:
            splitWorkspace
        case .alternate(let reviewing):
            if reviewing && hasReview {
                review
            } else {
                VStack(spacing: 0) {
                    results
                    if showsPaging {
                        Divider()
                        paging.padding(.horizontal, theme.rowHorizontalPadding)
                            .padding(.vertical, theme.inlineRowVerticalPadding)
                    }
                }
            }
        }
    }

    private var splitWorkspace: some View {
        VStack(spacing: 0) {
            // Both lists scroll. Let their viewports shrink when recovery
            // notices need room, keeping the file pickers and Apply visible.
            VStack(spacing: 0) {
                results.id(identity)
            }
            // A new baseline replaces the controls immediately. Animate the
            // review and viewport dimensions without retaining the old fields.
            .transaction(value: identity) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .frame(minHeight: 96, idealHeight: hasReview ? 445 : 610, maxHeight: .infinity)

            if showsPaging {
                Divider()
                paging
                    .padding(.horizontal, theme.rowHorizontalPadding)
                    .padding(.vertical, theme.inlineRowVerticalPadding)
            }

            VStack(spacing: 0) {
                if hasReview {
                    Divider()
                    review
                        .transition(.opacity)
                }
            }
            .frame(minHeight: hasReview ? 120 : 0, maxHeight: hasReview ? 241 : 0, alignment: .top)
            .clipped()
            .allowsHitTesting(hasReview && !busy)
        }
        .animation(TrainerMotion.animation(.disclosure), value: hasReview)
    }
}

package struct TrainerSaveEditorPagingBar: View {
    @Environment(\.trainerTheme) private var theme

    let summary: String
    let previousTitle: String
    let nextTitle: String
    let canPrevious: Bool
    let canNext: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    package init(summary: String, previousTitle: String, nextTitle: String, canPrevious: Bool, canNext: Bool, onPrevious: @escaping () -> Void, onNext: @escaping () -> Void) {
        self.summary = summary
        self.previousTitle = previousTitle
        self.nextTitle = nextTitle
        self.canPrevious = canPrevious
        self.canNext = canNext
        self.onPrevious = onPrevious
        self.onNext = onNext
    }

    package var body: some View {
        HStack(spacing: theme.compactControlSpacing) {
            Text(summary)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onPrevious) {
                Image(systemName: "chevron.left")
            }
            .disabled(!canPrevious)
            .help(previousTitle)
            .accessibilityIdentifier(previousTitle)
            Button(action: onNext) {
                Image(systemName: "chevron.right")
            }
            .disabled(!canNext)
            .help(nextTitle)
            .accessibilityIdentifier(nextTitle)
        }
        .buttonStyle(.borderless)
    }
}

private struct TrainerSaveEditorWindowModifier: ViewModifier {
    let protectsDrafts: Bool

    func body(content: Content) -> some View {
        content
            .frame(width: 980)
            .frame(minHeight: 700, idealHeight: 850, maxHeight: .infinity)
            .trainerSurface(.canvas)
            .trainerDismissTextEditingOnClickAway(preservingWindowClose: protectsDrafts)
    }
}

extension View {
    package func trainerSaveEditorWindow(protectsDrafts: Bool = false) -> some View {
        modifier(TrainerSaveEditorWindowModifier(protectsDrafts: protectsDrafts))
    }

}

package enum TrainerSaveEditorResultPhase: Equatable {
    case source
    case loading
    case empty
    case content
}

package struct TrainerSaveEditorFailureBanner: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    let failures: [TrainerTextToken]
    let topPadding: CGFloat?
    let bottomPadding: CGFloat

    package init(
        failures: [TrainerTextToken],
        topPadding: CGFloat? = nil,
        bottomPadding: CGFloat = 0
    ) {
        self.failures = failures
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
    }

    package var body: some View {
        if !failures.isEmpty {
            TrainerInlineNotice(color: theme.warning, foreground: theme.warning) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(failures.enumerated()), id: \.offset) { _, token in
                        Text(localization.string(token))
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .animation(
                                TrainerMotion.animation(.transientFeedback),
                                value: token
                            )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.top, topPadding ?? theme.controlPadding)
            .padding(.bottom, bottomPadding)
            .transition(.opacity)
        }
    }
}

package struct TrainerSaveEditorRecoveryBanner: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    let message: String
    let recoveryPath: String?
    let unresolved: Bool

    package init(message: String, recoveryPath: String?, unresolved: Bool = false) {
        self.message = message
        self.recoveryPath = recoveryPath
        self.unresolved = unresolved
    }

    package var body: some View {
        if unresolved || recoveryPath?.isEmpty == false {
            TrainerInlineNotice(color: theme.warning) {
                VStack(alignment: .leading, spacing: 4) {
                    let path = recoveryPath.flatMap { $0.isEmpty ? nil : $0 }
                    Text(path == nil ? localization.localized("host.save.error.recoveryUnresolved") : message)
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    if let path {
                        Text(path)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.top, theme.controlPadding)
            .transition(.opacity)
        }
    }
}

package struct TrainerSaveEditorResultContainer<Content: View>: View {

    let phase: TrainerSaveEditorResultPhase
    let sourcePrompt: String
    let emptyPrompt: String
    let content: Content

    package init(
        phase: TrainerSaveEditorResultPhase,
        sourcePrompt: String,
        emptyPrompt: String,
        @ViewBuilder content: () -> Content
    ) {
        self.phase = phase
        self.sourcePrompt = sourcePrompt
        self.emptyPrompt = emptyPrompt
        self.content = content()
    }

    package var body: some View {
        Group {
            switch phase {
            case .source:
                TrainerEmptyState(text: sourcePrompt)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .loading:
                TrainerLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .empty:
                TrainerEmptyState(text: emptyPrompt)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .content:
                content
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(TrainerMotion.animation(.transientFeedback), value: phase)
    }
}

package struct TrainerSaveEditorReviewMode {
    let title: String
    let summary: String
    let reviewing: Bool
    let enabled: Bool
    let accessibilityIdentifier: String
    let onToggle: () -> Void

    package init(title: String, summary: String, reviewing: Bool, enabled: Bool,
                 accessibilityIdentifier: String, onToggle: @escaping () -> Void) {
        self.title = title
        self.summary = summary
        self.reviewing = reviewing
        self.enabled = enabled
        self.accessibilityIdentifier = accessibilityIdentifier
        self.onToggle = onToggle
    }
}

package struct TrainerSaveEditorReviewHeader: View {
    @Environment(\.trainerTheme) private var theme
    let mode: TrainerSaveEditorReviewMode?
    let targetPicker: TrainerSaveEditorDocumentPicker?
    let title: String
    let subtitle: String?
    let discardTitle: String
    let discardEnabled: Bool
    let applyTitle: String
    let applyEnabled: Bool
    let onDiscard: () -> Void
    let onApply: () -> Void

    package init(
        title: String,
        subtitle: String? = nil,
        mode: TrainerSaveEditorReviewMode? = nil,
        targetPicker: TrainerSaveEditorDocumentPicker? = nil,
        discardTitle: String,
        discardEnabled: Bool,
        applyTitle: String,
        applyEnabled: Bool,
        onDiscard: @escaping () -> Void,
        onApply: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.mode = mode
        self.targetPicker = targetPicker
        self.discardTitle = discardTitle
        self.discardEnabled = discardEnabled
        self.applyTitle = applyTitle
        self.applyEnabled = applyEnabled
        self.onDiscard = onDiscard
        self.onApply = onApply
    }

    package var body: some View {
        HStack(spacing: mode == nil ? nil : theme.sectionSpacing) {
            if let mode {
                Button(action: mode.onToggle) {
                    HStack(spacing: theme.compactControlSpacing) {
                        TrainerGlyph(mode.reviewing ? .book : .checklist)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title).font(.callout.weight(.semibold))
                            Text(mode.summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(mode.accessibilityIdentifier)
                .disabled(!mode.enabled)
            } else if let subtitle, !subtitle.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(title).font(.headline)
            }
            Spacer()
            TrainerSecondaryActionButton(
                title: discardTitle,
                enabled: discardEnabled,
                widthRole: .sheet,
                action: onDiscard
            )
            if let targetPicker {
                Divider().frame(height: 20)
                targetPicker
            }
            TrainerPrimaryActionButton(
                title: applyTitle,
                enabled: applyEnabled,
                widthRole: .sheet,
                action: onApply
            )
        }
    }
}

package struct TrainerSaveEditorReceiptPanel<Details: View>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    let title: String
    let maintenanceWarning: String?
    let namingWarning: String?
    let details: Details

    package init(
        title: String,
        maintenanceWarning: String?,
        namingWarning: String?,
        @ViewBuilder details: () -> Details
    ) {
        self.title = title
        self.maintenanceWarning = maintenanceWarning
        self.namingWarning = namingWarning
        self.details = details()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: theme.compactControlSpacing) {
                TrainerGlyph(.success)
                    .foregroundStyle(theme.success)
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer()
            }
            details
            if maintenanceWarning != nil {
                Text(localization.localized("host.save.warning.maintenance"))
                    .font(.caption)
                    .foregroundStyle(theme.warning)
            }
            if namingWarning != nil {
                Text(localization.localized("host.save.warning.providerName"))
                    .font(.caption)
                    .foregroundStyle(theme.warning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
        .trainerSurface(.panel)
    }
}

// Attach to the active document or Advanced sheet. AppKit's field editor
// owns its caret selection; restoring the actual editor avoids committing
// unsubmitted text as a side effect of keeping the document.
package struct TrainerSaveEditorDiscardSheet: NSViewRepresentable {
    let presented: Bool
    let title: String
    let message: String
    let keep: String
    let discard: String
    let cancel: () -> Void
    let confirm: () -> Void

    package init(presented: Bool, title: String, message: String, keep: String, discard: String,
                 cancel: @escaping () -> Void, confirm: @escaping () -> Void) {
        self.presented = presented
        self.title = title
        self.message = message
        self.keep = keep
        self.discard = discard
        self.cancel = cancel
        self.confirm = confirm
    }

    package final class Anchor: NSView {
        var presenting = false
    }

    package func makeNSView(context: Context) -> Anchor { Anchor() }

    package func updateNSView(_ view: Anchor, context: Context) {
        guard presented, !view.presenting, let window = view.window else { return }
        view.presenting = true
        let editor = window.firstResponder as? NSTextView
        let field = editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil
        let textView = editor?.isFieldEditor == false ? editor : nil
        let selection = editor?.selectedRange()
        DispatchQueue.main.async { [weak view, weak window, weak field, weak textView] in
            guard let view, let window, view.window === window else { return }
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: keep)
            alert.addButton(withTitle: discard).hasDestructiveAction = true
            alert.beginSheetModal(for: window) { [weak view, weak field, weak window, weak textView] result in
                if result == .alertSecondButtonReturn {
                    view?.presenting = false
                    confirm()
                } else {
                    // AppKit restores its sheet responder after the callback.
                    // Restore editing afterwards, while the pending decision
                    // still prevents an intervening blur from staging the text.
                    DispatchQueue.main.async {
                        if let field, let window, field.window === window, window.makeFirstResponder(field),
                           let selection, let restoredEditor = field.currentEditor() {
                            restoredEditor.selectedRange = selection
                        } else if let textView, let window, textView.window === window,
                                  window.makeFirstResponder(textView), let selection {
                            textView.setSelectedRange(selection)
                        }
                        view?.presenting = false
                        cancel()
                    }
                }
            }
        }
    }
}
