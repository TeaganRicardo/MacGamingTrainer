@MainActor package enum HadesSidebarProbe {
    package static var sectionPasses = 0
    package static var pagePasses = 0
    package static var deferred = false
    package static func recordSections() { sectionPasses += 1 }
    package static func recordPage() { pagePasses += 1 }
    package static func recordBusy(_ value: Bool) { deferred = value }
}
