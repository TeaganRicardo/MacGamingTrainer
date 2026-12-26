import Foundation
import TrainerCore

@MainActor
enum DeadCellsPackParity {
    static func prepareDefaults(_ defaults: InMemoryDefaults) {
        DeadCellsPackAssertions.prepareDefaults(defaults)
    }

    static func run(_ journey: MountedPackParity) throws {
        try DeadCellsPackAssertions.run(home: journey.home, context: journey.context("deadcells"),
                                        localization: journey.localization, defaults: journey.defaults,
                                        control: { journey.control($0) }, text: { journey.shows($0) })
    }
}
