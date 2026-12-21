import SwiftUI
import TrainerCore

struct DaveTheDiverManagement: View {
    @Environment(\.trainerManagementGroups) private var groups
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DaveTheDiverGameModule.management
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerManagementGroups(groups: groups)
        }
        .trainerSectionTarget(section.id)
    }
}

struct DaveTheDiverDiagnostics: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let enabled = model.unavailableReason(.diagnostics) == nil
        TrainerDiagnosticsView(
            labels: .init(
                title: localization.string("daveTheDiver.diagnostics.title"),
                explanation: localization.string("daveTheDiver.diagnostics.explanation"),
                refresh: localization.string("daveTheDiver.diagnostics.rerun"),
                export: localization.string("daveTheDiver.diagnostics.export")),
            checks: model.sources.map { TrainerDiagnosticEntry(check: $0, localization: localization) },
            busy: model.diagnosticsBusy, canRefresh: enabled, canExport: enabled,
            error: model.diagnosticsError.map { localization.string($0) } ?? "",
            actions: .init(refresh: model.runDiagnostics, export: { model.exportDiagnostics() },
                           dismiss: { model.showDiagnostics = false }))
    }
}

struct DaveTheDiverShortcutSettings: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model).showShortcuts,
            entries: DaveTheDiverShortcutStore.orderedActions.map { action in
                let feature = DaveTheDiverCheats.catalog.definition(id: action.rawValue)
                    ?? (action == .infiniteToolCharges ? DaveTheDiverCheats.infiniteToolCharges : nil)
                let speed = action == .decreaseGameSpeed || action == .increaseGameSpeed
                let key = speed ? "daveTheDiver.shortcut." + action.rawValue : "host.disableAll"
                return TrainerShortcutSettingsEntry(
                    id: action.rawValue, title: localization.string(feature?.label.rawKey ?? key),
                    icon: feature?.icon ?? (speed ? .speedometer : TrainerSemanticIcon.Tool.disableAll),
                    chordText: model.shortcuts.chord(action).displayText, isEditable: action != .disableAll
                )
            },
            registrationFailure: model.registrationFailure,
            editingUnavailableReason: model.shortcuts.canEdit ? nil : localization.localized("host.hotkeys.layoutUnavailable"),
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: { if model.shortcuts.reset() { model.installShortcuts() } },
            onAssign: model.setShortcut
        )
    }
}
