import AppKit
import SwiftUI

private protocol PageProbeID { static var id: String { get } }
private enum AlphaPageProbe: PageProbeID { static let id = "alpha_ui_fixture" }
private enum BetaPageProbe: PageProbeID { static let id = "beta_ui_fixture" }

private enum ProbeModule<Page: PageProbeID>: TrainerGameModule {
    static var descriptor: GameModuleDescriptor {
        GameModuleDescriptor(id: Page.id, displayName: Page.id, targetProcessName: Page.id,
            targetBundleIdentifier: "test." + Page.id,
            expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: false)
    }
    static var presentation: TrainerGamePresentation { TrainerGamePresentation() }
    static func makeModel(services: TrainerModuleServices) -> LifecycleStubModel { LifecycleStubModel() }
    static func makeContent(model: LifecycleStubModel) -> some View { PageProbeContent(id: Page.id) }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct PageProbeContent: View {
    let id: String
    @State private var draft = ""
    var body: some View {
        TrainerTextField(title: id, text: $draft, accessibilityIdentifier: id)
    }
}

@MainActor
func verifyRetainedHostPages() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    // Metric card suffixes use the Host locale, including live language changes.
    check(TrainerStatMetricUnit.perSecond.suffix(using: localization) == "/秒", "Chinese rate unit must be localized")
    check(TrainerStatMetricUnit.seconds.suffix(using: localization) == "秒", "Chinese duration unit changed")
    check(TrainerValueReadback.configured(reportedCoefficient: "85%").label(localization) == "设定 · 系数回报：85%", "Chinese speed hover lost reported coefficient")
    check(TrainerValueReadback.previous.label(localization) == "上次读数", "Chinese speed hover lost historical source")
    localization.language = .en
    check(TrainerValueReadback.configured(reportedCoefficient: nil).label(localization) == "Setting · Reported: —", "Missing speed sample became a measured coefficient")
    check(TrainerValueReadback.coefficient.label(localization) == "Reported coefficient", "English speed hover lost coefficient source")
    check(TrainerValueReadback.unavailable.label(localization) == "No game sample", "Unavailable speed hover copy changed")
    check(TrainerValueReadback.setting.label(localization) == "Trainer setting", "Desired speed hover lost setting source")
    check(TrainerStatMetricUnit.perSecond.suffix(using: localization) == "/s", "English rate unit changed")
    check(TrainerStatMetricUnit.seconds.suffix(using: localization) == "s", "English duration unit changed")
    check(TrainerStatMetricUnit.count.suffix(using: localization).isEmpty, "Count must remain unitless")
    check(TrainerStatMetricUnit.capacity(42).suffix(using: localization) == "/ 42", "Capacity formatting changed")
    localization.language = .zhCN
    let alpha = TrainerGameContext<ProbeModule<AlphaPageProbe>>(
        session: TrainerBackendSession(bundledFor: ProbeModule<AlphaPageProbe>.descriptor))
    let beta = TrainerGameContext<ProbeModule<BetaPageProbe>>(
        session: TrainerBackendSession(bundledFor: ProbeModule<BetaPageProbe>.descriptor))
    let application = TrainerApplicationCoordinator(contexts: [AnyTrainerGameContext(alpha), AnyTrainerGameContext(beta)], localization: localization)
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: TrainerGamePages(application: application).trainerTheme(.standard).environmentObject(localization))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ id: String, in view: NSView) -> NSTextField? {
        if let n = view as? NSTextField, n.accessibilityIdentifier() == id { return n }
        for subview in view.subviews {
            if let n = field(id, in: subview) { return n }
        }
        return nil
    }
    let a = AlphaPageProbe.id, b = BetaPageProbe.id
    waitWindow(host, message: "first page mounted") { field(a, in: host) != nil }
    let first = field(a, in: host)!
    check(field(b, in: host) == nil && application.mountedGameIDs == [a], "mounted an unselected page at launch")
    check(window.makeFirstResponder(first), "could not edit the first page")
    guard let firstEditor = first.currentEditor() as? NSTextView else { fail("missing first native editor") }
    firstEditor.insertText("draft A", replacementRange: NSRange(location: 0, length: firstEditor.string.utf16.count))
    application.selectedGameID = b
    waitWindow(host, message: "second page mounted and previous edit completed") { field(b, in: host) != nil && first.currentEditor() == nil }
    let second = field(b, in: host)!
    check(second.stringValue.isEmpty, "first page draft leaked into second page")
    check(window.makeFirstResponder(second), "could not edit the second page")
    guard let secondEditor = second.currentEditor() as? NSTextView else { fail("missing second native editor") }
    secondEditor.insertText("draft B", replacementRange: NSRange(location: 0, length: secondEditor.string.utf16.count))
    application.selectedGameID = a
    waitWindow(host, message: "second page edit completed") { second.currentEditor() == nil && first.stringValue == "draft A" }
    check(field(a, in: host) === first && field(b, in: host) === second && second.stringValue == "draft B"
          && application.mountedGameIDs == [a,b], "switching pages lost the native fields or mixed independent drafts")
    check(!alpha.session.isStarted && !beta.session.isStarted, "UI fixture started a worker")
    print("retained_host_pages_ok")
}
