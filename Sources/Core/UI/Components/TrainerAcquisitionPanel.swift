import SwiftUI

/// Shared visual structure for panels that select something and act on it.
/// The Host owns chrome, spacing and the optional search field; each game
/// supplies its selectable targets and validated settings controls.
package struct TrainerAcquisitionPanel<Settings: View, Rows: View>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let search: Binding<String>?
    let searchPlaceholder: String
    let clearLabel: String
    let searchIdentifier: String?
    let settings: Settings
    let rows: Rows

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        search: Binding<String>?,
        searchPlaceholder: String,
        clearLabel: String,
        searchIdentifier: String? = nil,
        @ViewBuilder settings: () -> Settings,
        @ViewBuilder rows: () -> Rows
    ) {
        self.title = title
        self.icon = icon
        self.search = search
        self.searchPlaceholder = searchPlaceholder
        self.clearLabel = clearLabel
        self.searchIdentifier = searchIdentifier
        self.settings = settings()
        self.rows = rows()
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            TrainerInlineWrapLayout(pinsFirst: true) {
                TrainerIconLabel(
                    title: title,
                    icon: icon,
                    tint: theme.accent,
                    emphasized: true
                )
                .fixedSize(horizontal: true, vertical: false)
                settings
                if let search {
                    TrainerSearchField(
                        text: search,
                        placeholder: searchPlaceholder,
                        clearLabel: clearLabel,
                        identifier: searchIdentifier
                    )
                    .frame(minWidth: 128, idealWidth: theme.panelSearchWidth, maxWidth: theme.panelSearchWidth)
                }
            }
            rows
        }
        .trainerPanel()
    }
}
