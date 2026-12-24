
import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
enum ReferenceFixtureLocalizationProbe {
    static func hostGameLibrary(using localization: TrainerLocalizationStore) -> String {
        localization.localized("host.gameLibrary")
    }

    static func hostConnectionStatus(
        connected: Bool,
        using localization: TrainerLocalizationStore
    ) -> String {
        localization.presentation(connected ? "host.connected" : "host.disconnected")
    }
}

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}
