import TrainerCore

enum HadesWorkbenchPercent {
    static let originalFactor = 1.0

    /// Explicit restoration is separate from blank input and from a gain toggle's 200% preset.
    static func originalText(for id: String) -> String? {
        guard let field = fields[id], case .relativeScale = field.meaning else { return nil }
        return field.display(originalFactor)
    }
    // Hades Preferences, Profiles and feature commands keep their original units.
    static let fields: [String: TrainerPercentField] = [
        "damageMultiplier": scale("damageMultiplier", "outgoingDamage"),
        "incomingDamageMultiplier": scale("incomingDamageMultiplier", "incomingDamage"),
        "moveSpeedMultiplier": scale("moveSpeedMultiplier", "moveSpeed"),
        "attackSpeedMultiplier": scale("attackSpeedMultiplier", "inverseAttackPeriod"),
        "dashIntervalMultiplier": scale("dashIntervalMultiplier", "dashRecoveryInterval"),
        "enemyProjectileSpeedMultiplier": scale("enemyProjectileSpeedMultiplier", "enemyProjectileSpeed"),
        "enemyHealthMultiplier": scale("enemyHealthMultiplier", "enemyHealth"),
        "attackHitboxMultiplier": scale("attackHitboxMultiplier", "attackHitbox"),
        "specialHitboxMultiplier": scale("specialHitboxMultiplier", "specialHitbox"),
        "castDurationMultiplier": scale("castDurationMultiplier", "castEffectDuration"),
        "moneyMultiplier": gain("moneyMultiplier", "moneyMultiplierEnabled", "eligibleObolGain"),
        "resourceMultiplier": gain("resourceMultiplier", "resourceMultiplierEnabled", "eligiblePermanentResourceGain"),
        "dodgeBonus": .init(.addedPoints, encodedAs: .percentage, basis: "nativeDodgeChance", percent: 0...100,
                            binding: .init(valueID: "dodgeBonus")),
        "criticalBonus": .init(.addedPoints, encodedAs: .percentage, basis: "nativeCriticalChance", percent: 0...100,
                               binding: .init(valueID: "criticalBonus")),
    ]

    private static func scale(_ valueID: String, _ basis: String) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: basis, percent: 10...10000,
              binding: .init(valueID: valueID))
    }

    private static func gain(_ valueID: String, _ toggleID: String, _ basis: String) -> TrainerPercentField {
        .init(.relativeScale, encodedAs: .factor, basis: basis, percent: 100...10000,
              binding: .init(valueID: valueID, toggleID: toggleID))
    }
}
