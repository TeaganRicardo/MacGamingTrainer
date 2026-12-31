import AppKit
import SwiftUI

@MainActor
@Observable
private final class SearchInput {
    struct Destination: Equatable {
        let id: Int
        let revision: Int
    }
    var text = ""
    @ObservationIgnored var searches: [String] = []
    @ObservationIgnored var revision = 0
    @ObservationIgnored var destinations: [Destination] = []
    @ObservationIgnored var contentPasses = 0

    func catalog() -> TrainerWorkbenchSearchCatalog {
        let query = Binding(get: { self.text }, set: { self.text = $0 })
        return TrainerWorkbenchSearchCatalog(query: query) { text, _ in
            self.searches.append(text)
            return (0..<240).map { id in
                let target = Destination(id: id, revision: self.revision)
                return .init(id: "\(id)", title: "Item \(id)", detail: "Inventory", icon: .spark, sectionID: "items",
                             isAvailable: id == 0, canNavigate: id.isMultiple(of: 2), unavailableReason: "Offline",
                             onNavigate: { self.destinations.append(target) })
            }
        }
    }
}

/// Exercise the native editor, the mounted results viewport and the
/// presentation binding together, without activating a window.
@MainActor
func verifyWorkbenchSearchInput() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let input = SearchInput()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let identity = TrainerGameIdentity(descriptor: LifecycleStubModule.descriptor, presentation: { TrainerGamePresentation() },
        quitResetSettingsPaths: [], recoversLostOutcomes: false, presentationKeyPrefix: "", presentationText: { key, _, _ in key })
    let context = TrainerGameContext(identity: identity, session: .unavailableFixture(),
        targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
        makeModel: { _ in LifecycleStubModel() }) { _ in
        TrainerContextPresentation(content: {
            input.contentPasses += 1
            return AnyView(Color.clear.frame(height: 1800).trainerSectionTarget("items"))
        }, sections: { [] }, search: input.catalog, management: { _, _ in nil }, backupEditor: nil)
    }
    let host = NSHostingView(rootView: context.content.trainerTheme(.standard).environmentObject(localization))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 940, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func find<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
        if let result = view as? T { return result }
        return view.subviews.lazy.compactMap { find($0, type) }.first
    }
    func viewport() -> NSScrollView? {
        NSApp.windows.lazy.filter { $0 !== window && $0.isVisible }
            .compactMap(\.contentView).compactMap { find($0, NSScrollView.self) }.first
    }
    host.layoutSubtreeIfNeeded()
    guard let field = find(host, NSTextField.self), window.makeFirstResponder(field),
          let editor = field.currentEditor() as? NSTextView else { fail("no search editor") }
    editor.insertText("all", replacementRange: NSRange(location: 0, length: 0))
    waitWindow(host, message: "mounted search results") {
        guard let view = viewport(), let document = view.documentView else { return false }
        return input.text == "all" && document.bounds.height > view.contentView.bounds.height
    }
    let passes = input.contentPasses
    editor.insertText("s", replacementRange: NSRange(location: 3, length: 0))
    waitWindow(host, message: "updated search results") { input.searches.last == "alls" }
    check(passes > 0 && input.contentPasses == passes, "typing rebuilt the workbench content")
    func key(_ code: UInt16, _ text: String) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: code == 36 ? [] : [.function, .numericPad],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        // The app's local monitors see input before the editor. With no key
        // window AppKit needs explicit delivery to this fixture's window.
        NSApp.sendEvent(event)
        window.sendEvent(event)
    }
    let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
    input.searches.removeAll()
    for _ in 0..<12 { key(125, down) }
    key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!))
    // Check the key handlers themselves before AppKit finishes measuring
    // the newly opened popover on the next turn of the run loop.
    check(input.searches.isEmpty, "moving the highlight searched the catalog again")
    waitWindow(host, message: "arrow selection moved down the list") { (viewport()?.contentView.bounds.minY ?? 0) > 0 }
    check(field.currentEditor() === editor, "the list took focus from the query")

    editor.setMarkedText("输入", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    check(editor.hasMarkedText(), "search composition did not start")
    key(125, down)
    key(36, "\r")
    waitWindow(host, message: "confirmed input method text") { input.text == "输入" && !editor.hasMarkedText() }
    check(input.destinations.isEmpty && field.currentEditor() === editor, "confirming composition submitted the search")
    input.revision = 1
    key(36, "\r")
    waitWindow(host, message: "submitted search") { input.text.isEmpty }
    check(input.destinations == [.init(id: 22, revision: 1)], "arrows, composition or submission used a stale destination")
}
