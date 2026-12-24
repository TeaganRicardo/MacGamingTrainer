import Observation
@MainActor @Observable package final class HadesTimingStyle {
    package var mode = "leaf"
}
@MainActor package enum HadesSidebarProbe {
    package static let style = HadesTimingStyle()
    package static var renderedStyle = ""
    package static var sellTitle = ""
    package static var sellAdmitted: Bool?
    static func buttonStyle(_ title: String, admitted: Bool, scoped: Bool) -> String {
        let mode = style.mode
        if scoped && title == sellTitle {
            renderedStyle = mode
            sellAdmitted = admitted
        }
        return mode
    }
    package static var sectionPasses = 0
    package static var pagePasses = 0
    package static var deferred = false
    package static func recordSections() { sectionPasses += 1 }
    package static func recordPage() { pagePasses += 1 }
    package static func recordBusy(_ value: Bool) { deferred = value }
}
