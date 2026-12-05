import SwiftUI
import TrainerCore

/// Formats already-resolved official text at the presentation boundary. A
/// missing translation deliberately produces no tooltip, rather than mixing
/// languages or exposing a native ID in a player-visible string.
@MainActor
enum HadesDescription {
    static func tooltip(_ descriptions: [String: String]?, using localization: TrainerLocalizationStore) -> String? {
        guard let value = descriptions?[localization.language.rawValue],
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Native prose can contain a Chinese ellipsis (……); only the
        // single replacement marker denotes missing contextual data here.
        guard value.replacingOccurrences(of: "……", with: "").contains("…") else { return value }
        return value + "\n\n" + localization.string("hades.description.variableValues")
    }
}

/// Hades content selects stable native IDs. The Core popup supplies the actual
/// open-menu hover, closed-selection help and native click/keyboard behavior.
struct HadesDescriptionPopup: View {
    struct Option {
        let id: String
        let label: TrainerPopupLabel
        var description: String? = nil

        init(id: String, title: String, description: String? = nil) {
            self.init(id: id, label: TrainerPopupLabel(primary: title), description: description)
        }

        init(id: String, label: TrainerPopupLabel, description: String? = nil) {
            self.id = id
            self.label = label
            self.description = description
        }
    }

    struct Group {
        var title: String? = nil
        let options: [Option]
    }

    let label: String
    var accessibilityIdentifier: String? = nil
    @Binding var selection: String
    let groups: [Group]
    let placeholder: String
    let width: TrainerPickerWidthRole
    let enabled: Bool
    var fallbackHelp: String? = nil

    var body: some View {
        let selected = groups.lazy.flatMap(\.options).first { $0.id == selection }
        let entries: [TrainerPopupMenuEntry] = groups.flatMap { group in
            let header = group.title.map { [TrainerPopupMenuEntry.sectionHeader($0)] } ?? []
            return header + group.options.map {
                .item(id: $0.id, label: $0.label, enabled: true, selected: $0.id == selection, toolTip: $0.description)
            }
        }
        TrainerNestedPopupButton(
            title: selected?.label ?? TrainerPopupLabel(primary: placeholder),
            entries: entries,
            accessibilityLabel: label,
            accessibilityIdentifier: accessibilityIdentifier,
            toolTip: selected?.description ?? fallbackHelp
        ) { selection = $0 }
        .trainerPicker(width, state: enabled ? .interactive : .unavailable)
    }
}
