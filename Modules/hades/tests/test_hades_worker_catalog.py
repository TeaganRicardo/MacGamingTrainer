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
from games.hades.recovery import HadesRecoveryJournal
from games.hades.schema import default_preferences, PREFERENCE_SCHEMA_VERSION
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
    requests = [{"id": "hi", "command": "hello", "params": {}}]
    requests += [{"id": str(i), "command": "catalog", "params": query} for i, query in enumerate(queries())]
    requests.append(requests[1])  # A replay gets a distinct consumable frame.
    requests.append({"id": "0", "command": "catalog", "params": {"language": "en"}})
    requests.append({"id": "profiles", "command": "list_profiles", "params": {}})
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
    def run(index, batch, preferences=None, journal=None):
        home = root / str(index)
        context = GameAdapterContext.from_manifest(manifest, home=home)
        context.data_dir.mkdir(parents=True)
        marker = context.data_dir / "runtime-request.json"
        if journal is not None:
            marker.write_text(json.dumps(journal))
        if preferences is not None:
            (context.data_dir / "preferences.json").write_text(json.dumps(preferences))
        adapter = HadesAdapter(context, runtime=object(), locate_process=lambda: None,
                               recovery=HadesRecoveryJournal(marker))
        router = JsonlRequestRouter(adapter, save_data_root=home / "save", target_running_probe=lambda: False)
        if preferences:
            adapter.profiles.root.mkdir()
            for name, fields in records.items():
                document = {"gameID": "hades", "name": name, "updatedAt": "2026-12-12", **fields}
                adapter.profiles.path(name).write_text(json.dumps(document))
        def snapshot():
            return {p: p.read_bytes() for p in context.data_dir.rglob("*.json")}
        before = snapshot()
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        launch_fixture(
            [str(host), FixtureWorker(str(binary)), str(manifest.source_path), str(inputs), str(output)],
            check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
        )
        assert snapshot() == before
        replies = json.loads(output.read_text())
        for request, actual in zip(batch, replies, strict=True):
            with patch("logging.exception"):
                expected = router.handle(request)
            assert actual == expected, (index, request, actual, expected)

    run(0, requests)
    current = default_preferences()
    current.update(healthLock={"current": 8, "max": 10}, rerollsLock=0, resourceLocks={"Gems": 4},
                   gameSpeed=1.25, boonForceLegendary=True, fishingChance=0, chaosGateChance=12.5)
    legacy = dict(invincibility=True, moneyNoDecrease=True, rerollsNoDecrease=False, fullGodGauge=False,
                  damageMultiplier=2, moveSpeedMultiplier=3, attackSpeedMultiplier=4, dashBonus=5)
    records = {
        "Current": {"schemaVersion": PREFERENCE_SCHEMA_VERSION, "features": current, "shortcuts": {"_layoutVersion": 1}},
        "旧版": {"schemaVersion": 1, "features": legacy},
        "Future": {"schemaVersion": PREFERENCE_SCHEMA_VERSION + 1},
        "Invalid": {"schemaVersion": PREFERENCE_SCHEMA_VERSION, "features": dict(current, gameSpeed=True)},
    }
    unknown = {"pid": 77, "identity": "synthetic", "method": "set_feature"}
    confirmed = dict(unknown, schemaVersion=2, outcome="confirmed", receipt={"requestId": "a", "value": None})
    read = [requests[-1], {"id": "bad", "command": "catalog", "params": {"query": None}}]
    run(1, read, records["Current"], confirmed)
    run(2, read, records["旧版"], unknown)
    run(3, read, records["Invalid"], {"schemaVersion": 99})
    run(4, read, records["Future"])
    print(f"Hades Swift worker: {len(requests)} catalog/hello/receipt comparisons and four offline profiles match")
