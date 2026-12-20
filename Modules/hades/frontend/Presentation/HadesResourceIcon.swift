import TrainerCore

enum HadesResourceIcon {
    static func icon(for id: String) -> TrainerSemanticIcon {
        switch id {
        case "Money": .coin
        case "MetaPoints": .shard
        case "Gems": .crystals
        case "LockKeys": .key
        case "GiftPoints": .bottle
        case "SuperGems": .gem
        case "SuperGiftPoints": .amphora
        case "SuperLockKeys": .vial
        default: .crystal
        }
    }
}
