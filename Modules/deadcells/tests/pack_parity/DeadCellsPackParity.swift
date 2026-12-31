import Foundation
import TrainerCore

@MainActor
enum DeadCellsPackParity: MountedPackParityOwner {
    static func run(_ journey: MountedPackParity) throws {
        try DeadCellsPackAssertions.run(home: journey.home, context: journey.context("deadcells"),
                                        localization: journey.localization,
                                        control: { journey.control($0) }, text: { journey.shows($0) })
    }
}
