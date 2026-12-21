"""Exercise the Swift Host and Worker without the Python adapter or runtime package."""

from pathlib import Path
import shutil
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from build_swift_worker import build_worker  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from package_app import package_app_resources  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture as compile_offline_host  # noqa: E402
from swift_fixture_layout import main_actor_entrypoint, portable_runtime_core_module  # noqa: E402


HOST = r"""
let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[2])
let input = try Data(contentsOf: root.appendingPathComponent("requests.json"))
let requests = try TrainerJSON.request(with: input) as! [[String: Any]]
let worker = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [],
                            maxStdoutBufferBytes: 4096)
var replies = [[String: Any]]()
var stopped = false
try worker.start(scriptURL: root.appendingPathComponent("module.json"), gameID: "deadcells",
    onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
    onStderr: { fputs($0, stderr) }, onTermination: { _ in stopped = true })
let deadline = Date().addingTimeInterval(20)
var document = [String: Any]()
for (index, input) in requests.enumerated() {
    var request = input
    let command = request["command"] as! String
    if ["save_editor_stage", "save_editor_apply", "save_editor_target"].contains(command) {
        var params = request["params"] as! [String: Any]
        params["workspaceId"] = document["workspaceId"]!
        params["baselineGeneration"] = document["baselineGeneration"]!
        request["params"] = params
    }
    worker.send(request) { error in precondition(error == nil) }
    while replies.count <= index && !stopped && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(replies.count == index + 1)
    if command == "save_editor_open" { document = replies[index]["result"] as? [String: Any] ?? [:] }
}
worker.stop()
while !stopped && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
precondition(stopped)
try JSONSerialization.data(withJSONObject: replies).write(to: root.appendingPathComponent("replies.json"))
"""


def build_offline_fixture(root):
    build_worker("deadcells", root / "worker", optimize=False)
    main = root / "main.swift"
    main.write_text("import Foundation\n" + main_actor_entrypoint(HOST))
    compile_offline_host("deadcells_worker_offline_contract", modules=[portable_runtime_core_module(ROOT)], harness_sources=[main], output=root / "host")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-contract-") as temporary:
        root = Path(temporary)
        module = ROOT / "Modules/deadcells"
        # Stage only declared app resources, not the fallback runtime package.
        package_app_resources(module / "module.json", module, root / "resources")
        isolated = root / "isolated"
        shutil.copytree(root / "resources/data", isolated / "data")
        shutil.copyfile(module / "module.json", isolated / "module.json")
        build_offline_fixture(root)
        for name in ("host", "worker"):
            shutil.copy2(root / name, isolated / name)
        driver = shutil.copy2(Path(__file__).with_name("fixtures") / "offline_contract.py", isolated)
        launch_fixture([sys.executable, "-I", "-S", driver, FixtureWorker(str(isolated / "worker"))],
                       journey="deadcells_swift_offline_contract", provisional=True, cwd=isolated, check=True)
