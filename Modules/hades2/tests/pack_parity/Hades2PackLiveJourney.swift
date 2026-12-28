import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// The page's own controls against the real Worker on a scripted game: what the player picks is what
/// the game is asked for, the acted subject stays picked, and nothing survives the run it belonged to.
@MainActor
enum Hades2PackLiveJourney {
    /// The lines that each compound editor has for what is picked.
    static func checkEditors(_ journey: MountedPackParity, _ model: TrainerPackModel, state: String,
                             chaos: Bool = false, force: Bool = false, uses: Bool = false) {
        var exact = [["title", chaos ? "chaosLevel" : "exactLevel", chaos ? "chaosRarity" : "exactRarity", "search"],
                     ["chaosBlessing", "chaosCurse", "acquireChaosPair"], ["exactSource", "exactReward", "acquireExactBoon"]]
        var effects = [["title", "currentRunTrait", "search"],
                       ["traitLevel", "set_trait_level", "traitRarity", "set_trait_rarity", "remove_trait"]]
        if force { exact.append(["forceExactBoon"]) }
        if uses { effects.append(["traitUses", "set_trait_remaining_uses", "expire_trait"]) }
        journey.checkEditorLayouts(model, state: state, lines: ["exactBoons": exact, "traitManagement": effects])
    }

    static func run(_ journey: MountedPackParity, signed: TrainerGameContext<TrainerPackGame>) throws {
        let fixture = journey.home.appendingPathComponent("Hades2PackFixtures/live", isDirectory: true)
        let scene = fixture.appendingPathComponent("game.json")
        func game() -> [String: Any] {
            try! JSONSerialization.jsonObject(with: Data(contentsOf: scene)) as! [String: Any]
        }
        /// The game goes on by itself: the page has not heard of it yet.
        func change(_ body: (inout [String: Any]) -> Void) {
            var fields = game()
            body(&fields)
            try! JSONSerialization.data(withJSONObject: fields).write(to: scene, options: .atomic)
        }
        func requests() -> [[String: Any]] {
            ((try? String(contentsOf: fixture.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        }
        let monitor = TrainerTargetProcessMonitor(snapshot: {
            let pid = (game()["pid"] as? Int).map(Int32.init)
            return .init(isRunning: pid != nil, launchGeneration: 0, processIdentifier: pid)
        })
        let process = BackendProcess(executableURL: fixture.appendingPathComponent("hades2-worker"))
        let session = signed.session.mountedFixtureSession(process: process, ownershipDirectory: fixture)
        defer { session.stop(suppressTerminationError: true) }
        let context = TrainerGameContext<TrainerPackGame>(
            identity: signed.identity, session: session,
            logSink: TrainerLogSink(url: fixture.appendingPathComponent("host.log")), targetMonitor: monitor,
            makeModel: { TrainerPackModel(workbench: signed.model.workbench, commands: signed.model.commands,
                                          services: $0, defaults: InMemoryDefaults()) })
        journey.require(session.isStarted && session.hasTargetOwnership, "the scripted Worker did not start")
        let model = context.model
        let host = NSHostingView(rootView: TrainerPackView(model: model).frame(width: 1050)
            .environmentObject(journey.localization).trainerTheme(.standard))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1050, height: 1200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }

        func settled(_ message: String, _ condition: () -> Bool) {
            journey.wait("live Hades II: " + message) {
                host.layoutSubtreeIfNeeded()
                return !session.currentStatus.busy && condition()
            }
        }
        func picker(_ input: String) -> String { "trainer.input." + input }
        func options(_ input: String) -> [String] { journey.options(picker(input), in: host).compactMap { $0.representedObject as? String } }
        func picked(_ input: String) -> String? {
            journey.options(picker(input), in: host).first { $0.state == .on }?.representedObject as? String
        }
        func number(_ input: String) -> String? { journey.field(picker(input), in: host)?.stringValue }
        /// A button acts only on the picks that it was drawn for, so the page must show this one first.
        func pick(_ choice: String, _ input: String) {
            journey.pick(choice, in: picker(input), root: host)
            settled("the pick \(choice)") { picked(input) == choice }
        }
        /// One press sends one request of its own, with exactly these fields.
        var used = Set<String>()
        func act(_ action: String, _ command: String, _ expected: [String: Any], ran: Bool = true) {
            let before = requests().count
            journey.press("trainer.action." + action, in: host)
            settled(command) { requests().count > before }
            let sent = requests().dropFirst(before)
            var params = sent.first!["params"] as! [String: Any]
            let own = (params.removeValue(forKey: "requestId") as? String).map { used.insert($0).inserted } == true
            journey.require(sent.count == 1 && own && sent.first!["command"] as? String == command && sent.first!["ran"] as? Bool == ran
                            && NSDictionary(dictionary: params).isEqual(to: expected),
                            "\(action) sent \(Array(sent)), expected \(command) \(expected)")
        }
        func trait(_ run: String, _ instance: Int, level: Int) -> [String: Any] {
            ["generationId": run, "runId": run, "instanceId": "\(run)-\(instance)", "trait": ["FirstEffect", "SecondEffect"][instance - 1],
             "family": "temporary", "expectedLevel": level, "expectedSameNameCount": 1, "expectedRarity": "Rare"]
        }

        settled("detached") { model.state != nil && !model.connected }
        journey.require(options("worldExitDoor").isEmpty && options("currentRunTrait").isEmpty && requests().isEmpty,
                        "a detached page offered something of a run")
        change { $0["pid"] = 4101 }
        monitor.refresh()
        // Until the Worker has reported this process, the page is still asking and would drop a connect.
        settled("the game is found") { model.connectionMode == .attachable && model.state?.detail?.arguments?.last == "4101" }
        model.connectFromHost(reason: .manual)
        settled("both exits and effects") {
            model.connected && options("worldExitDoor") == ["A-d1", "A-d2"] && options("currentRunTrait") == ["1:A1:AA-1", "1:A1:AA-2"]
        }
        checkEditors(journey, model, state: "effect")

        // An exit's rewards are in a submenu of their room. A refused room is one refused choice.
        pick("A-d2", "worldExitDoor")
        settled("the second exit's own choices") { options("worldExitTarget").contains("4:A-d2miniboss>HeraUpgrade") }
        let menu = journey.popup(picker("worldExitTarget"), in: host)!.menu!
        let rooms = menu.items.filter { $0.submenu != nil }
        journey.require(rooms.count == 2 && rooms.allSatisfy { $0.submenu!.items.filter { $0.representedObject != nil }.count == 3 }
                        && !options("worldExitTarget").contains { $0.contains("A-d1") }
                        && menu.items.filter { $0.representedObject != nil }.map(\.isEnabled) == [true, false],
                        "the second exit's menu: \(menu.items.map { [$0.title] + ($0.submenu?.items.map(\.title) ?? []) })")
        pick("4:A-d2miniboss>HeraUpgrade", "worldExitTarget")
        settled("the picked room and reward, with their warning") {
            let shown = journey.picked(picker("worldExitTarget"), in: host) ?? ""
            return shown.hasPrefix(rooms[1].title + " · ") && shown.contains(" · ⚠︎ ")
        }
        act("applyWorldExit", "apply_world_exit", ["doorToken": "A-d2", "room": "miniboss", "reward": "HeraUpgrade"])
        let lease = ((game()["state"] as! [String: Any])["worldActions"] as! [String: Any])["exits"] as! [[String: Any]]
        let token = (lease[1]["activeLease"] as! [String: Any])["leaseToken"] as! String
        settled("the changed exit stays picked, with its undo") {
            model.actionIntent(row("applyWorldExit")).picks == ["worldExitDoor": "A-d2", "worldExitTarget": "4:A-d2miniboss>HeraUpgrade"]
                && model.actionIntent(row("applyWorldExit")).latched
        }
        act("applyWorldExit", "cancel_world_exit", ["doorToken": "A-d2", "leaseToken": token])
        settled("the exit whose change was undone stays picked") {
            let intent = model.actionIntent(row("applyWorldExit"))
            return intent.picks["worldExitDoor"] == "A-d2" && !intent.latched
        }

        // Two edits of the second effect, without picking it again.
        pick("1:A1:AA-2", "currentRunTrait")
        settled("the second effect's own level") { number("traitLevel") == "3" }
        journey.type("5", in: picker("traitLevel"), root: host)
        act("set_trait_level", "set_trait_level", trait("A", 2, level: 2).merging(["targetLevel": 5]) { $1 })
        settled("the edited effect stays picked") { picked("currentRunTrait") == "1:A1:AA-2" && number("traitLevel") == "6" }
        journey.type("9", in: picker("traitLevel"), root: host)
        act("set_trait_level", "set_trait_level", trait("A", 2, level: 5).merging(["targetLevel": 9]) { $1 })
        settled("and again") { picked("currentRunTrait") == "1:A1:AA-2" && number("traitLevel") == "10" }

        // Exactly the picked boon, rarity and level, then exactly the picked pair, which has no level.
        pick("Boon2", "exactReward")
        settled("the picked boon's own rarities") { options("exactRarity") == ["Common", "Rare", "Epic"] && number("exactLevel") == "1" }
        pick("Rare", "exactRarity")
        journey.type("8", in: picker("exactLevel"), root: host)
        act("acquireExactBoon", "spawn_reward", ["reward": "Boon2", "rarity": "Rare", "level": 8])
        pick("Blessing2", "chaosBlessing")
        settled("the picked blessing's own rarities") { options("chaosRarity") == ["Common", "Epic"] && number("chaosLevel") == ""
            && journey.field(picker("chaosLevel"), in: host)?.isEnabled == false && number("exactLevel") == nil }
        checkEditors(journey, model, state: "chaos-pair", chaos: true)
        pick("Curse2", "chaosCurse")
        pick("Epic", "chaosRarity")
        act("acquireChaosPair", "acquire_chaos_pair", ["blessing": "BlessingNative2", "curse": "CurseNative2", "rarity": "Epic"])

        // The other Acquire button must first show its changed settings. The old level 8 is not revived,
        // and the compatible shared rarity is not replaced with this row's catalog default.
        let beforeSwitch = requests().count
        journey.press("trainer.action.acquireExactBoon", in: host)
        settled("show the changed exact settings before acting") {
            number("exactLevel") == "1" && picked("exactRarity") == "Epic"
                && model.actionIntent(row("acquireExactBoon")).latched
        }
        journey.require(requests().count == beforeSwitch, "switching targets silently used a hidden setting")
        act("acquireExactBoon", "spawn_reward", ["reward": "Boon2", "rarity": "Epic", "level": 1])

        // The next run began without a sign. What is picked and typed still names the old one, so the game refuses it.
        pick("A-d2", "worldExitDoor")
        pick("1:A1:AA-2", "currentRunTrait")
        journey.type("12", in: picker("traitLevel"), root: host)
        let next = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appendingPathComponent("next.json"))) as! [String: Any]
        change { $0["generation"] = next["generation"]; $0["state"] = next["state"] }
        act("set_trait_level", "set_trait_level", trait("A", 2, level: 9).merging(["targetLevel": 12]) { $1 }, ran: false)
        model.refreshFromHost()
        settled("only the new run") {
            options("worldExitDoor") == ["B-d1", "B-d2"] && options("currentRunTrait") == ["1:B1:BB-1", "1:B1:BB-2"]
        }
        journey.require(model.actionIntent(row("applyWorldExit")).picks["worldExitDoor"] == "B-d1"
                        && picked("currentRunTrait") == "1:B1:BB-1" && number("traitLevel") == "3"
                        && options("worldExitTarget").allSatisfy { $0.contains("B-d1") },
                        "a pick or a typed level outlived its run")
        act("set_trait_level", "set_trait_level", trait("B", 1, level: 2).merging(["targetLevel": 3]) { $1 })

        // Back at the main menu there is no run, and the same process brings the next one.
        let sent = requests().count
        model.lifecycle!.onEvent!(.mainMenu)
        settled("the main menu ends the run") { options("worldExitDoor").isEmpty && options("currentRunTrait").isEmpty }
        journey.require(requests().count == sent, "leaving a run sent something to the game")
        // The log can miss the line that ends the load. Then the player's own refresh brings the page back,
        // but only once the game has really reloaded.
        func reads() -> Int {
            try! String(contentsOf: fixture.appendingPathComponent("host.log"), encoding: .utf8).components(separatedBy: " request status · ").count
        }
        func refresh() {
            settled("ready to refresh") { true }
            let before = reads()
            model.refreshFromHost()
            settled("the refresh is answered") { reads() == before + 1 }
        }
        /// What the game says of the same run, and what the page shows after a refresh.
        func stays(_ message: String, status: String, scene: String) {
            change {
                var state = $0["state"] as! [String: Any]
                state["status"] = status
                state["scene"] = scene
                $0["state"] = state
            }
            refresh()
            journey.require(options("worldExitDoor").isEmpty && options("currentRunTrait").isEmpty, message)
        }
        stays("the run before the menu came back", status: "ready", scene: "run")
        stays("a loading run came back", status: "waiting", scene: "loading")
        stays("the same run came back after it was seen loading", status: "ready", scene: "run")
        change { $0["generation"] = "C" }
        refresh()
        settled("the reloaded run without a ready line") { options("worldExitDoor") == ["B-d1", "B-d2"] && !options("currentRunTrait").isEmpty }
        model.lifecycle!.onEvent!(.mainMenu)
        settled("the main menu again") { options("worldExitDoor").isEmpty }
        model.lifecycle!.onEvent!(.runtimeReady)
        settled("the next scene") { options("worldExitDoor") == ["B-d1", "B-d2"] && !options("currentRunTrait").isEmpty }

        // A keepsake can be forced and has no level. One effect has uses left, the other's removal names it.
        let limited: [String: Any] = ["remainingUses": 3, "canSetRemainingUses": true, "canExpire": true]
        let named: [String: Any] = ["name": "RoomRewardEmptyMaxHealthTrait", "family": "boon", "removalScopeAllMatching": true]
        change {
            var state = $0["state"] as! [String: Any]
            let effects = state["currentRunTraits"] as! [[String: Any]]
            state["currentRunTraits"] = [effects[0].merging(limited) { $1 }, effects[1].merging(named) { $1 }]
            $0["state"] = state
        }
        refresh()
        pick("1:B1:BB-1", "currentRunTrait")
        settled("the effect's own uses") { number("traitUses") == "3" }
        pick(options("exactSource").last!, "exactSource")
        settled("the keepsakes") { options("exactReward") == ["Keepsake1"] }
        pick("Keepsake1", "exactReward")
        checkEditors(journey, model, state: "effect-uses-force", force: true, uses: true)
        pick("1:B1:BB-2", "currentRunTrait")
        settled("the other effect has no uses") { number("traitUses") == nil }
        checkEditors(journey, model, state: "effect-long-name", force: true)

        // Another process has nothing of the last one, not even its effects with the same names.
        change { $0["pid"] = NSNull() }
        monitor.refresh()
        settled("the game quit") { !model.connected && options("worldExitDoor").isEmpty && options("currentRunTrait").isEmpty }
        journey.require(requests().count == sent, "a game that quit was sent something")
        print("hades2_pack_live_owner_receipts_ok")

        func row(_ id: String) -> GamePackWorkbench.Row { model.workbench.rows.first { $0.id == id }! }
    }
}
