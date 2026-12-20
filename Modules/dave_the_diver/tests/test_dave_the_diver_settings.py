"""Run the Dave preference and snapshot contracts without launching a worker or a game."""

from pathlib import Path
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint

HARNESS = r'''
import Foundation

enum SelectedWorkerCommand { case disableAll, disconnect, setFeature, setGameSpeed, setLock, setValue, status }
enum WorkerFailure: Error { case invalid(String) }
enum DaveLive { static let unavailable = WorkerFailure.invalid("unavailable") }

''' + main_actor_entrypoint(r'''
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let legacy = VersionedDocumentStore(path: url, versions: 1...1)
let store = VersionedDocumentStore(path: url, versions: 1...2)
let empty = DavePreferences()
let oldNames = ["ammo", "autoHarpoon", "damage", "freezeFish", "infiniteBattery", "infiniteDrones",
                "infiniteItems", "infiniteTraps", "oxygen", "perfectCatch", "stealth", "weightless"]
try legacy.save(["desired": oldNames, "desiredSpeed": Float(1.6)])
let original = try Data(contentsOf: url)
let first = try DavePreferences.load(store, trainer: "first")
let untouched = try Data(contentsOf: url)
precondition(first == empty && original == untouched)
let armed = try first.setting(.setFeature, ["feature": "perfectCatch", "enabled": true])!
let freezing = try armed.setting(.setFeature, ["feature": "freezeFish", "enabled": true])!
let speed = try freezing.setting(.setGameSpeed, ["value": 1.6])!
let amount = try speed.setting(.setValue, ["field": "gold", "value": 888])
let lock = try speed.setting(.setLock, ["field": "gold", "locked": true])
precondition(amount == nil && lock == nil)
try speed.save(store, trainer: "first")
let resumed = try DavePreferences.load(store, trainer: "first")
let fresh = try DavePreferences.load(store, trainer: "second")
precondition(speed == resumed && resumed.switches == ["perfectCatch", "freezeFish"])
precondition(resumed.speed == Float(1.6) && fresh == empty)
let reset = try resumed.setting(.disableAll, [:])!
try reset.save(store, trainer: "first")
let afterQuit = try DavePreferences.load(store, trainer: "first")
precondition(afterQuit == empty)

let future = VersionedDocumentStore(path: url, versions: 1...3)
try future.save(["desired": oldNames, "desiredSpeed": Float(2)])
let before = try Data(contentsOf: url)
do { _ = try DavePreferences.load(store, trainer: "first"); fatalError("accepted future version") }
catch BackendStorageError.unsupportedVersion(3) {}
do { try empty.save(store, trainer: "second"); fatalError("overwrote future version") }
catch BackendStorageError.unsupportedVersion(3) {}
let after = try Data(contentsOf: url)
precondition(after == before)

// Exercise the 32-bit feature mask and the boundary between outcome counters
// and the amount slots. Unavailable controls cannot report completed work.
let read = DaveLive.Packet()
let mask = DaveLive.features["perfectCatch"]! | DaveLive.features["freezeFish"]!
var observation: [UInt32] = read.echo + [1, mask, mask, 0, 4099, 0, 1, 1, 0, 0, 0, 0, mask, 2, 3, 1, 4, 6]
observation += Array(repeating: 0, count: 30)
observation[22] = Float(54).bitPattern
observation[23] = Float(120).bitPattern
observation[34] = Float(4305).bitPattern
let snap = try DaveLive.Snapshot(observation, request: read)
precondition(snap.frozenFish == 2 && snap.promotedFish == 3 && snap.skippedFish == 1)
precondition(snap.directThreeStarFish == 4 && snap.removedStops == 6)
precondition(snap.values["gold"] == 4305 && snap.values["oxygenLevel"] == 54)
// A story lock defers only the new speed. The previous rate cannot serve
// as confirmation of the plan, even if it had been active before the lock.
let plan = DaveLive.settingsPacket(speed)
var clock = plan.echo + observation.dropFirst(4)
let pending = try DaveLive.Snapshot(clock, request: plan)
precondition(pending.active == mask && pending.values["gameSpeed"] == nil && pending.values["gold"] == 4305)
clock[5] |= DaveLive.features["gameSpeed"]!
clock[6] = clock[5]
clock[8] |= 1 << 10
clock[32] = Float(2).bitPattern
precondition((try? DaveLive.Snapshot(clock, request: plan)) == nil)
clock[32] = plan.value.bitPattern
let applied = try DaveLive.Snapshot(clock, request: plan)
precondition(applied.values["gameSpeed"] == speed.speed)
for (index, invalid) in [(0, UInt32(0xd7)), (17, 2049), (6, 0), (11, 2)] {
    var bad = observation
    bad[index] = invalid
    precondition((try? DaveLive.Snapshot(bad, request: read)) == nil)
}
var thawed = observation
thawed[6] = DaveLive.features["perfectCatch"]!
thawed[17] = 0
let afterRelease = try DaveLive.Snapshot(thawed, request: read)
precondition(afterRelease.frozenFish == 0 && afterRelease.removedStops == 6)
thawed[6] = 0
thawed[18] = 0
thawed[19] = 0
precondition((try? DaveLive.Snapshot(thawed, request: read)) == nil)
''')

with tempfile.TemporaryDirectory(prefix="mgt-dave-settings-") as scratch:
    directory = Path(scratch)
    harness = directory / "main.swift"
    harness.write_text(HARNESS)
    binary = directory / "DaveSettings"
    compile_swift_test(
        modules=[],
        output=binary,
        harness_sources=[
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Backend/State/VersionedDocumentStore.swift",
            MODULE / "worker/Live/DavePacket.swift",
            MODULE / "worker/Live/DavePreferences.swift",
            harness,
        ],
    )
    launch_fixture(
        [binary, directory / "settings.json"],
        check=True,
        journey="dave_the_diver.settings",
        budgets={"dave_the_diver.settings": 10.0},
    )
    print("dave_settings_ok")
