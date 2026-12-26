/// Portable identities only. Game catalogs, navigation and settings share these
/// values without importing SwiftUI or depending on a system symbol version.
/// Game packs name these cases: renaming or removing one breaks released packs.
package enum TrainerSemanticIcon: String, CaseIterable, Hashable, Sendable {
    case heart, enemyHeart, cappedHeart, shield, medicalShield, leafShield, inwardShield, armor
    case bolt, burst, enemyBurst, sharpStar, hit, sector, waves, dash, slashes, trails, comet
    case shoe, wingedShoe, stand, walk, dodge, jump, move, eyeOff, claws, fork
    case timer, timerOff, pause, hourglass, gauge, fullGauge, speedometer
    case drop, drops, notchedDrop, field, wideField, moon, moonCharge, charges
    case coin, coinStacks, dice, crystal, crystals, shard, gem, addCrystal, dropCrystal
    case key, bottle, amphora, vial, flask, chest, gift, box, fish, pool
    case flame, water, mountain, wind, sprout, flower, ore, shovel, ghost
    case spark, twinStars, starBase, crown, focus, portal, splitCircle, profile, controller
    case person, people, head, paw, pavilion, exit, skip, flag, map
    case cell, cells, diamondCell, activeCell, microbe, clean, branches, prune
    case mask, brokenMask, skull, scroll, addScroll, hammer, anvil, recycle
    case level, hexStar, exchange, outfit, documentDrop, documentCheck, documentStar, tablet, pattern
    case chart, settings, controls, layers, checklist, book, workshop, percent, signature
    case drive, archive, folder, history, keyboard, diagnostics, export, log, power
    case refresh, undo, next, plus, edit, trash, lock, unlock, close
    case success, warning, alert, failure, question, info

    package enum Section {
        package static let metrics = TrainerSemanticIcon.chart
        package static let general = TrainerSemanticIcon.bolt
        package static let effects = TrainerSemanticIcon.twinStars
        package static let inventory = TrainerSemanticIcon.box
        package static let navigation = TrainerSemanticIcon.exit
        package static let settings = TrainerSemanticIcon.settings
    }

    package enum Tool {
        package static let saveEditor = TrainerSemanticIcon.drive
        package static let saveManagement = TrainerSemanticIcon.archive
        package static let saveFolder = TrainerSemanticIcon.folder
        package static let saveHistory = TrainerSemanticIcon.history
        static let retention = TrainerSemanticIcon.timer
        package static let profiles = TrainerSemanticIcon.layers
        package static let shortcuts = TrainerSemanticIcon.keyboard
        package static let diagnostics = TrainerSemanticIcon.diagnostics
        static let exportDiagnostics = TrainerSemanticIcon.export
        package static let refreshStatus = TrainerSemanticIcon.refresh
        static let currentIssues = TrainerSemanticIcon.alert
        package static let log = TrainerSemanticIcon.log
        package static let logHistory = TrainerSemanticIcon.history
        package static let clearLogs = TrainerSemanticIcon.trash
        package static let disableAll = TrainerSemanticIcon.power
    }
}

extension TrainerSemanticIcon {
    /// A pack is validated before it loads, so its icon names are known.
    static func declared(_ name: String) -> TrainerSemanticIcon { TrainerSemanticIcon(rawValue: name) ?? .question }
}
