import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureShortcutStore {
    static let orderedActions = ReferenceFixtureCheats.catalog.definitions.compactMap { definition in
        definition.shortcutID.map { ReferenceFixtureShortcutAction(rawValue: $0)! }
    } + [.disableAll]
    private var core: TrainerShortcutStore<ReferenceFixtureShortcutAction>

    static func defaultLayout() -> [ReferenceFixtureShortcutAction: HotkeyChord] {
        TrainerHotkeyLayout.defaultLayout(
            orderedActions: orderedActions,
            dedicated: [.disableAll: TrainerHotkeyLayout.disableAllChord]
        )
    }

    init(defaults: UserDefaults = .standard) {
        self.core = TrainerShortcutStore(
            orderedActions: Self.orderedActions,
            defaultLayout: Self.defaultLayout(),
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(
                moduleID: ReferenceFixtureGameModule.descriptor.id,
                defaults: defaults
            )
        )
    }

    func chord(_ action: ReferenceFixtureShortcutAction) -> HotkeyChord {
        core.chord(action)
    }

    mutating func set(
        _ action: ReferenceFixtureShortcutAction,
        chord proposed: HotkeyChord
    ) -> TrainerShortcutSetResult<ReferenceFixtureShortcutAction> {
        core.set(action, chord: proposed)
    }

    var canEdit: Bool { core.canEdit }

    @discardableResult
    mutating func reset() -> Bool {
        core.reset()
    }

    func payload() -> [String: Any] {
        core.payload()
    }

    @discardableResult
    mutating func applyProfile(_ values: [String: Any]) -> TrainerShortcutProfileApplyResult {
        core.applyProfile(values)
    }
}
