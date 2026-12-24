# mgt-test: macos hades.workbench_availability hades_native_numeric_coverage_ok
"""Hades I discovery, ownership affordances and navigation-only search.

Pass --compare-edit-timing to benchmark the three historical presentation
variants instead of running the functional workbench cases. This comparison
prints timings; it does not gate AppKit behavior or test a latency threshold.
"""


import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from manifest_contract import HOST_PROTOCOL_VERSION
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from swiftpm_offline_fixture import build_offline_fixture

from hades_journey_budgets import JOURNEY_BUDGETS

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


arguments = sys.argv[1:]
if arguments not in ([], ["--compare-edit-timing"]):
    raise SystemExit(f"Usage: {Path(__file__).name} [--compare-edit-timing]")
compare_edit_timing = bool(arguments)

MODULE_VERSION = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]

WORKER = r'''
import json, pathlib, sys, time
log = pathlib.Path(__file__).with_suffix(".commands.jsonl")
for raw in sys.stdin:
    req = json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": HOST_VERSION,
                          "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": HOST_VERSION,
                                     "game": {"id": "hades"}}}), flush=True)
        continue
    with log.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    command = req["command"]
    hold = log.with_suffix(".hold_" + command)
    held = hold.exists()
    if held:
        hold.unlink()
        release = log.with_suffix(".release_" + command)
        deadline = time.monotonic() + 20
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(.001 if log.parent.name.startswith("timing-") else .01)
        assert release.exists(), "fixture never released " + command
        release.unlink()
        if log.parent.name.startswith("timing-"):
            time.sleep(.020)  # Identical simulated ACK delay for every variant.
    result = {
        "type": "result", "id": req["id"], "protocolVersion": HOST_VERSION,
        "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades", "ok": True, "result": {},
    }
    snapshot = log.with_suffix(".snapshot")
    held_edit = held and command in ("set_feature", "set_boon_rarity")
    if (command == "status" or held_edit) and snapshot.exists():
        result["result"] = json.loads(snapshot.read_text(encoding="utf-8"))
    elif command == "set_boon_rarity" and not held:
        params = req["params"]
        result["result"] = {
            "connected": False, "heroReady": False,
            "boonRarityTarget": params["target"], "boonForceLegendary": params["forceLegendary"],
        }
    elif held_edit:
        result.pop("result")
        result.update(ok=False, error={"code": "fixture_refused_toggle", "presentation": "hades.error.invalidValue"})
    print(json.dumps(result), flush=True)
'''


OBSERVATION_VIEWS = {
    "HadesView": "HadesView.swift",
    "HadesValuesSection": "Views/HadesValuesSection.swift",
    "HadesCommonControlsSection": "Views/HadesCommonControlsSection.swift",
    "HadesBoonsSection": "Views/HadesBoonsSection.swift",
    "HadesResourcesSection": "Views/HadesResourcesSection.swift",
    "HadesRoomsPanel": "Views/HadesRoomsPanel.swift",
    "HadesManagementSection": "Views/HadesManagementSection.swift",
}


def instrument_observation(root):
    marker = "    var body: some View {\n"
    patched = {}
    for name, relative in OBSERVATION_VIEWS.items():
        path = ROOT / "Modules/hades/frontend" / relative
        text = path.read_text(encoding="utf-8")
        section = text.index(f"struct {name}: View {{")
        body = text.index(marker, section) + len(marker)
        patched[path] = root / path.name
        observed = text[:body] + f'        let _ = HadesSectionProbe.record("{name}")\n' + text[body:]
        if name == "HadesBoonsSection":
            enabled = "enabled: reason == nil,"
            assert observed.count(enabled) == 1
            observed = observed.replace(enabled, "enabled: HadesSectionProbe.sell(reason == nil),")
        if name == "HadesCommonControlsSection":
            # Common's lazy ForEach evaluates the row without necessarily
            # re-evaluating the enclosing section body.
            feature_state = "        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)"
            assert observed.count(feature_state) == 1
            observed = observed.replace(
                feature_state,
                '        if feature == .invincibility { HadesSectionProbe.record("HadesCommonInvincibilityRow"); HadesSectionProbe.switchStates.append(model.settings.isEnabled(feature) && model.canEditIntent) }\n'
                '        return model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)',
            )
        patched[path].write_text(observed, encoding="utf-8")
    probe = root / "HadesSectionProbe.swift"
    probe.write_text((Path(__file__).parent / "fixtures/HadesSectionProbe.swift").read_text(encoding="utf-8"), encoding="utf-8")
    sidebar = ROOT / "Sources/Core/Host/TrainerHost.swift"
    text = sidebar.read_text(encoding="utf-8")
    start = text.index("struct TrainerHostSidebarSections")
    body = text.index(marker, start) + len(marker)
    text = text[:body] + "        let _ = HadesSidebarProbe.recordSections()\n" + text[body:]
    body = text.index(marker, text.index("struct TrainerHostView<")) + len(marker)
    text = text[:body] + "        let _ = HadesSidebarProbe.recordPage()\n" + text[body:]
    call = "        TrainerSidebarCard(\n"
    assert text.count(call) == 1
    patched[sidebar] = root / sidebar.name
    patched[sidebar].write_text(text.replace(
        call, "        let _ = HadesSidebarProbe.recordBusy(pause?.active == true)\n" + call
    ), encoding="utf-8")
    # Exercise the system preference path without changing the runner's settings.
    buttons = ROOT / "Sources/Core/UI/Components/TrainerListControls.swift"
    patched[buttons] = root / buttons.name
    sidebar_card = ROOT / "Sources/Core/UI/TrainerSidebar.swift"
    patched[sidebar_card] = root / sidebar_card.name
    for path in (sidebar_card, buttons):
        content = path.read_text(encoding="utf-8")
        if path == buttons:
            # One mounted workbench, same eligibility projection. Compare
            # native disable, a separate text-only AX button, and the leaf.
            start = content.index(marker, content.index("struct TrainerActionButton<")) + len(marker)
            end = content.index("\n    }\n}", start)
            content = content[:start] + """        let admitted = enabled && pause?.active != true
        let mode = HadesSidebarProbe.buttonStyle(title, admitted: admitted, scoped: pause != nil)
        if mode == "plain" {
            Button(role: role, action: action, label: label).disabled(!admitted)
        } else if mode == "mirror" {
            Button(role: role, action: perform, label: label)
                .disabled(!enabled)
                .allowsHitTesting(admitted)
                .accessibilityRepresentation {
                    Button(role: role, action: perform) { Text(verbatim: title) }
                        .buttonStyle(.plain).disabled(!admitted)
                }
        } else {
""" + content[start:end] + '\n        }' + content[end:]
        setting = r"@Environment(\.accessibilityReduceMotion) private var reduceMotion"
        assert setting in content
        patched[path].write_text(content.replace(
            setting, setting.replace("var reduceMotion", "var systemReduceMotion")
            + '\n    private var reduceMotion: Bool { CommandLine.arguments.last?.hasPrefix("reduced-") == true || systemReduceMotion }'
        ), encoding="utf-8")
    sidebar_probe = root / "HadesSidebarProbe.swift"
    sidebar_probe.write_text((Path(__file__).parent / "fixtures/HadesSidebarProbe.swift").read_text(encoding="utf-8"), encoding="utf-8")
    return patched, {"Hades": [probe], "TrainerCore": [sidebar_probe]}


with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-") as directory:
    root = Path(directory)
    source = root / "main.swift"
    shutil.copyfile(Path(__file__).parent / "fixtures/HadesWorkbenchAvailability.swift", source)
    for language in ("en", "zh-CN"):
        destination = root / f"{language}.lproj"
        destination.mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj" / "Host.strings", destination / "Host.strings")
    binary = root / "fixture"
    patched, instrumentation = instrument_observation(root)
    build_offline_fixture("hades_workbench_availability", games=("hades",), patched=patched,
                          instrumentation=instrumentation, harness_sources=[
        ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
        ROOT / "tests/fixtures/swift/SettingEditPaint.swift",
        source,
    ], output=binary, cwd=ROOT)
    failures = []
    # Native paints in either connection state can take substantially longer
    # on CI. Keep each held edit through its reply in the same window, but
    # give each connection state its own watchdog, even with Reduce Motion.
    cases = (
        ("timing-invincibility", "timing-damageMultiplier", "timing-gameSpeed")
        if compare_edit_timing else
        ("owner", "nonowner", "observation-offline", "observation-toggle",
         "observation-rarity", "observation-values", "reduced-offline", "reduced-toggle",
         "reduced-rarity", "reduced-values")
    )
    for case in cases:
        folder = root / case
        folder.mkdir()
        worker = folder / "worker.py"
        worker.write_text(WORKER.replace("HOST_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(MODULE_VERSION)),
                          encoding="utf-8")
        home = folder / "home"
        home.mkdir()
        tmp = folder / "tmp"
        tmp.mkdir()
        result = launch_fixture(
            [str(binary), str(worker), FixtureWorker(sys.executable), case],
            journey="hades.workbench_availability", budgets=JOURNEY_BUDGETS,
            native_completion=NATIVE_NUMERIC_COVERAGE[1],
            phase_file=folder / "native-phase.txt",
            diagnostics=(folder / "worker.commands.jsonl", folder / "worker.log",
                         folder / "observation.commands.jsonl", folder / "observation.log"),
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp)},
        )
        print(case, result.stdout, result.stderr, sep="\n")
        if result.returncode or "hades_workbench_availability_ok" not in result.stdout.splitlines():
            failures.append(case)
    if failures:
        raise SystemExit("Failed cases: " + ", ".join(failures))
