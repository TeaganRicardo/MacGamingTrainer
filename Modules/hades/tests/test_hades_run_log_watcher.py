MGT_PLATFORM = "macos"

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from macos_fixture_policy import launch_fixture
from hades_journey_budgets import JOURNEY_BUDGETS
from pathlib import Path
import shutil
from swift_test_compiler import compile_swift_test
import tempfile
import textwrap

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
if not SWIFTC:
    raise SystemExit("swiftc required for HadesRunLogWatcher test")

main_source = r"""
import Foundation

// HadesLaunchAttachGate belongs to target lifetime and refuses unverified readiness or restart-required state.
var readyGate = HadesLaunchAttachGate()
readyGate.observeRuntimeReady()
if !readyGate.deferUntilReady(targetJustLaunched: true, canObserveLifecycle: true) {
    fatalError("Hades launch-time readiness gate was not armed")
}
if readyGate.consumeIfEligible(
    backendAvailable: true, busy: false, connected: false, exiting: false, requiresTargetRestart: true
) {
    fatalError("Hades launch gate attached when restart was required")
}
if !readyGate.consumeIfEligible(
    backendAvailable: true, busy: false, connected: false, exiting: false, requiresTargetRestart: false
) {
    fatalError("Hades launch gate lost boot-ready signal")
}
readyGate.targetLifetimeChanged()
if !readyGate.deferUntilReady(targetJustLaunched: true, canObserveLifecycle: true) {
    fatalError("replacement target failed to arm launch gate")
}
if readyGate.consumeIfEligible(
    backendAvailable: true, busy: false, connected: false, exiting: false, requiresTargetRestart: false
) {
    fatalError("old process readiness escaped target lifetime")
}

// HadesRunLogRefreshGate must refuse while busy, disconnected, exiting, or restart-required.
if HadesRunLogRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: true, busy: false, exiting: false, requiresTargetRestart: true
) {
    fatalError("refresh gate consumed while restart was required")
}
if !HadesRunLogRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: true, busy: false, exiting: false, requiresTargetRestart: false
) {
    fatalError("refresh gate rejected clean room-load refresh")
}

let fileManager = FileManager.default
guard CommandLine.arguments.count == 2 else {
    fatalError("temporary Hades support directory argument required")
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let logURL = directory.appendingPathComponent("Hades.log")

try? fileManager.removeItem(at: directory)
try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
// Only the latest complete boundary can seed a Trainer opened mid-session.
// Never replay old boot signals or seed the next game from an unchanged file.
let startupCases: [(String, HadesRunLogEvent?)] = [
    ("MainMenuScreen.sjson\nidle\nWorld::Begin()", .mainMenu),
    ("MainMenuScreen.sjson\nWorld::Begin()\n", .roomTransitionStarted),
    ("MainMenuScreen.sjson\nend of postLoadTask\n", nil),
    ("MainMenuScreen.sjson\nApp.cpp:1 Shutting down\nLua interface destroyed\n", nil),
    ("MainMenuScreen.sjson\nApp.cpp:1 App Initialize\n", nil),
    ("Done with boot load\nLua interface destroyed\n", .runtimeReset),
]
for (text, expected) in startupCases {
    try Data(text.utf8).write(to: logURL)
    let startup = HadesRunLogWatcher(directoryURL: directory) { _ in fatalError("replayed startup data") }
    guard startup.targetLifetimeChanged(running: true) == expected,
          startup.targetLifetimeChanged(running: true) == nil else {
        fatalError("incorrect startup scene for \(text)")
    }
    startup.stop()
}
try Data("seed\n".utf8).write(to: logURL)

var events: [HadesRunLogEvent] = []
let watcher = HadesRunLogWatcher(directoryURL: directory) { event in
    events.append(event)
}
watcher.start()

func pump(_ seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
}

func append(_ text: String) throws {
    let handle = try FileHandle(forWritingTo: logURL)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.synchronize()
    try handle.close()
}

pump(0.35)

// Boot sequence: early Lua destroy + Done with boot load + Launch took coalesces to runtimeReset + single bootReady.
try append(
    "2026-11-27 App.cpp:414 DBG| App Initialize\n" +
    "2026-11-27 LuaExt.cpp:453 INFO| Lua interface destroyed\n" +
    "2026-11-27 LaunchScreen.cpp:301 DBG| Done with boot load\n" +
    "2026-11-27 LaunchScreen.cpp:667 DBG| Launch took 5.852 seconds\n"
)
let bootDeadline = Date().addingTimeInterval(2)
while events.count < 2 && Date() < bootDeadline { pump(0.01) }
if events != [.runtimeReset, .bootReady] {
    fatalError("Hades boot log sequence mismatch: \(events)")
}

// Pause menu (World::Stop + PauseScreen.sjson) must NEVER trigger mainMenu or refresh.
events.removeAll()
try append(
    "2026-11-27 UnixFileSystem.cpp DBG| Content/Game/GUI/PauseScreen.sjson\n" +
    "2026-11-27 World.cpp:1593 INFO| World::Stop()\n"
)
pump(0.3)
if !events.isEmpty {
    fatalError("Pause menu unexpectedly emitted events: \(events)")
}

// Save load & room transition: App.Reset Start -> World::Begin() -> end of postLoadTask.
try append(
    "2026-11-27 App.cpp:1488 DBG| App.Reset Start\n" +
    "2026-11-27 LuaExt.cpp:453 INFO| Lua interface destroyed\n" +
    "2026-11-27 World.cpp:1526 INFO| World::Begin() -> DeathArea\n" +
    "2026-11-27 World.cpp:1440 DBG| end of postLoadTask\n"
)
let roomDeadline = Date().addingTimeInterval(2)
while events.count < 3 && Date() < roomDeadline { pump(0.01) }
if events != [.runtimeReset, .roomTransitionStarted, .roomLoaded] {
    fatalError("Save load / room transition mismatch: \(events)")
}

// Quit to Main Menu emits mainMenu; Shutdown suppresses trailing Lua interface destroyed.
events.removeAll()
try append(
    "2026-11-27 World.cpp:1593 INFO| World::Stop()\n" +
    "2026-11-27 UnixFileSystem.cpp:94 ERR| Error opening file: .../Content/Game/MainMenuScreen.sjson\n" +
    "2026-11-27 App.cpp:255 DBG| Shutting down\n" +
    "2026-11-27 LuaExt.cpp:445 INFO| Lua interface destroyed\n"
)
let menuDeadline = Date().addingTimeInterval(2)
while events.isEmpty && Date() < menuDeadline { pump(0.01) }
pump(0.2)
if events != [.mainMenu] {
    fatalError("MainMenu / Shutting down mismatch: \(events)")
}

// Log rotation & truncation recover and re-arm events cleanly.
events.removeAll()
let rotatedURL = directory.appendingPathComponent("Hades.log.previous")
try? fileManager.removeItem(at: rotatedURL)
try fileManager.moveItem(at: logURL, to: rotatedURL)
try Data("new run log\n".utf8).write(to: logURL)
pump(0.4)
try append("2026-11-27 World.cpp:1526 INFO| World::Begin() DeathArea -> RoomPreRun\n2026-11-27 World.cpp:1433 DBG| Finished PostLaod\n")
let rotDeadline = Date().addingTimeInterval(2)
while events.count < 2 && Date() < rotDeadline { pump(0.01) }
if events != [.roomTransitionStarted, .roomLoaded] {
    fatalError("Log rotation recovery mismatch: \(events)")
}

let truncating = try FileHandle(forWritingTo: logURL)
try truncating.truncate(atOffset: 0)
try truncating.write(contentsOf: Data("2026-11-27 World.cpp:1526 INFO| World::Begin() RoomPreRun -> A_Combat01\n2026-11-27 World.cpp:1440 DBG| end of postLoadTask\n".utf8))
try truncating.synchronize()
try truncating.close()
let truncDeadline = Date().addingTimeInterval(2)
while events.count < 4 && Date() < truncDeadline { pump(0.01) }
watcher.stop()
if Array(events.suffix(2)) != [.roomTransitionStarted, .roomLoaded] {
    fatalError("Log truncation recovery mismatch: \(events)")
}


// A same-inode truncate followed by rapid regrowth beyond the old offset must
// restart parsing from byte zero instead of silently skipping the new prefix.
let rapidDirectory = directory.appendingPathComponent("rapid-regrowth", isDirectory: true)
try fileManager.createDirectory(at: rapidDirectory, withIntermediateDirectories: true)
let rapidLog = rapidDirectory.appendingPathComponent("Hades.log")
try Data(String(repeating: "p", count: 1024).utf8).write(to: rapidLog)
var rapidEvents: [HadesRunLogEvent] = []
let rapidWatcher = HadesRunLogWatcher(directoryURL: rapidDirectory) { rapidEvents.append($0) }
rapidWatcher.start()
pump(0.3)
let rapidReplacement = "World::Begin()\nend of postLoadTask\n" + String(repeating: "r", count: 2048)
let rapidHandle = try FileHandle(forWritingTo: rapidLog)
try rapidHandle.truncate(atOffset: 0)
try rapidHandle.seekToEnd()
try rapidHandle.write(contentsOf: Data(rapidReplacement.utf8))
try rapidHandle.synchronize()
try rapidHandle.close()
let rapidDeadline = Date().addingTimeInterval(2)
while rapidEvents.count < 2 && Date() < rapidDeadline { pump(0.01) }
if rapidEvents != [.roomTransitionStarted, .roomLoaded] {
    fatalError("Same-inode rapid regrowth skipped the rewritten prefix: \(rapidEvents)")
}
rapidWatcher.stop()

// The same rewrite can happen while the watcher is waiting for the next target
// lifetime. Catch-up must validate the idle cursor before resuming at its offset.
let idleRewriteDirectory = directory.appendingPathComponent("idle-rapid-regrowth", isDirectory: true)
try fileManager.createDirectory(at: idleRewriteDirectory, withIntermediateDirectories: true)
let idleRewriteLog = idleRewriteDirectory.appendingPathComponent("Hades.log")
let idleOriginal = Data(repeating: 0x69, count: 4096)
try idleOriginal.write(to: idleRewriteLog)
var idleRewriteEvents: [HadesRunLogEvent] = []
let idleRewriteWatcher = HadesRunLogWatcher(directoryURL: idleRewriteDirectory) { idleRewriteEvents.append($0) }
idleRewriteWatcher.targetLifetimeChanged(running: false)
// Change only an unsampled region while preserving inode, file size, and all
// prefix/middle/suffix sample windows. A full checkpoint digest must catch it.
var idleReplacement = idleOriginal
let insertedEvents = Data("\nWorld::Begin()\nend of postLoadTask\n".utf8)
idleReplacement.replaceSubrange(1023..<(1023 + insertedEvents.count), with: insertedEvents)
let idleHandle = try FileHandle(forWritingTo: idleRewriteLog)
try idleHandle.truncate(atOffset: 0)
try idleHandle.seekToEnd()
try idleHandle.write(contentsOf: idleReplacement)
try idleHandle.synchronize()
try idleHandle.close()
idleRewriteWatcher.targetLifetimeChanged(running: true)
pump(0.3)
if idleRewriteEvents != [.roomTransitionStarted, .roomLoaded] {
    fatalError("Idle cursor accepted an unsampled same-inode rewrite: \(idleRewriteEvents)")
}
idleRewriteWatcher.stop()

// A process replacement can be observed as running -> running when the
// monitor misses the short absence interval. Compare the complete consumed
// prefix so an unsampled same-inode rewrite still triggers catch-up.
let replacementDirectory = directory.appendingPathComponent("replacement-without-gap", isDirectory: true)
try fileManager.createDirectory(at: replacementDirectory, withIntermediateDirectories: true)
let replacementLog = replacementDirectory.appendingPathComponent("Hades.log")
let replacementOriginal = Data(repeating: 0x6a, count: 4096)
try replacementOriginal.write(to: replacementLog)
var replacementEvents: [HadesRunLogEvent] = []
let replacementWatcher = HadesRunLogWatcher(directoryURL: replacementDirectory) { replacementEvents.append($0) }
replacementWatcher.targetLifetimeChanged(running: true)
var replacementBytes = replacementOriginal
replacementBytes.replaceSubrange(1023..<(1023 + insertedEvents.count), with: insertedEvents)
let replacementHandle = try FileHandle(forWritingTo: replacementLog)
try replacementHandle.truncate(atOffset: 0)
try replacementHandle.seekToEnd()
try replacementHandle.write(contentsOf: replacementBytes)
try replacementHandle.synchronize()
try replacementHandle.close()
replacementWatcher.targetLifetimeChanged(running: true)
pump(0.3)
if replacementEvents != [.roomTransitionStarted, .roomLoaded] {
    fatalError("Running-to-running process replacement missed a same-inode rewrite: \(replacementEvents)")
}
replacementWatcher.stop()

// Epoch cancellation across targetLifetimeChanged.
let raceDirectory = directory.appendingPathComponent("delivery-race", isDirectory: true)
try fileManager.createDirectory(at: raceDirectory, withIntermediateDirectories: true)
let raceLog = raceDirectory.appendingPathComponent("Hades.log")
try Data("prior lifetime\n".utf8).write(to: raceLog)
let queued = DispatchSemaphore(value: 0)
var raceEvents: [HadesRunLogEvent] = []
let raceWatcher = HadesRunLogWatcher(directoryURL: raceDirectory, deliver: { delivery in
    DispatchQueue.main.async(execute: delivery)
    queued.signal()
}) { raceEvents.append($0) }
raceWatcher.targetLifetimeChanged(running: true)
func raceAppend() throws {
    let handle = try FileHandle(forWritingTo: raceLog)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("World::Begin()\nend of postLoadTask\n".utf8))
    try handle.synchronize(); try handle.close()
}
try raceAppend()
if queued.wait(timeout: .now() + 2) != .success { fatalError("old log signal did not queue") }
raceWatcher.targetLifetimeChanged(running: true)
pump(0.1)
if !raceEvents.isEmpty { fatalError("old process log event crossed target lifetime") }
try raceAppend()
if queued.wait(timeout: .now() + 2) != .success { fatalError("replacement process did not queue") }
pump(0.1)
if raceEvents != [.roomTransitionStarted, .roomLoaded] { fatalError("replacement process log signal lost") }
raceWatcher.stop()

// An observed absence checkpoints the old log. Boot that completes before
// process discovery is read from that checkpoint when the new target appears.
let lateDirectory = directory.appendingPathComponent("late-discovery", isDirectory: true)
try fileManager.createDirectory(at: lateDirectory, withIntermediateDirectories: true)
let lateLog = lateDirectory.appendingPathComponent("Hades.log")
try Data("Done with boot load (previous process)\n".utf8).write(to: lateLog)
var lateEvents: [HadesRunLogEvent] = []
let lateWatcher = HadesRunLogWatcher(directoryURL: lateDirectory) { lateEvents.append($0) }
lateWatcher.targetLifetimeChanged(running: false)
let lateHandle = try FileHandle(forWritingTo: lateLog)
try lateHandle.seekToEnd()
try lateHandle.write(contentsOf: Data("Lua interface destroyed\nDone with boot load\n".utf8))
try lateHandle.close()
lateWatcher.targetLifetimeChanged(running: true)
pump(0.2)
if lateEvents != [.runtimeReset, .bootReady] {
    fatalError("Late target discovery lost current boot events or replayed a previous launch: \(lateEvents)")
}
lateWatcher.stop()

print("hades_run_log_watcher_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-hades-log-watcher-") as td:
    td_path = Path(td)
    main = td_path / "main.swift"
    binary = td_path / "watcher_test"
    main.write_text(textwrap.dedent(main_source), encoding="utf-8")
    compile_swift_test(games=("hades",), harness_sources=[main], output=binary, flags=(), swiftc=SWIFTC, cwd=ROOT)
    support = td_path / "fake-hades-support"
    proc = launch_fixture([str(binary), str(support)], cwd=ROOT, text=True, capture_output=True, journey="native.hades_run_log_watcher", budgets=JOURNEY_BUDGETS)
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    print(proc.stdout.strip())
