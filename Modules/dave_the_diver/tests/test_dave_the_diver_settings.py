"""Run the Dave preference and snapshot contracts without launching a worker or a game."""

MGT_PLATFORM = "both"

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from textwrap import indent

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import launch_fixture
from offline_xctest import run_offline_xctest
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint

STUBS = r'''
import Foundation

enum SelectedWorkerCommand { case disableAll, disconnect, setFeature, setGameSpeed, setLock, setValue, status }
struct WorkerFailure: Error {
    let code: String
    init(_ code: String, _ presentation: String) { self.code = code }
    static func invalid(_ detail: String) -> Self { Self("invalid_request", detail) }
}
enum DaveLive { static let unavailable = WorkerFailure.invalid("unavailable") }

'''

PREFERENCES = r'''
let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_SETTINGS"])
let url = URL(fileURLWithPath: path)
let legacy = VersionedDocumentStore(path: url, versions: 1...1)
let store = VersionedDocumentStore(path: url, versions: 1...2)
let empty = DavePreferences()
let oldNames = ["ammo", "autoHarpoon", "damage", "freezeFish", "infiniteBattery", "infiniteDrones",
                "infiniteItems", "infiniteTraps", "oxygen", "perfectCatch", "stealth", "weightless"]
try legacy.save(["desired": oldNames, "desiredSpeed": Float(1.6)])
let original = try Data(contentsOf: url)
let first = try DavePreferences.load(store, trainer: "first")
let untouched = try Data(contentsOf: url)
XCTAssertTrue(first == empty && original == untouched)
let armed = try first.setting(.setFeature, ["feature": "perfectCatch", "enabled": true])!
let freezing = try armed.setting(.setFeature, ["feature": "freezeFish", "enabled": true])!
let speed = try freezing.setting(.setGameSpeed, ["value": 1.6])!
let amount = try speed.setting(.setValue, ["field": "gold", "value": 888])
let lock = try speed.setting(.setLock, ["field": "gold", "locked": true])
XCTAssertTrue(amount == nil && lock == nil)
try speed.save(store, trainer: "first")
let resumed = try DavePreferences.load(store, trainer: "first")
let fresh = try DavePreferences.load(store, trainer: "second")
XCTAssertTrue(speed == resumed && resumed.switches == ["perfectCatch", "freezeFish"])
XCTAssertTrue(resumed.speed == Float(1.6) && fresh == empty)
let reset = try resumed.setting(.disableAll, [:])!
try reset.save(store, trainer: "first")
let afterQuit = try DavePreferences.load(store, trainer: "first")
XCTAssertTrue(afterQuit == empty)

let future = VersionedDocumentStore(path: url, versions: 1...3)
try future.save(["desired": oldNames, "desiredSpeed": Float(2)])
let before = try Data(contentsOf: url)
do { _ = try DavePreferences.load(store, trainer: "first"); XCTFail("accepted future version") }
catch BackendStorageError.unsupportedVersion(3) {}
do { try empty.save(store, trainer: "second"); XCTFail("overwrote future version") }
catch BackendStorageError.unsupportedVersion(3) {}
let after = try Data(contentsOf: url)
XCTAssertTrue(after == before)

// Exercise the 32-bit feature mask and the boundary between outcome counters
// and the amount slots. Unavailable controls cannot report completed work.
let read = DaveLive.Packet()
let mask = DaveLive.features["perfectCatch"]! | DaveLive.features["freezeFish"]!
var observation: [UInt32] = read.echo + [1, mask, mask, 0, 4099, 0, 1, 1, 0, 0, 0, 0, mask, 2, 6]
observation += Array(repeating: 0, count: 30)
observation[19] = Float(54).bitPattern
observation[20] = Float(120).bitPattern
observation[31] = Float(4305).bitPattern
let snap = try DaveLive.Snapshot(observation, request: read)
XCTAssertTrue(snap.frozenFish == 2 && snap.removedStops == 6)
XCTAssertTrue(snap.values["gold"] == 4305 && snap.values["oxygenLevel"] == 54)
let current = try DaveLive.packet(.setValue, ["field": "gold", "value": 538, "generation": 1], observed: snap)
XCTAssertTrue(current.value == 538)
let currentLock = try DaveLive.packet(.setLock, ["field": "gold", "locked": true, "generation": 1], observed: snap)
XCTAssertTrue(currentLock.enabled)
for generation: Any in [0, 2, -1, 1.25, true, "1", NSNull(), UInt64(UInt32.max) + 1] {
    for command in [SelectedWorkerCommand.setValue, .setLock] {
        var params: [String: Any] = ["field": "gold", "generation": generation]
        if command == .setLock { params["locked"] = true } else { params["value"] = 538 }
        do {
            _ = try DaveLive.packet(command, params, observed: snap)
            XCTFail("accepted a stale or malformed scene edit")
        } catch let error as WorkerFailure {
            let stale = (generation as? Int).map { $0 == 0 || $0 == 2 } ?? false
            XCTAssertTrue(error.code == (stale ? "not_ready" : "invalid_request"))
        }
    }
}
XCTAssertTrue((try? DaveLive.packet(.setValue, ["field": "gold", "value": 538], observed: snap)) == nil)
// A story lock defers only the new speed. The previous rate cannot serve
// as confirmation of the plan, even if it had been active before the lock.
let plan = DaveLive.settingsPacket(speed)
var clock = plan.echo + observation.dropFirst(4)
let pending = try DaveLive.Snapshot(clock, request: plan)
XCTAssertTrue(pending.active == mask && pending.values["gameSpeed"] == nil && pending.values["gold"] == 4305)
clock[5] |= DaveLive.features["gameSpeed"]!
clock[6] = clock[5]
clock[8] |= 1 << 10
clock[29] = Float(2).bitPattern
XCTAssertTrue((try? DaveLive.Snapshot(clock, request: plan)) == nil)
clock[29] = plan.value.bitPattern
let applied = try DaveLive.Snapshot(clock, request: plan)
XCTAssertTrue(applied.values["gameSpeed"] == speed.speed)
for (index, invalid) in [(0, UInt32(0xd8)), (17, 2049), (6, 0), (11, 2)] {
    var bad = observation
    bad[index] = invalid
    XCTAssertTrue((try? DaveLive.Snapshot(bad, request: read)) == nil)
}
var thawed = observation
thawed[6] = DaveLive.features["perfectCatch"]!
thawed[17] = 0
let afterRelease = try DaveLive.Snapshot(thawed, request: read)
XCTAssertTrue(afterRelease.frozenFish == 0 && afterRelease.removedStops == 6)
thawed[6] = 0
thawed[17] = 1
XCTAssertTrue((try? DaveLive.Snapshot(thawed, request: read)) == nil)

'''

SCENE_RECEIPTS = STUBS + main_actor_entrypoint(r'''
// Verify the actual C policy receipts through the production Swift decoder.
// These values come from the in-memory scene, including a stale refusal.
let stream = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let frames = try stream.split(separator: "\n").map { line -> DaveLive.Snapshot in
    let words = try JSONDecoder().decode([UInt32].self, from: Data(line.utf8))
    let request = DaveLive.Packet(action: words[1], enabled: words[2] == 1, value: Float(bitPattern: words[3]))
    return try DaveLive.Snapshot(words, request: request)
}
precondition(Set(frames.map(\.region)) == [0, 1, 2, 3])
precondition(frames.filter { !$0.accepted }.map { $0.values["gold"] } == [3])
precondition(frames.filter { $0.region == 0 }.allSatisfy { $0.active == 0 && $0.values.isEmpty && $0.locked.isEmpty })
let refilled = frames.first { $0.values["drones"] == 3 }!
precondition(refilled.active & DaveLive.features["infiniteDrones"]! != 0)
let service = frames.first { $0.region == 2 }!
precondition(service.active & DaveLive.features["patientCustomers"]! != 0)
let wasabi = DaveLive.features["infiniteWasabi"]!
precondition(frames.contains { $0.values["wasabi"] == 0 && $0.available & wasabi != 0 && $0.active & wasabi == 0 })
precondition(frames.contains { $0.values["wasabi"] == 20 && $0.active & wasabi != 0 })
precondition(service.values["stamina"] == 0.5 && service.values["oxygenLevel"] == nil)
precondition(service.generation != refilled.generation && service.locked.isEmpty)
let loading = frames.first { $0.region == 0 }!
precondition((try? DaveLive.packet(.setLock, ["field": "gold", "locked": true,
    "generation": loading.generation], observed: loading)) == nil)
print("dave_scene_receipts_ok", frames.count)
''')

with tempfile.TemporaryDirectory(prefix="mgt-dave-settings-") as scratch:
    directory = Path(scratch)
    sources = [
        ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Backend/State/BackendFiles.swift",
        ROOT / "Sources/Backend/State/VersionedDocumentStore.swift",
        MODULE / "worker/Live/DavePacket.swift",
        MODULE / "worker/Live/DavePreferences.swift",
    ]
    preferences = directory / "DavePreferenceTests.swift"
    preferences.write_text(
        STUBS + "import XCTest\n\nfinal class FixtureContracts: XCTestCase {\n"
        "    func testPreferencesAndSnapshot() async throws {\n"
        "        try await MainActor.run {\n" +
        indent(PREFERENCES, "            ") +
        "        }\n    }\n}\n"
    )
    run_offline_xctest("dave_the_diver_settings",
        test_sources=[*sources, preferences],
        methods=["testPreferencesAndSnapshot"],
        inputs={"SETTINGS": directory / "settings.json"},
    )

    # Keep the independently guarded C-to-Swift policy receipt journey.
    scenes = directory / "DaveScenes"
    subprocess.run([
        shutil.which("clang") or "cc", "-std=c11", "-Wall", "-Wextra", "-Werror",
        str(MODULE / "tests/fixtures/DaveScenes.c"), "-lm", "-o", str(scenes),
    ], check=True)
    receipts = directory / "observations.jsonl"
    result = launch_fixture(
        [scenes], check=True, journey="dave_the_diver.scenes", budgets={"dave_the_diver.scenes": 5.0},
        capture_output=True, text=True,
    )
    receipts.write_text(result.stdout)
    harness = directory / "main.swift"
    harness.write_text(SCENE_RECEIPTS)
    binary = directory / "DaveSettings"
    build_offline_fixture("dave_the_diver_settings",
        modules=[],
        output=binary,
        harness_sources=[*sources, harness],
    )
    launch_fixture(
        [binary, receipts],
        check=True,
        journey="dave_the_diver.settings",
        budgets={"dave_the_diver.settings": 10.0},
    )
    print("dave_settings_ok")
