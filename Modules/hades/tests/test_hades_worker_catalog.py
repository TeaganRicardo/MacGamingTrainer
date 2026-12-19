"""Replay the shipping Hades catalog through a real isolated Swift worker, including file framing."""

from datetime import datetime
import json
import os
import platform
import plistlib
import shutil
import subprocess
from pathlib import Path
import sys
import tempfile
from time import perf_counter
from types import SimpleNamespace

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from build_swift_worker import build_worker
from core.adapter import GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.protocol import JsonlRequestRouter
from games.hades.adapter import HadesAdapter
from games.hades.client import HadesRuntimeClient
from games.hades import config
from games.hades.recovery import HadesRecoveryJournal
from games.hades.schema import default_preferences, ONE_SHOT_COMMANDS, PREFERENCE_SCHEMA_VERSION
from module_support import load_manifest
from package_app import stage_runtime
from product_support import load_selection
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module
from hades_catalog_contract import HadesCatalogContract, SEARCH_IDS
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_profiles import check_profile_worker
from hades_worker_legacy_settings_backup import check_legacy_settings_backup
from hades_worker_recovery import check_recovery_worker
from hades_worker_session import check_worker_session
from unittest.mock import patch


def foundation_path(path):
    """Spell a path as the Swift worker's URL.resolvingSymlinksInPath() does.

    Foundation resolves links and then drops a leading /private when the rest
    names the same file, so /private/var/x and /var/x both read /var/x. Python
    keeps whichever spelling TMPDIR used, so the same directory can have two
    spellings in fixture paths.
    """
    resolved = os.path.realpath(path)
    short = resolved.removeprefix("/private")
    return short if short != resolved and os.path.realpath(short) == resolved else resolved


def queries():
    yield {}
    yield {"language": "en"}
    for kind in ("boon", "hammer", "chaos", "curse", "temporary", "special", "keepsake", "companion"):
        yield {"kind": kind}
    for query in SEARCH_IDS:
        yield {"query": query, **({"language": "en"} if query == "宙斯 闪电攻击" else {})}
    for key in ("kind", "language", "query"):
        yield {key: None}


with tempfile.TemporaryDirectory(prefix="mgt-hades-worker-") as temporary:
    root = Path(temporary)
    binary = root / "worker"
    started = perf_counter()
    build_worker("hades", binary, optimize=False)
    print(f"mgt_hades_catalog_compile build=shipping-worker wall_seconds={perf_counter() - started:.3f}", flush=True)
    manifest = load_manifest("hades").runtime
    oracle_manifest = GameModuleManifest.load(manifest.source_path, layout="source")
    catalog_contract = HadesCatalogContract(manifest.source_path.parent / "data")
    requests = [{"id": "hi", "command": "hello", "params": {}}]
    requests += [{"id": str(i), "command": "catalog", "params": query} for i, query in enumerate(queries())]
    requests.append(requests[1])  # A replay gets a distinct consumable frame.
    requests.append({"id": "0", "command": "catalog", "params": {"language": "en"}})
    requests.append({"id": "profiles", "command": "list_profiles", "params": {}})
    source = root / "main.swift"
    source.write_text("import Foundation\n" + main_actor_entrypoint(r"""
    let args = CommandLine.arguments
    if args.count == 1 {
        // An inert copy holds one synthetic lifetime across worker restarts.
        _ = FileHandle.standardInput.readDataToEndOfFile()
        return
    }
    let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [[String: Any]]
    let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
    var replies = [[String: Any]]()
    var exited = false
    try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades",
                      onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
                      onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
    let deadline = Date().addingTimeInterval(15)
    for (index, original) in requests.enumerated() {
        var request = original
        let step = request["id"] as? String
        if step == "refresh-diagnose" || step == "changed-receipt" {
            while replies.count < index && !exited && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(replies.count == index)
            if step == "changed-receipt" {
                // Publish a new synthetic request between two replies in this worker.
                let path = URL(fileURLWithPath: args[5])
                try Data(contentsOf: path.appendingPathExtension("next")).write(to: path, options: .atomic)
            } else {
                let contents = URL(fileURLWithPath: args[0]).deletingLastPathComponent().deletingLastPathComponent()
                try Data("changed-build".utf8).write(to: contents.appendingPathComponent("Resources/Content/buildinfo.txt"))
            }
        }
        // Resolve fixture references only in the Host. The worker sees the real
        // identity returned by Open or Apply for the specific document.
        if var params = request["params"] as? [String: Any] {
            for field in ["workspaceId", "baselineGeneration", "parentId", "entryId", "confirmationId"] {
                guard let raw = params[field] as? String, raw.hasPrefix("$") || raw.hasPrefix("p:$") else { continue }
                let marker = raw.hasPrefix("$") ? raw : String(raw.split(separator: ":")[1])
                let label = String(marker.dropFirst())
                func receipt() -> [String: Any]? {
                    replies.first { $0["id"] as? String == label }?["result"] as? [String: Any]
                }
                while receipt() == nil && !exited && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.005))
                }
                let key = field == "parentId" || field == "entryId" ? "baselineGeneration" : field
                guard let value = receipt()?[key] as? String else { fatalError("Missing receipt: \(label)") }
                params[field] = raw.replacingOccurrences(of: marker, with: value)
            }
            request["params"] = params
        }
        process.send(request) { error in precondition(error == nil) }
    }
    while replies.count < requests.count && !exited && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(replies.count == requests.count, "Missing worker reply")
    process.stop()
    while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(exited)
    let result: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "replies": replies]
    try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: args[4]))
    """))
    host = root / "host"
    started = perf_counter()
    compile_swift_test(modules=[portable_runtime_core_module(ROOT)], harness_sources=[source], output=host, cwd=ROOT)
    print(f"mgt_hades_catalog_compile build=host wall_seconds={perf_counter() - started:.3f}", flush=True)
    # The Host can double as a selected, incompatible synthetic process. A
    # unique filename and path keep the probe independent of all real games.
    fixture = root / "module.json"
    metadata = json.loads(manifest.source_path.read_text())
    process = "mgt" + root.name[-8:]
    suffix = f"Hades/Game.macOS.app/Contents/MacOS/{process}"
    metadata["targetApplication"].update(processName=process, executablePathSuffix=suffix)
    fixture.write_text(json.dumps(metadata))
    (root / "backend").mkdir()
    (root / "data").mkdir()
    for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
        shutil.copyfile(manifest.source_path.parent / "data" / name, root / "data" / name)

    symbols = root / "backend/symbols.json"
    symbols.write_text(json.dumps({"symbols": {"marker": 1}}))
    # The Python oracle reads the checkout layout; Swift reads the installed
    # layout. Both should observe the same fixture as the test changes it.
    source_symbols = root / "runtime/symbols.json"
    source_symbols.parent.mkdir()
    source_symbols.symlink_to(symbols)

    def invoke(home, launcher, batch, *, replace_journal=None, worker=binary, module=fixture):
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        extra = [str(replace_journal)] if replace_journal else []
        launch_fixture(
            [str(launcher), FixtureWorker(str(worker)), str(module), str(inputs), str(output), *extra],
            check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
        )
        return json.loads(output.read_text())

    def run(index, batch, preferences=None, journal=None, *, installed=False, selected=False):
        home = root / str(index)
        context = GameAdapterContext.from_manifest(oracle_manifest, home=home)
        context.data_dir.mkdir(parents=True)
        marker = context.data_dir / "runtime-request.json"
        if journal is not None:
            marker.write_text(json.dumps(journal))
        if preferences is not None:
            (context.data_dir / "preferences.json").write_text(json.dumps(preferences))
        launcher = host
        if installed:
            apps = home / "Library/Application Support/Steam/steamapps"
            exe = apps / "common" / suffix
            exe.parent.mkdir(parents=True)
            shutil.copy2(host, exe)
            bundle = exe.parents[2]
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": process}))
            text = bundle / "Contents/Resources/Content/buildinfo.txt"
            text.parent.mkdir(parents=True)
            text.write_text("\n  synthetic-build  \n")
            (apps / f"appmanifest_{config.STEAM_APP_ID}.acf").write_text('AppState { buildid "synthetic" }')
            if selected:
                launcher = exe
        # Use the Python client's real offline branch. There is no live transport to release.
        runtime = HadesRuntimeClient(SimpleNamespace(started=False), recovery=HadesRecoveryJournal(marker))
        adapter = HadesAdapter(context, runtime=runtime, locate_process=lambda: None)
        router = JsonlRequestRouter(adapter, save_data_root=home / "save", target_running_probe=lambda: False)
        if preferences:
            adapter.profiles.root.mkdir()
            for name, fields in records.items():
                document = {"gameID": "hades", "name": name, "updatedAt": "2026-12-12", **fields}
                adapter.profiles.path(name).write_text(json.dumps(document))
        save_root = home / "Library/Application Support/Supergiant Games/Hades"
        if selected:
            save_root.mkdir(parents=True)
        elif index == 8:
            save_root.parent.mkdir(parents=True)
            save_root.symlink_to(root, target_is_directory=True)

        def snapshot():
            return {p: p.read_bytes() for p in context.data_dir.rglob("*.json")}
        before = snapshot()
        host_result = invoke(home, launcher, batch)
        assert snapshot() == before
        if selected:
            adapter.locate_process = lambda: (host_result["pid"], str(launcher))
            # Replay the same in-place version change in the Python oracle.
            text.write_text("synthetic-build")
        catalog_requests = {}
        for request, actual in zip(batch, host_result["replies"], strict=True):
            if request["id"] == "refresh-diagnose":
                text.write_text("changed-build")
            with patch("logging.exception"), patch.dict(os.environ, HOME=str(home)), patch.multiple(
                config, HOME=home, GAME_EXECUTABLE_NAME=process, MODULE_DIR=symbols.parent, MODULE_MANIFEST_PATH=fixture,
                probe_native_mailbox=lambda: (False, "—", "hades.diagnostics.detail.notAvailable"),
                probe_lldb=lambda: (False, "hades.diagnostics.detail.notAvailable"),
                probe_lldb_python=lambda: (False, "hades.diagnostics.detail.notAvailable"),
                probe_rosetta=lambda: (False, "hades.diagnostics.detail.notAvailable"),
            ):
                if request["command"] == "catalog":
                    rid, params = request["id"], request["params"]
                    previous = catalog_requests.setdefault(rid, request)
                    if request != previous:
                        expected = router.core_error_reply(
                            rid, "duplicate_conflict", "request id was reused with different content"
                        )
                    elif any(value is None for value in params.values()):
                        expected = router.error_reply(
                            rid, "invalid_value", "hades.error.invalidValue", router._state_for_error()
                        )
                    else:
                        expected = {
                            **router._envelope(rid, True),
                            "targetScope": {"kind": "independent"},
                            "result": catalog_contract.result(params),
                        }
                else:
                    expected = router.handle(request)
            if request["id"].endswith("diagnose"):
                assert actual["ok"], actual
                report = actual["result"]["diagnostics"]
                oracle = expected["result"]["diagnostics"]
                assert datetime.fromisoformat(report.pop("generatedAt").replace("Z", "+00:00")).tzinfo is not None
                oracle.pop("generatedAt")
                # Only the Python worker requires LLDB. Keep unobserved
                # Swift dependencies unknown, not failed or passing.
                oracle["checks"] = [row for row in oracle["checks"] if row["id"] not in ("lldb", "lldbPython")]
                oracle["total"] -= 2
                assert report["total"] == len(report["checks"]) == 17
                assert report["passed"] == sum(item["ok"] for item in report["checks"])
                for check, reference in zip(report["checks"], oracle["checks"], strict=True):
                    if reference["id"] == "backend":
                        assert check["detail"].startswith("Swift · ")
                        reference["detail"] = check["detail"]
                    if reference["id"] == "symbols" and not reference["ok"]:
                        assert reference["detail"] == str(source_symbols), reference
                        assert check["detail"] == str(symbols), check
                        reference["detail"] = check["detail"]
                    if reference["id"] in ("nativeMailbox", "rosetta"):
                        reference["status"] = "unknown"
                    # A selected game is named by its resolved kernel path;
                    # an unselected install keeps the HOME spelling.
                    if selected and reference["id"] == "install" and reference["ok"]:
                        reference["detail"] = foundation_path(reference["detail"])
                    if selected and reference["id"] == "process" and reference["ok"]:
                        pid, executable = reference["detailArguments"]
                        reference["detailArguments"] = [pid, foundation_path(executable)]
                assert report == oracle, (index, request, {k: (v, oracle[k]) for k, v in report.items() if oracle[k] != v})
            assert actual == expected, (index, request, actual, expected)
        return home, launcher

    # Exercise the selected worker against only its moved package inputs.
    # The ordinary catalog requests do not attach to a process or open a save.
    candidate = load_selection("hades", swift_worker="hades")
    app = root / "candidate.app"
    stage_runtime(candidate.normalized(), ROOT, app / "Contents/Resources")
    helper = app / "Contents/Helpers/hades-worker"
    helper.parent.mkdir()
    shutil.copy2(binary, helper)
    moved = app.rename(root / "Moved 候选.app")
    packaged = moved / "Contents/Resources"
    assert not (packaged / "Python").exists() and not (packaged / "Backend").exists()
    assert not list(packaged.rglob("*.py"))
    home = root / "package-home"
    home.mkdir()
    hello, catalog = invoke(home, host, requests[:2], worker=moved / "Contents/Helpers/hades-worker",
                            module=packaged / "Modules/hades/module.json")["replies"]
    assert hello["ok"] and hello["result"]["game"] == manifest.public_metadata()
    assert catalog["ok"] and catalog["result"] == catalog_contract.result({})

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
    previous = dict(current)
    for version, omitted in [
        (9, ["attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"]),
        (8, ["criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier"]),
        (7, ["dodgeBonus", "dashIntervalMultiplier"]),
        (6, ["autoFishing", "freezeTightDeadline"]),
        (5, ["moneyMultiplierEnabled", "resourceMultiplierEnabled", "moneyMultiplier", "resourceMultiplier", "resourceLocks"]),
        (4, ["fishingChance", "chaosGateChance"]),
        (3, ["boonForceLegendary", "boonForceDuo"]),
    ]:
        previous = {key: value for key, value in previous.items() if key not in omitted}
        records[str(version)] = {"schemaVersion": version, "features": previous}
    aliases = {"infiniteHealth": "fullHealth", "infiniteMoney": "moneyNoDecrease",
               "infiniteRerolls": "rerollsNoDecrease", "forceEnableRerolls": "forceRerolls"}
    records["2"] = {"schemaVersion": 2, "features": {aliases.get(key, key): val for key, val in previous.items()}}
    unknown = {"pid": 77, "identity": "synthetic", "method": "set_feature"}
    confirmed = dict(unknown, schemaVersion=2, outcome="confirmed", receipt={"requestId": "a", "value": None})
    disconnect = {"id": "disconnect", "command": "disconnect"}
    read = [disconnect, disconnect, dict(disconnect, id="disconnect-again"),
            {"id": "invalid", "command": "catalog", "params": {"query": None}},
            {"id": "valid", "command": "catalog", "params": {"query": "AmmoBoltTrait"}},
            requests[-1], {"id": "observe", "command": "observe_status", "params": {"diagnostics": False}},
            {"id": "status", "command": "status"}, {"id": "reload", "command": "reload_preferences"},
            {"id": "bad", "command": "catalog", "params": {"query": None}},
            {"id": "diagnose", "command": "diagnostics", "params": {}},
            {"id": "observe-diagnose", "command": "observe_status", "params": {"diagnostics": True}}]
    # A stale runtime action fails before inspecting its arguments, but the
    # router still rejects malformed envelopes before calling the adapter.
    actions = ONE_SHOT_COMMANDS | {"lock_vital", "lock_resource", "lock_rerolls"}
    detached = [{"id": command, "command": command, "params": {"target": None}} for command in sorted(actions)]
    detached.append({"id": "bad-envelope", "command": "lock_resource", "params": []})
    run(1, read, records["Current"], confirmed)
    run(2, [*read, *detached], records["旧版"], unknown)
    symbols.write_text('{"symbols": {}}')
    run(3, read, records["Invalid"], {"schemaVersion": 99})
    run(4, read, records["Future"])
    for version in range(2, 7):
        run(version + 3, read, records[str(version)], installed=True)
    symbols.write_text(json.dumps({"symbols": {"changed": 2, "also": 1}}))
    run(11, [*read, *detached], records["Current"], installed=True, selected=True)
    check_recovery_worker(root, oracle_manifest, host, invoke, suffix)
    check_profile_worker(root, oracle_manifest, host, invoke, records)
    check_legacy_settings_backup(root, host, invoke)
    storage = Path(__file__).with_name("fixtures") / "hades_storage_contract.py"
    launch_fixture([sys.executable, "-I", "-S", str(storage), str(host), FixtureWorker(str(binary)), str(fixture)],
                   cwd=root, check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS)

    # On Apple Silicon exercise a universal file without launching Rosetta.
    # The native Host still runs; the inert Intel slice supplies the expected UUID.
    if platform.machine() == "arm64":
        intel, universal = root / "intel", root / "universal"
        subprocess.run(["xcrun", "clang", "-arch", "x86_64", "-x", "c", "-", "-o", str(intel)],
                       input=b"int main(void) { return 1; }", check=True)
        subprocess.run(["xcrun", "lipo", "-create", str(host), str(intel), "-output", str(universal)], check=True)
        host = universal
    uuid = config.executable_uuid(host)
    assert uuid
    metadata["supportedBuild"]["uuid"] = uuid
    fixture.write_text(json.dumps(metadata))
    with patch.dict(config.SUPPORTED_BUILD, uuid=uuid):
        refreshed = [*read, dict(read[-1], id="refresh-diagnose")]
        home, launcher = run(10, refreshed, records["Current"], installed=True, selected=True)
        # A compatible Intel slice with advisory metadata drift must not be
        # refused as incompatible, or mistaken for a connected game.
        observed, refused = invoke(home, launcher, [
            {"id": "selected", "command": "status"}, {"id": "attempt", "command": "connect"},
        ])["replies"]
        assert observed["result"]["status"] == "disconnected" and observed["result"]["releaseMetadataWarnings"]
        assert refused["error"]["code"] == "operation_failed" and not refused["state"]["connected"]
        assert refused["error"]["presentation"] == "hades.error.directLibraryMissing"
        check_worker_session(root, launcher, invoke, metadata["steamAppId"])
    print(f"Hades Swift worker: {len(requests) + 10 * len(read) + 2 * len(detached) + 1} full Host receipt comparisons match")
