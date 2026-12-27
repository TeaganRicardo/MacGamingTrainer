import AppKit
import TrainerCore

@MainActor
enum LiesOfPPackLayout {
    static func verify(_ journey: MountedPackParity, model: TrainerPackModel) throws {
        let original = journey.window.contentView!.frame.size
        let expanded = model.expandedSections.contains("values")
        defer {
            if expanded { model.expandedSections.insert("values") } else { model.expandedSections.remove("values") }
            journey.window.setContentSize(original)
            journey.changeLanguage(.en)
        }
        func fields(_ ids: [String]) -> [NSTextField] { ids.compactMap { journey.field($0) } }
        func frames(_ views: [NSTextField]) -> [NSRect] {
            views.map { $0.convert($0.bounds, to: journey.host) }
        }
        func rowFits(_ row: [NSRect], _ count: Int) -> Bool {
            guard row.count == count, let first = row.first, let last = row.last else { return false }
            return first.minX >= -1 && last.maxX <= journey.host.bounds.width + 1
                && row.allSatisfy { !$0.isEmpty && abs($0.midY - first.midY) <= 1 }
                && zip(row, row.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 }
        }
        // The documented 760pt content minimum includes a 260pt sidebar, 1pt
        // divider and 28pt page gutters: the real window minimum is 1077pt.
        let captureDirectory = ProcessInfo.processInfo.environment["MGT_LOP_LAYOUT_CAPTURE_DIR"]
        func capture(_ name: String) throws {
            guard let path = captureDirectory else { return }
            // The native fields can appear before the 0.24s disclosure
            // presentation completes. Capture only the settled view.
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let host = journey.host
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

        func scrollNear(_ field: NSTextField, before: CGFloat = 80) {
            guard let scroll = field.enclosingScrollView, let document = scroll.documentView else {
                journey.fail("mounted field has no workbench viewport")
            }
            let frame = field.convert(field.bounds, to: document)
            var bounds = scroll.contentView.bounds
            bounds.origin.y = document.isFlipped ? frame.minY - before : frame.maxY - bounds.height + before
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        for width: CGFloat in [1077, 1160] {
            journey.window.setContentSize(.init(width: width, height: original.height))
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                journey.changeLanguage(language)
                model.expandedSections.remove("values")
                let first = ["health", "stamina", "fable", "legion"].map {
                    journey.localization.string("liesOfP.vital." + $0) + ".current"
                }
                let stamp = "\(language.rawValue)-\(Int(width))"
                journey.wait("four first-screen readings in one row at " + stamp) {
                    rowFits(frames(fields(first)), 4)
                        && journey.field("trainer.metric.damageMultiplier") == nil
                }
                let firstField = fields(first)[0]
                guard let scroll = firstField.enclosingScrollView else { journey.fail("missing workbench viewport") }
                let viewport = scroll.frame.width
                journey.require(abs(journey.host.bounds.width - width) <= 1 && abs(viewport - (width - 261)) <= 1,
                                "incorrect mounted window/viewport geometry at " + stamp)
                firstField.scrollToVisible(firstField.bounds)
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
                    let controls = nativeAccessibilityControls(journey.host)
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
                guard let ergoField = journey.field(ergoTitle) else { journey.fail("missing balance field at " + stamp) }
                let ergoFrame = ergoField.convert(ergoField.bounds, to: journey.host)
                journey.require(ergoFrame.width >= 80 && ergoField.stringValue.isEmpty,
                                "unbound balance field fabricated a value or clipped at " + stamp)
                try capture(stamp + "-expanded")
                if captureDirectory != nil && width == 1077 {
                    for (id, name, before) in [
                        ("trainer.percent.criticalRate.field", "combat", CGFloat(240)),
                        ("trainer.input.selectedItemCount", "inventory", CGFloat(460)),
                        ("trainer.input.humanityIncreaseAmount", "humanity", CGFloat(100))
                    ] {
                        journey.wait("mounted snapshot anchor " + id) { journey.field(id) != nil }
                        scrollNear(journey.field(id)!, before: before)
                        try capture(stamp + "-" + name)
                    }
                    // Restore the first viewport before switching language/size.
                    scrollNear(firstField, before: 240)
                }
                print("lies_of_p_mounted_layout_ok \(stamp) viewport=\(Int(viewport)) content=\(Int(viewport) - 56)")
            }
        }
    }
}
