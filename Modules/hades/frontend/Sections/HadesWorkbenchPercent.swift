import TrainerCore

enum HadesWorkbenchPercent {
    // Hades Preferences, Profiles and feature commands keep their original units.
    static let fields: [String: TrainerPercentField] = [
        "damageMultiplier": scale("outgoingDamage"),
        "incomingDamageMultiplier": scale("incomingDamage"),
        "moveSpeedMultiplier": scale("moveSpeed"),
        "attackSpeedMultiplier": scale("inverseAttackPeriod"),
        "dashIntervalMultiplier": scale("dashRecoveryInterval"),
        "enemyProjectileSpeedMultiplier": scale("enemyProjectileSpeed"),
        "enemyHealthMultiplier": scale("enemyHealth"),
        "attackHitboxMultiplier": scale("attackHitbox"),
        "specialHitboxMultiplier": scale("specialHitbox"),
        "castDurationMultiplier": scale("castEffectDuration"),
        "moneyMultiplier": gain("eligibleObolGain"),
        "resourceMultiplier": gain("eligiblePermanentResourceGain"),
        "dodgeBonus": .init(.addedPoints, encodedAs: .percentage, basis: "nativeDodgeChance", percent: 0...100),
        "criticalBonus": .init(.addedPoints, encodedAs: .percentage, basis: "nativeCriticalChance", percent: 0...100),
    ]

    private static func scale(_ basis: String) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: basis, percent: 10...10000)
    }

    private static func gain(_ basis: String) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: basis, percent: 100...10000)
    }
}
