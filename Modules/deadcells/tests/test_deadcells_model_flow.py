"""Dead Cells first journey: the real Host context, model and backend, offline only.

The module cannot reach the game yet. The player can still set Infinite Health
and Game Speed, keep them in a profile, reset them and run diagnostics, while
Health, Cells and Gold stay unavailable with one reason everywhere they appear.
"""

MGT_PLATFORM = "macos"

import os
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from deadcells_flow_journey_budgets import JOURNEY_BUDGETS  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]

JOURNEY = r"""
func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func wait(_ message: String, for predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    if !predicate() { fail(message) }
}

NSApplication.shared.setActivationPolicy(.accessory)
let args = CommandLine.arguments
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
localization.language = .en
let session = TrainerBackendSession(client: BackendClient(process:
    BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"])))
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session,
    backendScriptURL: URL(fileURLWithPath: args[2]),
    logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3]).appendingPathComponent("trainer.log")),
    localization: localization,
    makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults()) }
)
let model = context.model
wait("the backend did not start") { model.hostActionsEnabled }

// The Host offers no Connect or Launch, and nothing is ever observed.
if model.connectionMode != .offlineOnly || model.connected { fail("Dead Cells must stay offline-only") }

// Health, Cells and Gold give the same reason in the page and in search.
let liveReason = localization.string(model.liveValueUnavailableReason)
if liveReason == model.liveValueUnavailableReason.key { fail("the module string table did not resolve") }
guard let search = DeadCellsGameModule.workbenchSearch(model: model) else { fail("search is missing") }
let results = search.search("", localization)
for id in ["health", "cells", "gold"] {
    guard let result = results.first(where: { $0.id == "deadcells.search.\(id)" }) else { fail("no \(id) result") }
    if result.isAvailable || result.unavailableReason != liveReason { fail("\(id) is not unavailable: \(result)") }
}
if !search.search("Gold", localization).contains(where: { $0.id == "deadcells.search.gold" }) {
    fail("Gold is not found by its English name")
}

// Every planned function is on the page and in search, disabled, with one
// resolved reason, and never shown as active.
let notImplemented = localization.string(TrainerTextToken(key: "deadcells.status.notImplemented"))
if notImplemented == "deadcells.status.notImplemented" { fail("the planned reason did not resolve") }
let plannedIDs = DeadCellsPlannedFunctions.all.map(\.id)
if Set(plannedIDs).count != plannedIDs.count { fail("planned function ids repeat: \(plannedIDs)") }
for function in DeadCellsPlannedFunctions.all {
    let matches = results.filter { $0.id == "deadcells.search.\(function.id)" }
    guard matches.count == 1, let result = matches.first else { fail("\(function.id) needs one search result") }
    let reason = function.blocker == .connection ? liveReason : notImplemented
    if result.isAvailable || result.unavailableReason != reason || result.sectionID != function.section.id {
        fail("\(function.id) search result is wrong: \(result)")
    }
    let presentation = model.plannedPresentation(function)
    let planned = TrainerFeaturePresentation(
        enabled: false, supported: false, connected: false, active: false, dormant: false,
        activationPending: false, canActivate: false, canEditDesired: false, unavailableReason: function.reason
    )
    if presentation != planned { fail("\(function.id) presentation is wrong: \(presentation)") }
}
// Search reveals a value under Expand.
if model.numericControlsExpanded { fail("Values must start collapsed") }
results.first(where: { $0.id == "deadcells.search.brutality" })?.onNavigate()
if !model.numericControlsExpanded { fail("search did not expand Values for Brutality") }
model.numericControlsExpanded = false
// Planned rows build some keys at run time, so check every one resolves in
// both languages: titles, action buttons, search details and known choices.
let planned = DeadCellsPlannedFunctions.self
let withAction = planned.runActions + planned.mutations + planned.progressionActions
    + planned.equipment.filter { $0.id != planned.acquireEquipment.id }
var plannedKeys = planned.all.map(\.titleKey) + planned.all.compactMap(\.detailKey)
plannedKeys += withAction.map { $0.titleKey + ".action" }
plannedKeys += planned.slots + planned.mutationGroups + ["deadcells.status.notLoaded"]
for language in [TrainerPresentationLanguage.en, .zhCN] {
    localization.language = language
    for key in plannedKeys where localization.string(key) == key {
        fail("\(key) has no \(language.rawValue) text")
    }
}
localization.language = .en

// Desired settings stay editable while disconnected, from the page and search.
for cheat in DeadCellsCheats.catalog.definitions {
    guard let result = results.first(where: { $0.id == "deadcells.search.\(cheat.id)" }), result.isAvailable else {
        fail("\(cheat.id) is not available in search")
    }
}
model.setInfiniteHealth(true)
wait("Infinite Health was not acknowledged") { model.infiniteHealth && !model.busy }
// Desired is not observed: the toggle shows the player's choice, never an active cheat.
let health = model.featurePresentation(DeadCellsCheats.infiniteHealth)
let desiredOnly = TrainerFeaturePresentation(
    enabled: true, supported: true, connected: false, active: false, dormant: false,
    activationPending: false, canActivate: false, canEditDesired: true, unavailableReason: nil
)
if health != desiredOnly { fail("Infinite Health presentation is \(health)") }

if !model.setGameSpeed(2.5) { fail("Game Speed 2.5 was not sent") }
wait("Game Speed was not acknowledged") { model.acknowledgedGameSpeed == 2.5 && !model.busy }
if model.setGameSpeed(10.5) { fail("Game Speed outside 0...10 was sent") }

// A profile keeps the settings and shortcuts; Disable All resets the settings.
var saved: Bool?
model.saveProfile("Speedrun") { saved = $0 }
wait("the profile was not saved") { saved == true && model.profiles.map(\.name) == ["Speedrun"] }
let savedSpeedDown = model.shortcutText(.decreaseGameSpeed)
let changedSpeedDown = HotkeyChord(
    keyCode: 0, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "A"
)
if model.setShortcut(.decreaseGameSpeed, chord: changedSpeedDown) != .applied { fail("the shortcut was not set") }
if model.shortcutText(.decreaseGameSpeed) == savedSpeedDown { fail("the shortcut did not change") }
model.disableAll()
wait("Disable All did not reset") { !model.infiniteHealth && model.acknowledgedGameSpeed == 1.0 && !model.busy }
model.loadProfile("Speedrun")
wait("the profile did not restore the settings and shortcut") {
    model.infiniteHealth && model.acknowledgedGameSpeed == 2.5 && !model.busy
        && model.shortcutText(.decreaseGameSpeed) == savedSpeedDown
}

// Diagnostics pass the session and profile store and warn that the game is unreachable.
model.runDiagnostics()
wait("diagnostics did not report") { model.diagnostics.count == 3 }
for check in model.diagnostics {
    let expected: TrainerDiagnosticStatus = check.id == "game_connection" ? .warning : .passed
    if check.status != expected { fail("\(check.id) is \(check.status)") }
}
print("deadcells_model_flow_ok")
"""


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-flow-") as td:
        temp = Path(td).resolve()
        home = temp / "home"
        home.mkdir()
        harness = temp / "main.swift"
        harness.write_text("import AppKit\nimport SwiftUI\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = temp / "deadcells-flow"
        compile_swift_test(
            games=("deadcells",),
            harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", harness],
            output=binary,
            cwd=temp,
        )
        result = launch_fixture(
            [str(binary), FixtureWorker(sys.executable), str(ROOT / "Backend/core/server.py"), str(temp)],
            journey="deadcells.model_flow",
            budgets=JOURNEY_BUDGETS,
            cwd=temp,
            env={
                **os.environ,
                "HOME": str(home),
                "CFFIXED_USER_HOME": str(home),
                "TMPDIR": str(temp),
                "PYTHONDONTWRITEBYTECODE": "1",
            },
            text=True,
            capture_output=True,
        )
        log = temp / "trainer.log"
        assert result.returncode == 0 and "deadcells_model_flow_ok" in result.stdout, (
            result.stdout,
            result.stderr,
            log.read_text(encoding="utf-8") if log.exists() else "",
        )
    print("deadcells_model_flow_test_ok")


if __name__ == "__main__":
    main()
