MGT_PLATFORM = "macos"
"""The reference template redraws only the section whose state changed (#1112).

The template's model is `@Observable` and its page is one view per workbench
section. This counts how often each section's view code runs while the Host
page is mounted, then changes one piece of state at a time.
"""

from macos_fixture_policy import launch_fixture
from core_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test, main_actor_entrypoint
import os
from reference_module_project import create_project, swift_source
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PAGE = "ReferenceFixtureContent"
VALUES = "ReferenceFixtureValuesSection"
COMMON = "ReferenceFixtureCommonControlsSection"
MANAGEMENT = "ReferenceFixtureManagementSection"
# Core's group list resolves the module's catalog each time it redraws.
GROUPS = "management groups"
CATALOG = "    static func makeManagementCatalog(\n"
CATALOG_BODY = ") -> TrainerManagementCatalog? {\n"
BODY = "    var body: some View {\n"
# SwiftUI may build ForEach rows without running the section's own body, so
# the Common Controls rows count as that section too.
COMMON_ROWS = "                ForEach(toggles) { cheat in\n"


def instrument(module: Path) -> None:
    for name in (PAGE, VALUES, COMMON, MANAGEMENT):
        declaration = f"struct {name}: View {{\n"
        path = swift_source(module, declaration)
        source = path.read_text()
        start = source.index(declaration)
        body = source.index(BODY, start) + len(BODY)
        assert "struct " not in source[start + 7:body], f"{name} has no body of its own"
        source = source[:body] + f'        let _ = SectionProbe.record("{name}")\n' + source[body:]
        if name == COMMON:
            assert source.count(COMMON_ROWS) == 1, "Common Controls rows moved"
            source = source.replace(COMMON_ROWS, COMMON_ROWS + f'                let _ = SectionProbe.record("{COMMON}")\n')
        path.write_text(source)
    path = swift_source(module, CATALOG)
    source = path.read_text()
    body = source.index(CATALOG_BODY, source.index(CATALOG)) + len(CATALOG_BODY)
    path.write_text(source[:body] + f'        let _ = SectionProbe.record("{GROUPS}")\n' + source[body:])


PROBE = """
@MainActor enum SectionProbe {
    static var counts: [String: Int] = [:]
    static func record(_ view: String) { counts[view, default: 0] += 1 }
}
"""

JOURNEY = f"""
func fail(_ message: String) -> Never {{
    fputs("FAIL: \\(message)\\n", stderr)
    exit(1)
}}

func pump(_ seconds: TimeInterval) {{
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {{ RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }}
}}

/// Wait until no section has run for a while, so one change's work is complete.
func settle(_ label: String) {{
    var last = SectionProbe.counts
    var quietSince = Date()
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {{
        pump(0.05)
        if SectionProbe.counts != last {{
            last = SectionProbe.counts
            quietSince = Date()
        }} else if Date().timeIntervalSince(quietSince) >= 0.4 {{
            return
        }}
    }}
    fail("\\(label): the page kept redrawing \\(SectionProbe.counts)")
}}

NSApplication.shared.setActivationPolicy(.accessory)
guard let home = ProcessInfo.processInfo.environment["HOME"] else {{ fail("HOME is not set") }}
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
// The backend never starts, so the session publishes its failure once and
// then stays quiet; only this test's changes reach the page afterwards.
let context = TrainerGameContext<ReferenceFixtureGameModule>(
    session: TrainerBackendSession(),
    backendScriptURL: URL(fileURLWithPath: "/definitely/missing/mgt-backend.py"),
    logSink: TrainerLogSink(url: URL(fileURLWithPath: home).appendingPathComponent("trainer.log")),
    localization: localization,
    makeModel: {{ ReferenceFixtureModel(services: $0, defaults: InMemoryDefaults()) }}
)
let model = context.model
var hostPublishes = 0
let hostSubscription = context.objectWillChange.sink {{ _ in hostPublishes += 1 }}
let page = AnyTrainerGameContext(context)
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 760),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.contentView = NSHostingView(rootView: page.content.trainerTheme(.standard).environmentObject(localization))
window.orderBack(nil)
settle("first render")
for name in ["{PAGE}", "{VALUES}", "{COMMON}", "{MANAGEMENT}", "{GROUPS}"] where SectionProbe.counts[name, default: 0] == 0 {{
    fail("\\(name) never rendered: \\(SectionProbe.counts)")
}}

/// Apply one change and report which views ran for it.
func redraws(_ label: String, _ change: () -> Void) -> [String: Int] {{
    SectionProbe.counts = [:]
    hostPublishes = 0
    change()
    settle(label)
    print("\\(label): \\(SectionProbe.counts) host publishes=\\(hostPublishes)")
    return SectionProbe.counts
}}

func expect(_ label: String, _ counts: [String: Int], redrawn: String, unchanged: [String]) {{
    if counts[redrawn, default: 0] == 0 {{ fail("\\(label) did not redraw \\(redrawn): \\(counts)") }}
    for name in unchanged where counts[name, default: 0] != 0 {{
        fail("\\(label) redrew \\(name), which does not show it: \\(counts)")
    }}
}}

// Section state reaches only the section that shows it, and never the Host.
let toggled = redraws("feature enabled") {{ model.applyBackendPayload(["enabled": true]) }}
expect("feature enabled", toggled, redrawn: "{COMMON}", unchanged: ["{PAGE}", "{VALUES}", "{MANAGEMENT}", "{GROUPS}"])
if hostPublishes != 0 {{ fail("the Host observed page-only state: \\(hostPublishes) publishes") }}

let listed = redraws("profiles listed") {{
    model.applyBackendPayload(["profiles": [["id": "one", "name": "One", "updatedAt": "2026-12-04T00:00:00Z"]]])
}}
expect("profiles listed", listed, redrawn: "{VALUES}", unchanged: ["{PAGE}", "{COMMON}", "{MANAGEMENT}", "{GROUPS}"])
if hostPublishes != 0 {{ fail("the Host observed page-only state: \\(hostPublishes) publishes") }}

// Host state still reaches the Host, and still leaves sections that do not
// show it alone.
let connected = redraws("connected") {{ model.applyBackendPayload(["connected": true]) }}
if hostPublishes == 0 {{ fail("the Host missed a change to connected") }}
expect("connected", connected, redrawn: "{COMMON}", unchanged: ["{PAGE}"])

let gold = redraws("gold observed") {{ model.applyBackendPayload(["gold": 10]) }}
expect("gold observed", gold, redrawn: "{VALUES}", unchanged: ["{PAGE}", "{MANAGEMENT}", "{GROUPS}"])
expect("gold observed", gold, redrawn: "{COMMON}", unchanged: ["{PAGE}", "{MANAGEMENT}", "{GROUPS}"])
if hostPublishes != 0 {{ fail("the Host observed the gold balance") }}

// A Host-only change redraws the Host's management groups and nothing the
// module page owns, including the section around those groups.
let hostOnly = redraws("host change") {{ context.objectWillChange.send() }}
expect("host change", hostOnly, redrawn: "{GROUPS}", unchanged: ["{PAGE}", "{VALUES}", "{COMMON}", "{MANAGEMENT}"])

window.contentView = nil
window.close()

// Reconciliation can synchronously call code that changes another tracked
// value. The one-shot observation must already be rearmed when it does.
var reconciledConnections: [Bool] = []
let reentrantSubscription = context.objectWillChange.sink {{ _ in
    reconciledConnections.append(model.connected)
    if reconciledConnections.count == 1 {{
        model.applyBackendPayload(["connected": true])
    }}
}}
model.applyBackendPayload(["connected": false])
pump(0.4)
reentrantSubscription.cancel()
if reconciledConnections != [false, true] {{
    fail("the Host missed a change during reconciliation: \\(reconciledConnections)")
}}
_ = hostSubscription
print("reference_module_section_observation_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-section-observation-") as td:
    temp = Path(td)
    project = temp / "project"
    instrument(create_project(project))
    probe = temp / "SectionProbe.swift"
    probe.write_text(PROBE, encoding="utf-8")
    main = temp / "main.swift"
    main.write_text("import AppKit\nimport Combine\nimport SwiftUI\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
    binary = temp / "section_observation"
    compile_swift_test(
        games=("reference_fixture",),
        checkout=project,
        instrumentation={"ReferenceFixture": [probe]},
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main],
        output=binary,
        cwd=project,
    )
    home = temp / "home"
    home.mkdir()
    result = launch_fixture([str(binary)], journey="native.reference_module_section_observation",
                            budgets=JOURNEY_BUDGETS, provisional=True, cwd=project,
                            env={**os.environ, "HOME": str(home)}, text=True, capture_output=True)
    print(result.stdout)
    if result.returncode != 0:
        print(result.stderr)
        raise SystemExit(result.returncode)
    assert "reference_module_section_observation_ok" in result.stdout

print("reference_module_section_observation_test_ok")
