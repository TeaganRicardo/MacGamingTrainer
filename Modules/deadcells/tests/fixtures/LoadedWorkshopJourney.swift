import AppKit
import SwiftUI

/// Loaded Workshop UI only. Archive transformations are covered by the portable
/// Workshop fixtures; this peer checks the exact factor submitted by the view.
@MainActor
func verifyLoadedWorkshop(_ model: TrainerPackModel, localization: TrainerLocalizationStore, home: URL) {
    func eventually(_ message: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !check() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        precondition(check(), message)
    }
    func priceField(_ root: NSView) -> NSTextField? {
        if let field = root as? NSTextField, field.accessibilityIdentifier() == "deadcells.workshop.shopPrices" {
            return field
        }
        return root.subviews.lazy.compactMap(priceField).first
    }
    func enter(_ text: String, _ field: NSTextField) {
        guard let window = field.window, window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { preconditionFailure("missing field editor") }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        precondition(window.makeFirstResponder(nil), "native field failed to commit")
    }

    let source = home.appendingPathComponent("sample.pak")
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        localization.language = language
        let state = model.makeFileTransform(model.workbench.management!.fileTransform!)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: TrainerFileTransformWindow(state: state)
            .environmentObject(localization).trainerTheme(.standard))
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        func button(_ key: String) -> NativeAccessibilityControl? {
            host.layoutSubtreeIfNeeded()
            return namedNativeControl(host, role: "AXButton", name: localization.string("deadcells.workshop." + key))
        }
        func shows(_ key: String, _ args: [String] = []) -> Bool {
            let expected = localization.string("deadcells.workshop." + key, arguments: args)
            return namedNativeControl(host, role: "AXStaticText", name: expected) != nil
        }

        state.read(source)
        eventually("loaded catalog with a neutral field and disabled export") {
            host.layoutSubtreeIfNeeded()
            return priceField(host)?.stringValue == "100" && button("export")?.enabled == false
        }
        let field = priceField(host)!
        enter("1.25×", field)
        let error = localization.string("deadcells.workshop.percentLegacyFactor", arguments: ["125"])
        eventually("legacy-factor field validation prevented export") {
            field.toolTip == error && button("export")?.enabled == false
        }
        enter("80%", field)
        eventually("price edit normalized and made preview and export available") {
            field.stringValue == "80" && shows("edited") && button("preview")?.enabled == true && button("export")?.enabled == true
        }
        precondition(button("preview")?.press() == true)
        eventually("preview rendered actual price, not the percentage factor") {
            shows("previewExample", ["100", "80", "1"]) && state.preview?.edits == ["shopPrices": .number(0.8)]
        }
        // Supply the destination normally returned by NSOpenPanel, without opening a system dialog.
        state.export(source, home, state.preview!.edits)
        eventually("localized export receipt") { shows("exportedRules", ["1"]) && state.receipt?.ruleCount == 1 }
        let output = home.appendingPathComponent("export").resolvingSymlinksInPath().standardizedFileURL
        precondition(state.receipt?.currentFolder?.path == output.path, "unexpected Workshop export directory")
        precondition(button("reset")?.press() == true)
        eventually("reset cleared the change and invalidated the old preview") {
            field.stringValue == "100" && button("export")?.enabled == false && !shows("previewExample", ["100", "80", "1"])
        }
        print("Loaded Workshop UI: \(language.rawValue), native field, preview, export receipt, reset")
    }
}
