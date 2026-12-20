import SwiftUI

/// Describe the source of the editor independently of the text being edited.
package enum TrainerValueReadback: Equatable {
    case setting, coefficient, previous, sample, unavailable
    case historical(String)
    case target(measured: String?)
    case configured(reportedCoefficient: String?)

    @MainActor func label(_ strings: TrainerLocalizationStore) -> String {
        switch self {
        case .unavailable: strings.string("host.readback.unavailable")
        case .setting: strings.string("host.readback.setting")
        case .coefficient: strings.string("host.readback.coefficient")
        case .previous: strings.string("host.readback.previous")
        case .historical(let reading): strings.string("host.readback.historical", arguments: [reading])
        case .sample: strings.string("host.readback.sample")
        case .target(let reading): strings.string("host.readback.targetMeasured", arguments: [reading ?? "—"])
        case .configured(let reading): strings.string("host.readback.settingReported", arguments: [reading ?? "—"])
        }
    }
}

extension EnvironmentValues {
    @Entry var trainerMetricSource: TrainerValueReadback? = nil
}

extension View {
    package func trainerValueReadback(_ source: TrainerValueReadback?) -> some View {
        environment(\.trainerMetricSource, source)
    }
}

struct TrainerReadbackCaption: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let source: TrainerValueReadback
    var body: some View {
        Text(source.label(localization))
            .font(.caption2).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TrainerMetricCard<Content: View, Accessory: View>: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerMetricSource) private var readback
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let content: Content
    let accessory: Accessory

    init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    TrainerGlyph(icon, size: .metric)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(title)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption.weight(.medium))
                Spacer(minLength: 4)
                accessory
            }
            content
                .frame(maxWidth: .infinity, alignment: .center)
            if let readback { TrainerReadbackCaption(source: readback) }
        }
        // Let the header/value pair determine the card height.  A previous
        // minHeight centered the padded stack inside extra vertical space,
        // which showed up as a conspicuous empty strip above the title row.
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .trainerSurface(.panel, cornerRadius: theme.cardCornerRadius)
    }
}

extension TrainerMetricCard where Accessory == EmptyView {
    init(title: String, icon: TrainerSemanticIcon, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(title: title, icon: icon, tint: tint, accessory: { EmptyView() }, content: content)
    }
}
