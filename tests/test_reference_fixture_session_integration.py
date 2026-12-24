# mgt-test: macos native.reference_fixture_session_integration reference_fixture_session_integration_ok

from macos_fixture_policy import launch_fixture, FixtureWorker, native_numeric_contract
from cheat_catalog_contract import catalog_rows_contract
from core_journey_budgets import JOURNEY_BUDGETS
from swift_fixture_layout import main_actor_entrypoint
from swiftpm_offline_fixture import build_offline_fixture
from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project, stage_project, swift_source
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


ROOT = Path(__file__).resolve().parents[1]

# Linux contracts discover every portable test automatically. This integration
# intentionally compiles SwiftUI/AppKit and runs a real Host backend process.
if sys.platform != "darwin":
    print("reference_fixture_session_integration_macos_only")
    raise SystemExit(0)

SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

harness = (ROOT / "tests/fixtures/reference_fixture/HostSessionDeclarations.swift").read_text(encoding="utf-8") + "\n"

journey = (ROOT / "tests/fixtures/reference_fixture/HostSessionJourney.swift").read_text(encoding="utf-8")

assert not (ROOT / "Backend/games/reference_fixture").exists()
assert not (ROOT / "Modules/reference_fixture").exists()

with tempfile.TemporaryDirectory(prefix="mgt-reference-fixture-session-") as td:
    temp = Path(td)
    project = temp / "project"
    module = create_swift_project(project)
    # Measure the two actual sibling slots without adding probes to the template.
    badge_path = project / "Sources/Core/UI/Primitives/TrainerBadge.swift"
    badge = badge_path.read_text()
    anchor = "    package var body: some View {\n        if siblingShortcuts"
    assert badge.count(anchor) == 1
    badge_path.write_text(badge.replace(anchor, '''    package var body: some View {
        measuredSlot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            FixtureBadgeProbe.widths[text ?? ""] = width
        }
    }

    @ViewBuilder private var measuredSlot: some View {
        if siblingShortcuts''') + '''
@MainActor enum FixtureBadgeProbe { static var widths: [String: CGFloat] = [:] }
''')
    adapter_path = module / "worker/ReferenceWorker.swift"
    adapter = adapter_path.read_text()
    signature = "    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {"
    assert adapter.count(signature) == 1
    probes = (ROOT / "tests/fixtures/reference_fixture/HostProbe.swift").read_text()
    adapter_path.write_text(adapter.replace(signature, probes + "\n" + signature.replace("func response", "private func fixtureResponse")))
    variant_path = module / "module.json"
    variant = json.loads(variant_path.read_text())
    variant["targetApplication"] = {"processName": "ReferenceTarget",
        "executablePathSuffix": "Expected/ReferenceTarget"}
    variant_path.write_text(json.dumps(variant))
    resources = temp / "Reference.app/Contents/Resources"
    assert not stage_project(project, resources).exists()
    packaged_manifest = resources / "Modules" / MODULE_ID / "module.json"
    worker = temp / "SwiftWorker"
    # This worker uses the patched Host probe, not the shipped adapter.
    # Keep the shipping-style optimized build in the separate Worker gate.
    build_reference_worker(project, worker)

    # Catch even a transient stale write before a refresh restores the state.
    # Observation invalidates before the write and can coalesce multiple writes.
    model_path = swift_source(module, "class ReferenceFixtureModel:")
    model_source = model_path.read_text()
    connected = "    private(set) var connected = false"
    assert model_source.count(connected) == 1
    typed = "        if reply.isForCurrentTarget { applyBackendObservation(payload) }"
    assert model_source.count(typed) == 1
    model_source = model_source.replace(typed, (
        "        testDecodedManagementDidApply?(reply.command, reply.isForCurrentTarget)\n" + typed))
    model_path.write_text(model_source.replace(connected, '''    @ObservationIgnored var testDecodedManagementDidApply: ((String, Bool) -> Void)?
    @ObservationIgnored var testConnectionDidSet: ((Bool) -> Void)?
    private(set) var connected = false {
        didSet { testConnectionDidSet?(connected) }
    }'''))
    for language in ("zh-CN", "en"):
        shutil.copytree(
            ROOT / f"Resources/Localization/{language}.lproj",
            project / f"{language}.lproj",
        )

    main_swift = project / "main.swift"
    contract = catalog_rows_contract([
        ["sampleFeature", "toggle", "set_enabled", "value", "toggleFeature"],
        ["gold", "value", "set_gold", "value", ""],
        ["sampleScale", "value", "set_sample_scale", "value", ""],
        ["sampleChance", "value", "set_sample_chance", "value", ""],
    ], "ReferenceFixture", "referenceFixture", ["disableAll"])
    main_swift.write_text(harness + contract + main_actor_entrypoint(journey), encoding="utf-8")
    binary = project / "reference_fixture_session_test"

    build_offline_fixture(
        "reference_fixture_session_integration",
        games=("reference_fixture",),
        checkout=project,
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main_swift],
        output=binary,
        swiftc=SWIFTC,
        cwd=project,
    )

    home = temp / "home"
    home.mkdir()
    (home / "mgt-exiting-backend.py").write_text(r'''
import json, pathlib, sys
record = pathlib.Path(__file__ + ".command")
if not record.exists():
    greet = json.loads(sys.stdin.readline())
    assert greet["command"] == "hello"
    print(json.dumps({"type":"result", "id":greet["id"], "gameID":"reference_fixture",
        "protocolVersion":6, "moduleProtocolVersion":1, "ok":True,
        "result":{"backendVersion":"fixture", "hostProtocolVersion":6,
                  "game":{"id":"reference_fixture"}}}), flush=True)
    record.write_text(json.loads(sys.stdin.readline())["command"])
sys.exit(3)
''', encoding="utf-8")
    env = os.environ.copy()
    env["HOME"] = str(home)
    env["PYTHONDONTWRITEBYTECODE"] = "1"

    native_source = temp / "target.c"
    native_source.write_text("#include <unistd.h>\nint main(void) { for (;;) sleep(1); }\n")
    target = temp / "Expected/ReferenceTarget"
    unrelated = temp / "Unrelated/ReferenceTarget"
    for executable in (target, unrelated):
        executable.parent.mkdir()
        subprocess.run(["clang", str(native_source), "-o", str(executable)], check=True)
    with subprocess.Popen([str(target)]) as target_process, subprocess.Popen([str(unrelated)]) as unrelated_process:
        try:
            proc = launch_fixture(
                [str(binary), str(packaged_manifest), FixtureWorker(str(worker)), str(target_process.pid), "session", FixtureWorker(PYTHON)],
                cwd=project, env=env, text=True, capture_output=True,
                journey="native.reference_fixture_session_integration", budgets=JOURNEY_BUDGETS,
                native_completion=NATIVE_NUMERIC_COVERAGE[1],
            )
            target_process.terminate()
            target_process.wait(timeout=5)
            launch_fixture([str(binary), str(packaged_manifest), FixtureWorker(str(worker)), "absent", "identity-only", FixtureWorker(PYTHON)],
                           cwd=project, env=env, check=True, journey="reference_fixture.suffix_identity", budgets=JOURNEY_BUDGETS)
        finally:
            for process in (target_process, unrelated_process):
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=5)
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    assert "reference_fixture_session_integration_ok" in proc.stdout

    log_path = home / "Library/Application Support/MacGamingTrainer/reference_fixture/trainer.log"
    assert not log_path.exists(), (
        "generic Backend process must not own a persistent trainer.log; "
        "the Host module owns persistence and retention"
    )

assert not (ROOT / "Backend/games/reference_fixture").exists()
assert not (ROOT / "Modules/reference_fixture").exists()

print("reference_fixture_session_integration_test_ok")
