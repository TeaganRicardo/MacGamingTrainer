"""Replay the shipping Hades catalog through a real isolated Swift worker, including file framing."""

import json
import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests")]
from build_swift_worker import build_worker
from core.adapter import GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades.adapter import HadesAdapter
from module_support import load_manifest
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module
from hades_journey_budgets import JOURNEY_BUDGETS
from unittest.mock import patch


def queries():
    yield {}
    yield {"language": "en"}
    for kind in ("boon", "hammer", "chaos", "curse", "temporary", "special", "keepsake", "companion"):
        yield {"kind": kind}
    for query in ("  ZEUS\tLightning Strike", "普特洛克勒斯 patroclus", "AmmoBoltTrait", "not-in-the-catalog"):
        yield {"query": query}
    for key in ("kind", "language", "query"):
        yield {key: None}


with tempfile.TemporaryDirectory(prefix="mgt-hades-worker-") as temporary:
    root = Path(temporary)
    binary = root / "worker"
    build_worker("hades", binary, optimize=False)
    manifest = load_manifest("hades").runtime
    context = GameAdapterContext.from_manifest(manifest, home=root)
    router = JsonlRequestRouter(HadesAdapter(context, runtime=object(), locate_process=lambda: None),
                                save_data_root=root / "save", target_running_probe=lambda: False)
    requests = [{"id": "hi", "command": "hello", "params": {}}]
    requests += [{"id": str(i), "command": "catalog", "params": query} for i, query in enumerate(queries())]
    requests.append(requests[1])  # A replay gets a distinct consumable frame.
    requests.append({"id": "0", "command": "catalog", "params": {"language": "en"}})
    source = root / "main.swift"
    source.write_text("import Foundation\n" + main_actor_entrypoint(r"""
    let args = CommandLine.arguments
    let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [[String: Any]]
    let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
    var replies = [[String: Any]]()
    var exited = false
    try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades",
                      onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
                      onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
    for request in requests {
        process.send(request) { error in precondition(error == nil) }
    }
    let deadline = Date().addingTimeInterval(15)
    while replies.count < requests.count && !exited && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(replies.count == requests.count, "Missing worker reply")
    process.stop()
    while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(exited)
    try JSONSerialization.data(withJSONObject: replies).write(to: URL(fileURLWithPath: args[4]))
    """))
    host = root / "host"
    compile_swift_test(modules=[portable_runtime_core_module(ROOT)], harness_sources=[source], output=host, cwd=ROOT)
    (root / "requests").write_text(json.dumps(requests))
    launch_fixture(
        [str(host), FixtureWorker(str(binary)), str(manifest.source_path), str(root / "requests"), str(root / "replies")],
        check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
        env=dict(os.environ, HOME=temporary, CFFIXED_USER_HOME=temporary),
    )
    replies = json.loads((root / "replies").read_text())
    for request, actual in zip(requests, replies, strict=True):
        with patch("logging.exception"):  # Invalid queries intentionally exercise typed errors.
            expected = router.handle(request)
        if expected["ok"]:
            assert actual == expected, request
        else:
            assert not actual["ok"] and actual["error"] == expected["error"], (request, actual["error"])
    print(f"Hades Swift worker: {len(requests)} catalog/hello/receipt comparisons match")
