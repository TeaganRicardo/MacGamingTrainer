import AppKit
import SwiftUI
import TrainerCore

/// Native layout drives the real production projection rather than a parallel
/// frontend. The original live journey separately proves dispatch admission.
@MainActor
enum DeadCellsPackNativeLayout {
    static func run(model: TrainerPackModel, context: TrainerGameContext<TrainerPackGame>,
                    localization: TrainerLocalizationStore) {
        func wait(_ message: String, _ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            repeat {
                if ready() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            preconditionFailure(message)
        }

        let baseline = model.state
        let desired = baseline?.settings?.mapValues(\.foundation) ?? [:]
        precondition(baseline != nil && !model.connected)
        func report(_ live: [String: Any]) {
            let projection = DeadCellsPackWorkbench(live: live, desired: desired, waiting: false,
                                                    descriptions: [:], statusKey: nil)
            model.applyBackendPayload(["workbench": projection.report])
        }
        func popup(_ root: NSView, _ id: String) -> NSPopUpButton? {
            if let field = root as? NSPopUpButton, field.accessibilityIdentifier() == id { return field }
            return root.subviews.lazy.compactMap { popup($0, id) }.first
        }
        func textField(_ root: NSView, _ id: String) -> NSTextField? {
            if let field = root as? NSTextField, field.accessibilityIdentifier() == id { return field }
            return root.subviews.lazy.compactMap { textField($0, id) }.first
        }
        func menuTitle(_ popup: NSPopUpButton?) -> String? {
            (popup?.cell as? NSPopUpButtonCell)?.menuItem?.title
        }
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 760, height: 520),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.contentView = nil; window.close(); localization.language = .en }

        let rune = model.workbench.rows.first { $0.id == "unlockRune" }!
        let progression = NSHostingView(rootView: TrainerPackRow(model: model, row: rune)
            .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
        window.contentView = progression
        func menu() -> NSPopUpButton? { popup(progression, "trainer.input.unlockRuneChoice") }
        let ready: [String: Any] = ["phase": "ready", "pid": 4242, "runId": 91, "rows": [[String: Any]]()]
        report(ready)
        wait("missing runes must leave a disabled dash") {
            progression.layoutSubtreeIfNeeded()
            return menu()?.isEnabled == false && menuTitle(menu()) == "—"
        }
        let initialHeight = progression.fittingSize.height
        var empty = ready
        empty["permanentRunes"] = ["profileGeneration": 50, "grants": [[String: Any]]()]
        report(empty)
        wait("empty grants must leave the same disabled dash") {
            progression.layoutSubtreeIfNeeded()
            return menu()?.isEnabled == false && menuTitle(menu()) == "—"
        }
        precondition(abs(progression.fittingSize.height - initialHeight) <= 1)
        var mixed = ready
        mixed["permanentRunes"] = ["profileGeneration": 50, "grants": [
            ["id": "vine", "available": true, "owned": false, "active": false,
             "choice": ["id": "VineRune", "title": "Vine Rune", "category": "rune"]],
            ["id": "teleport", "available": true, "owned": true, "active": false,
             "choice": ["id": "TeleportRune", "title": "Teleportation Rune", "category": "rune"]],
            ["id": "ram", "available": false, "owned": false, "active": false,
             "choice": ["id": "RamRune", "title": "Ram Rune", "category": "rune"]],
        ]]
        report(mixed)
        wait("mixed runes show three choices and a real owned profile") {
            progression.layoutSubtreeIfNeeded()
            return menu()?.isEnabled == true && menu()?.numberOfItems == 3
                && model.state?.controls["unlockRune"]?.binding?["profileGeneration"]?.number == 50
        }
        precondition(abs(progression.fittingSize.height - initialHeight) <= 1)
        let options = menu()!.itemArray
        precondition(options[0].isEnabled && options[0].title == "Vine Rune")
        for (index, primary, key) in [(1, "Teleportation Rune", "deadcells.feature.unlockRune.owned"),
                                      (2, "Ram Rune", "deadcells.feature.unlockRune.unavailable")] {
            let color = options[index].attributedTitle?.attribute(.foregroundColor, at: primary.utf16.count, effectiveRange: nil) as? NSColor
            precondition(!options[index].isEnabled && options[index].title == primary + " · " + localization.string(key)
                         && color == .tertiaryLabelColor)
        }
        localization.language = .zhCN
        wait("rune menu muted metadata localizes") {
            progression.layoutSubtreeIfNeeded()
            return menu()?.itemArray.map(\.title) == ["Vine Rune", "Teleportation Rune · 已拥有", "Ram Rune · 当前局内不可用"]
        }
        localization.language = .en

        // Selection and drafts are Core-only. A changed slot/token map
        // retires rendered callbacks even when the slot names are identical.
        let editor = model.workbench.editors.first { $0.id == "equipmentEditor" }!
        let gearLevel = editor.rows.first { $0.id == "gearLevel" }!
        let slotInput = editor.inputs.first { $0.id == "equippedSlot" }!
        let levelInput = editor.inputs.first { $0.id == "gearLevelInput" }!
        let gearEditor = NSHostingView(rootView: TrainerPackChoiceEditor(model: model, editor: editor)
            .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
        window.contentView = gearEditor
        var inventory = ready
        var equipment: [[String: Any]] = [
            ["slot": "weapon1", "token": 71, "itemId": "QuickSword", "level": 3, "quality": 1],
            ["slot": "skill1", "token": 72, "itemId": "WolfTrap", "level": 6, "quality": 0],
        ]
        inventory["equipment"] = equipment
        report(inventory)
        wait("mounted equipment subject picker and level reading") {
            gearEditor.layoutSubtreeIfNeeded()
            return popup(gearEditor, "trainer.input.equippedSlot")?.numberOfItems == 2
                && model.value(of: levelInput, in: gearLevel)?.number == 3
        }
        let projected = model.state
        model.choose("skill1", for: slotInput, in: gearLevel, generation: model.inputGeneration(slotInput, in: gearLevel))
        precondition(model.value(of: slotInput, in: gearLevel) == .string("skill1"))
        precondition(model.value(of: levelInput, in: gearLevel)?.number == 6)
        precondition(model.state == projected && !context.session.currentStatus.busy)
        let oldOwner = model.controlGeneration(gearLevel.id)
        let oldSelection = model.inputGeneration(slotInput, in: gearLevel)
        let oldLevel = model.inputGeneration(levelInput, in: gearLevel)
        let oldIntent = model.actionIntent(gearLevel)
        model.type("9", for: levelInput, in: gearLevel, generation: oldLevel)
        precondition(model.value(of: levelInput, in: gearLevel)?.number == 9)
        equipment[1]["token"] = 73; equipment[1]["level"] = 7
        inventory["equipment"] = equipment
        report(inventory)
        precondition(model.controlGeneration(gearLevel.id) != oldOwner)
        model.choose("skill1", for: slotInput, in: gearLevel, generation: oldSelection)
        model.type("9", for: levelInput, in: gearLevel, generation: oldLevel)
        model.perform(gearLevel, intent: oldIntent, generation: oldOwner)
        precondition(model.value(of: slotInput, in: gearLevel) == .string("weapon1"))
        precondition(model.value(of: levelInput, in: gearLevel)?.number == 3 && !context.session.currentStatus.busy)
        model.choose("skill1", for: slotInput, in: gearLevel, generation: model.inputGeneration(slotInput, in: gearLevel))
        precondition(model.value(of: levelInput, in: gearLevel)?.number == 7)

        let acquisition = model.workbench.rows.first { $0.id == "acquireEquipment" }!
        let equip = NSHostingView(rootView: TrainerPackAcquisition(model: model, row: acquisition)
            .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
        window.contentView = equip
        let populated: [String: Any] = [
            "phase": "ready", "pid": 4242, "runId": 92, "rows": [[String: Any]](),
            "encounter": ["sceneId": 37],
            "spawnChoices": [
                ["id": "QuickSword", "title": "Balanced Blade", "category": "weapon"],
                ["id": "WolfTrap", "title": "Wolf Trap", "category": "skill"],
            ],
        ]
        report(populated)
        func action() -> NativeAccessibilityControl? {
            nativeAccessibilityControls(equip).first { $0.identifier == "trainer.action.acquireEquipment" }
        }
        let itemID = "trainer.input.spawnChoice", qualityID = "trainer.input.spawnQuality"
        wait("declared 760pt equipment acquisition is mounted") {
            equip.layoutSubtreeIfNeeded()
            return popup(equip, itemID)?.isEnabled == true && textField(equip, "trainer.input.spawnLevel") != nil && action() != nil
        }
        let height = equip.fittingSize.height
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            wait("localized 760pt equipment acquisition") {
                equip.layoutSubtreeIfNeeded()
                return popup(equip, itemID)?.isEnabled == true
            }
            let bounds = window.convertToScreen(equip.convert(equip.bounds, to: nil)).insetBy(dx: -1, dy: -1)
            func frame(_ field: NSView) -> NSRect { window.convertToScreen(field.convert(field.bounds, to: nil)) }
            for control in [frame(textField(equip, "trainer.input.spawnLevel")!), frame(popup(equip, qualityID)!),
                            frame(popup(equip, itemID)!), action()!.frame] {
                precondition(control.width > 0 && control.minX >= bounds.minX && control.maxX <= bounds.maxX)
            }
        }
        localization.language = .en
        let item = acquisition.inputs.last!
        model.search("NoSuchEquipmentXYZ", for: item, names: localization)
        wait("non-matching equipment search disables the picker") {
            equip.layoutSubtreeIfNeeded()
            return popup(equip, itemID)?.isEnabled == false &&
                menuTitle(popup(equip, itemID)) == localization.localized("host.resource.noMatches")
        }
        precondition(!nativeAccessibilityControls(equip).contains {
            $0.role == "AXStaticText" && $0.text == localization.localized("host.resource.noMatches")
        })
        precondition(abs(equip.fittingSize.height - height) <= 1)
        model.search("", for: item, names: localization)
        var absent = populated; absent["spawnChoices"] = [[String: Any]]()
        report(absent)
        wait("no equipment choices leaves a disabled dash") {
            equip.layoutSubtreeIfNeeded()
            return popup(equip, itemID)?.isEnabled == false && menuTitle(popup(equip, itemID)) == "—"
        }
        precondition(abs(equip.fittingSize.height - height) <= 1)
        // Return to the actual signed Worker's detached receipt before testing
        // termination. The direct projection above never sent a native mutation.
        model.refreshFromHost()
        wait("actual offline signed Worker restores the detached baseline") {
            !context.session.currentStatus.busy && model.state == baseline
        }
    }
}
