/// Portable roles for metric glyph tints. `TrainerTheme.metricTint` owns the colors.
package enum TrainerMetricTint: String, CaseIterable, Sendable {
    case vitality, energy, currency, protection
    case impact, precision, tempo, reach, area, duration, mobility
    case economy, recovery, capacity, evasion, resistance, chance, charge, stability
}
