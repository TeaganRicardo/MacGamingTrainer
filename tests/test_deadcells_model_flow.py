import json
import os
import sys
import tempfile
from pathlib import Path

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[1]

if sys.platform != "darwin":
    raise SystemExit(0)

sys.path.insert(0, str(ROOT / "Backend"))
from games.deadcells.pak import workshop_pak  # noqa: E402


JOURNEY = r"""
let args = CommandLine.arguments
let home = URL(fileURLWithPath: args[3], isDirectory: true)
let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
    executableURL: URL(fileURLWithPath: args[2])
)))
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session,
    backendScriptURL: URL(fileURLWithPath: args[1]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("test.log")),
    targetMonitor: TrainerTargetProcessMonitor(snapshot: {
        TrainerTargetObservation(isRunning: false, launchGeneration: 0)
    })
)
let model = context.model
func wait(_ label: String, until predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    if !predicate() {
        let details = try? String(contentsOf: home.appendingPathComponent("test.log"), encoding: .utf8)
        fatalError(label + " " + (details ?? ""))
    }
}

wait("backend startup") { model.backendReady && model.sources.count == 1 && model.catalog != nil && !model.busy }
precondition(!model.connected)
model.launchLive()
wait("live launch without a fixture install") { model.liveError != nil && !model.busy }
precondition(!model.connected)
let workshopRule = model.catalog!.rules.first(where: { $0.id == "health" })!
precondition(workshopRule.parse("NaN") == nil)
model.changeWorkshop(workshopRule, value: .number(1))
precondition(model.workshopDraft.isEmpty)
model.changeWorkshop(workshopRule, value: .number(2))
model.export(to: home)
wait("Workshop export") { model.exportFolder != nil && !model.busy }
precondition(FileManager.default.fileExists(atPath: model.exportFolder!.appendingPathComponent("res.pak").path))

let source = model.sources[0]
model.open(source)
wait("open settings file") { model.workspace != nil && !model.busy }
let field = model.workspace!.rows.first(where: { $0.id == "assist.revealMap" })!
precondition(field.value == .boolean(false))
model.stage(field, value: .boolean(true))
wait("stage settings change") { model.workspace?.pendingCount == 1 && !model.busy }
let beforeApply = model.workspace!.baselineGeneration
model.apply()
wait("apply settings change") { model.workspace?.receipt != nil && !model.busy }
precondition(model.workspace?.baselineGeneration != beforeApply)
precondition(model.workspace?.rows.first(where: { $0.id == field.id })?.value == .boolean(true))

var stopped = false
context.beginTermination()
context.prepareForTermination { stopped = true }
wait("backend shutdown") { stopped && !session.isStarted }
print("deadcells_model_flow_ok")
"""


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-model-") as td:
        root = Path(td)
        source = root / "main.swift"
        source.write_text("import AppKit\nimport Foundation\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = root / "model-flow"
        compile_swift_test(games=("deadcells",), harness_sources=[source], output=binary, cwd=ROOT)

        home = root / "home"
        game = home / "Library/Application Support/Steam/steamapps/common/Dead Cells"
        save = game / "save/dc_options.json"
        save.parent.mkdir(parents=True)
        save.write_text('{"savedAssistMode":{"revealMap":false},"keyBindings":[17]}', encoding="utf-8")
        (game / "res.pak").write_bytes(
            workshop_pak(
                "data.cdb",
                json.dumps(
                    {
                        "sheets": [{"name": "hero", "lines": [{"id": "fixture", "props": {"heroLife": 100}}]}],
                    }
                ).encode(),
            )
        )
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
        result = launch_fixture(
            [str(binary), str(ROOT / "Backend/core/server.py"), sys.executable, str(home)],
            journey="deadcells.model_flow",
            budgets={"deadcells.model_flow": 45.0},
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            raise SystemExit(result.stdout + result.stderr)
        assert "deadcells_model_flow_ok" in result.stdout
        assert json.loads(save.read_bytes()) == {"savedAssistMode": {"revealMap": True}, "keyBindings": [17]}
    print("deadcells_model_flow_ok")


if __name__ == "__main__":
    main()
