import TrainerCore

enum DeadCellsWorkbenchPercent {
    static let cells = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "new enemy cell drops",
                                          percent: 100...2000, step: 100, reset: 100,
                                          binding: .init(valueID: "cellsMultiplier"))
    static let movement = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "normal movement speed",
                                              percent: 25...300, step: 1, reset: 100,
                                              binding: .init(valueID: "movementSpeed"))
    static let damage = TrainerPercentField(.cappedScale, encodedAs: .factor, basis: "eligible outgoing damage",
                                            percent: 25...300, step: 1, reset: 100,
                                            binding: .init(valueID: "damageMultiplier"))
}
