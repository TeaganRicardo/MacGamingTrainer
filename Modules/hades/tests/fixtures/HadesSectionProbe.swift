@MainActor package enum HadesSectionProbe {
    package static var counts: [String: Int] = [:]
    package static var sellStates: [Bool] = []
    package static var switchStates: [Bool] = []
    package static func record(_ name: String) { counts[name, default: 0] += 1 }
    package static func sell(_ enabled: Bool) -> Bool {
        sellStates.append(enabled)
        return enabled
    }
}
