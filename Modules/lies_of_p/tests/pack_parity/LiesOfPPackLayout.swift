import AppKit
import SwiftUI
import TrainerCore

@MainActor
enum LiesOfPPackLayout {
    static func verify(_ journey: MountedPackParity, model: TrainerPackModel) throws {
        // Use the same fixed-width content mount as Core.checkEditorLayouts.
        // The desktop can constrain an NSWindow resize or reserve space for
        // scrollbars. Neither should change the width under test.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 4000),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let expanded = model.expandedSections.contains("values")
        defer {
            if expanded { model.expandedSections.insert("values") } else { model.expandedSections.remove("values") }
            window.contentView = nil
            window.close()
            journey.changeLanguage(.en)
        }
        for width: CGFloat in [760, 843] {
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                journey.changeLanguage(language)
                model.expandedSections.remove("values")
                let host = NSHostingView(rootView: TrainerPackView(model: model).frame(width: width)
                    .environmentObject(journey.localization).trainerTheme(.standard))
                host.sizingOptions = []
                window.contentView = host
                func fields(_ ids: [String]) -> [NSTextField] { ids.compactMap { journey.field($0, in: host) } }
                func frames(_ views: [NSTextField]) -> [NSRect] {
                    views.map { $0.convert($0.bounds, to: host) }
                }
                func rowFits(_ row: [NSRect], _ count: Int) -> Bool {
                    guard row.count == count, let first = row.first, let last = row.last else { return false }
                    let left = host.bounds.midX - width / 2
                    return first.minX >= left - 1 && last.maxX <= left + width + 1
                        && row.allSatisfy { !$0.isEmpty && abs($0.midY - first.midY) <= 1 }
                        && zip(row, row.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 }
                }
                let captureDirectory = ProcessInfo.processInfo.environment["MGT_LOP_LAYOUT_CAPTURE_DIR"]
                func capture(_ name: String) throws {
                    guard let path = captureDirectory else { return }
                    // The native fields can appear before the 0.24s disclosure
                    // presentation completes. Capture only the settled view.
                    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                        journey.fail("could not capture mounted layout")
                    }
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    guard let png = bitmap.representation(using: .png, properties: [:]) else {
                        journey.fail("could not encode mounted layout")
                    }
                    try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
                }

                let first = ["health", "stamina", "fable", "legion"].map {
                    journey.localization.string("liesOfP.vital." + $0) + ".current"
                }
                let stamp = "\(language.rawValue)-\(Int(width))"
                journey.wait("four first-screen readings in one row at " + stamp) {
                    host.layoutSubtreeIfNeeded()
                    return rowFits(frames(fields(first)), 4)
                        && journey.field("trainer.metric.damageMultiplier", in: host) == nil
                }
                try capture(stamp + "-collapsed")

                model.expandedSections.insert("values")
                let lastIDs = ["liesOfP.metric.humanityLevel", "liesOfP.stat.vitality", "liesOfP.stat.vigor",
                               "liesOfP.stat.capacity", "liesOfP.stat.motivity", "liesOfP.stat.technique", "liesOfP.stat.advance"]
                    .map { journey.localization.string($0) }
                let multiplierIDs = ["damageMultiplier", "defenseMultiplier", "attackSpeedMultiplier", "movementSpeedMultiplier",
                                     "perfectGuardMultiplier", "enemyAnimationMultiplier", "ergoGainMultiplier"]
                    .map { "trainer.metric." + $0 }
                let durabilityCurrent = journey.localization.string("liesOfP.metric.durability") + ".current"
                let ergoTitle = journey.localization.string("liesOfP.metric.ergo")
                journey.wait("three final cards align with the preceding four at " + stamp) {
                    host.layoutSubtreeIfNeeded()
                    let all = frames(fields(lastIDs))
                    guard all.count == 7 else { return false }
                    let previous = Array(all.prefix(4)), last = Array(all.suffix(3))
                    return rowFits(previous, 4) && rowFits(last, 3)
                        && abs(previous[0].midY - last[0].midY) >= previous[0].height
                        && zip(previous, last).allSatisfy { abs($0.midX - $1.midX) <= 2 }
                }
                // Every linked feature appears once on its card and once in
                // Common. A declared numeric lock also owns its header slot.
                let links = ["keepHealth", "keepStamina", "keepFable", "keepLegion", "keepDurability"]
                let cards = model.workbench.sections[0].groups.flatMap { group -> [GamePackWorkbench.Metric] in
                    if case .metrics(let metrics, _, _) = group { return metrics }
                    return []
                }
                let locks = cards.compactMap { $0.lock?.id } + links
                let resetTitles = Set(cards.compactMap { metric -> String? in
                    guard metric.lock != nil, let key = metric.resetTitle else { return nil }
                    return journey.localization.string(key, arguments: [journey.localization.string(metric.title)])
                })
                journey.wait("genuine metric locks and linked controls at " + stamp) {
                    host.layoutSubtreeIfNeeded()
                    let controls = nativeAccessibilityControls(host)
                    return locks.allSatisfy { id in
                        controls.filter { $0.identifier == "trainer.lock." + id && $0.role == "AXButton" }.count == 1
                    } && links.allSatisfy { id in
                        controls.contains { $0.identifier == "trainer.toggle." + id && $0.enabled }
                    } && !controls.contains { $0.role == "AXButton" && resetTitles.contains($0.label ?? "") }
                }
                // Core hard rule: metric fields stay single-line (uniform row height)
                // and use the card's available horizontal width rather than cramped 58pt boxes.
                let row1 = frames(fields(first))
                let row2 = frames(fields(Array(multiplierIDs.prefix(4))))
                let row3 = frames(fields(Array(multiplierIDs.suffix(3)) + [durabilityCurrent]))
                journey.require(rowFits(row2, 4) && rowFits(row3, 4),
                                "multiplier/durability rows failed single-line 4-column fit at " + stamp)
                for row in [row1, row2, row3] {
                    if let baseline = row.first {
                        journey.require(row.allSatisfy { abs($0.height - baseline.height) <= 1.5 },
                                        "metric field height grew or wrapped within a row at " + stamp)
                    }
                }
                guard let ergoField = journey.field(ergoTitle, in: host) else { journey.fail("missing balance field at " + stamp) }
                let ergoFrame = ergoField.convert(ergoField.bounds, to: host)
                journey.require(ergoFrame.width >= 80 && ergoField.stringValue.isEmpty,
                                "unbound balance field fabricated a value or clipped at " + stamp)
                try capture(stamp + "-expanded")
                print("lies_of_p_mounted_layout_ok \(stamp) content=\(Int(width))")
            }
        }
    }
}
