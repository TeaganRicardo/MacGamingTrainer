import TrainerCore

/// Display copy, grouping and icons stay here. Command and control identity come
/// from the same generated declaration as the worker's typed input and defaults.
enum ReferenceFixtureCheats {
    private typealias Feature = ReferenceFixtureCommand.SampleFeature
    private typealias Gold = ReferenceFixtureCommand.Gold

    static let sampleFeature = TrainerCheatDefinition(
        id: Feature.id, kind: .toggle, label: .key(Feature.labelKey), icon: .controls,
        action: .init(command: Feature.command.rawValue, valueParam: Feature.valueParam),
        shortcutID: Feature.shortcutID
    )
    static let gold = TrainerCheatDefinition(
        id: Gold.id, kind: .value, label: .key(Gold.labelKey), icon: .coin,
        action: .init(command: Gold.command.rawValue, valueParam: Gold.valueParam)
    )

    static let sampleScale = TrainerCheatDefinition(id: ReferenceFixtureCommand.SampleScale.id, kind: .value,
        label: .key(ReferenceFixtureCommand.SampleScale.labelKey), icon: .controls,
        action: .init(command: ReferenceFixtureCommand.SampleScale.command.rawValue, valueParam: ReferenceFixtureCommand.SampleScale.valueParam))
    static let sampleChance = TrainerCheatDefinition(id: ReferenceFixtureCommand.SampleChance.id, kind: .value,
        label: .key(ReferenceFixtureCommand.SampleChance.labelKey), icon: .controls,
        action: .init(command: ReferenceFixtureCommand.SampleChance.command.rawValue, valueParam: ReferenceFixtureCommand.SampleChance.valueParam))

    static let catalog = TrainerCheatCatalog(definitions: [sampleFeature, gold, sampleScale, sampleChance])
}
