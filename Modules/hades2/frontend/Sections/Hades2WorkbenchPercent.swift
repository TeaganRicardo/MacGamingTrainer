import Foundation
import TrainerCore

enum Hades2WorkbenchPercent {
    // The generated feature ranges still use factors. The character stat
    // targets and observed percentages are already in percent units.
    static let factors: [Hades2MultiplierKey: TrainerPercentField] = [
        .damageMultiplier: factor(.damageMultiplier, basis: "eligibleOutgoingDamage"),
        .moneyMultiplier: factor(.moneyMultiplier, basis: "eligibleGoldGain", toggle: .moneyMultiplierEnabled),
        .resourceMultiplier: factor(.resourceMultiplier, basis: "eligibleMaterialGain", toggle: .resourceMultiplierEnabled),
    ]

    static let stats: [String: TrainerPercentField] = [
        "chargeSpeed": scale("chargeSpeed"),
        "moveSpeed": scale("nativeMoveSpeed"),
        "sprintSpeed": scale("nativeSprintSpeed"),
        "dashSpeed": scale("nativeDashSpeed"),
        "attackSpeed": scale("inverseNativeAttackPeriod"),
        "castRadius": scale("nativeCastRadius"),
        "attackRange": scale("attackRange"),
        "specialRange": scale("specialRange"),
        "enemyHealth": scale("eligibleEnemyHealth"),
        "enemyProjectileSpeed": .init(.coefficientOverride, encodedAs: .percentage,
            basis: "enemyProjectileSpeedCoefficient", percent: 10...1000),
        "manaCost": scale("eligibleOmegaMagickCost", minimum: 0),
        "enemyDamage": scale("eligibleEnemyDamage", minimum: 0),
        "dodge": .init(.absoluteProbability, encodedAs: .percentage, basis: "dodgeRoll", percent: 0...100),
        "crit": .init(.absoluteProbability, encodedAs: .percentage, basis: "criticalRoll", percent: 0...100),
    ]

    private static func factor(_ key: Hades2MultiplierKey, basis: String, toggle: Hades2FeatureKey? = nil)
        -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: basis,
            percent: (Decimal(key.range.lowerBound) * 100)...(Decimal(key.range.upperBound) * 100),
            binding: .init(valueID: key.rawValue, toggleID: toggle?.rawValue))
    }

    private static func scale(_ basis: String, minimum: Decimal = 10) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .percentage, basis: basis, percent: minimum...1000)
    }

    static let measuredStats: Set<String> = ["moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed", "castRadius"]

    // Relative stats already carry an editable value separately from their
    // effective observed percentage. Never fill a field with an unobserved target.
    static func editorValue(_ id: String, current: Double?, target: Double?) -> Double? {
        guard let current else { return nil }
        // A lock target is not a measurement for a coefficient or an absolute stat.
        return measuredStats.contains(id) ? target ?? current : current
    }
}
