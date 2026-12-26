import SwiftUI

/// Shared visual structure for searchable catalog selection panels.
/// The Host owns chrome, spacing and the search field; each game supplies
/// its selectable targets and validated settings controls.
package struct TrainerAcquisitionPanel<Settings: View, Rows: View>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    @Binding var search: String
    let searchPlaceholder: String
    let clearLabel: String
    let searchIdentifier: String?
    let settings: Settings
    let rows: Rows

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        search: Binding<String>,
        searchPlaceholder: String,
        clearLabel: String,
        searchIdentifier: String? = nil,
        @ViewBuilder settings: () -> Settings,
        @ViewBuilder rows: () -> Rows
    ) {
        self.title = title
        self.icon = icon
        _search = search
        self.searchPlaceholder = searchPlaceholder
        self.clearLabel = clearLabel
        self.searchIdentifier = searchIdentifier
        self.settings = settings()
        self.rows = rows()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            HStack(spacing: TrainerTheme.inlineGroupSpacing) {
                TrainerIconLabel(
                    title: title,
                    icon: icon,
                    tint: theme.accent,
                    emphasized: true
                )
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                settings
                TrainerSearchField(
                    text: $search,
                    placeholder: searchPlaceholder,
                    clearLabel: clearLabel,
                    identifier: searchIdentifier
                )
                .frame(minWidth: 128, idealWidth: theme.panelSearchWidth, maxWidth: theme.panelSearchWidth)
            }
            rows
        }
        .trainerPanel()
    }
}
