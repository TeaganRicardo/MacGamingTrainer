import SwiftUI

final class TrainerLocalizationStore: ObservableObject {
    func presentation(_ key: String) -> String { key }
}

package struct TrainerTextField: View {
    package struct Completion { let text: String }
    enum Alignment { case left, center, right }

    init(title: String, text: Binding<String>, accessibilityLabel: String?, accessibilityIdentifier: String?,
         onEditingChanged: (Bool) -> Void, onCommit: (Completion) -> String, alignment: Alignment) {}

    package var body: some View { EmptyView() }
}
