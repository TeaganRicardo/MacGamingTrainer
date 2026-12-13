"""A new worker is not a new Hades process. Compare only pre-session refusals."""

import json
import os
import shutil
import subprocess
from types import SimpleNamespace
from unittest.mock import patch

from core.adapter import AdapterError, GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades import config
from games.hades.adapter import HadesAdapter
from games.hades.client import HadesRuntimeClient
from games.hades.recovery import HadesRecoveryJournal, process_identity


def check_recovery_worker(root, manifest, host, invoke, suffix):
    native, oracle = root / "swift-recovery", root / "python-recovery"
    contexts = [GameAdapterContext.from_manifest(manifest, home=home) for home in (native, oracle)]
    journals = [HadesRecoveryJournal(context.data_dir / "runtime-request.json") for context in contexts]
    for context in contexts:
        context.data_dir.mkdir(parents=True)
    executable = root / "placeholder" / suffix
    executable.parent.mkdir(parents=True)
    shutil.copy2(host, executable)
    connect = {"id": "connect", "command": "connect"}
    batch = [dict(id="observe", command="observe_status"), connect, dict(id="status", command="status"),
             connect, dict(connect, id="retry"), dict(id="stale", command="set_value"),
             dict(id="disconnect", command="disconnect")]

    def compare(target, code):
        before = [journal.path.read_bytes() for journal in journals]
        assert before[0] == before[1]
        actual = invoke(native, host, batch)["replies"]
        # Only a proven replacement can reach this synthetic refusal. Run
        # Python's real recovery guard and error handling without a debugger.
        def reject_build(method, params, **options):
            assert code == "incompatible" and method == "connect"
            assert (params["pid"], params["executable"]) == target
            assert not config.inspect_install(executable)["compatible"]
            return {"error": {"code": "incompatible", "presentation": "hades.error.unsupportedBuild"}}

        sidecar = SimpleNamespace(started=False, terminal=False, request=reject_build)
        runtime = HadesRuntimeClient(sidecar, recovery=journals[1])

        def locate():
            if code == "ambiguous_target":
                raise AdapterError("ambiguous_target", "hades.error.ambiguousTarget")
            return target

        with patch.multiple(config, HOME=oracle, GAME_EXECUTABLE_NAME=executable.name), patch("logging.exception"):
            adapter = HadesAdapter(contexts[1], runtime=runtime, locate_process=locate)
            router = JsonlRequestRouter(adapter, save_data_root=oracle / "save", target_running_probe=lambda: False)
            for request, reply in zip(batch, actual, strict=True):
                expected = router.handle(request)
                if request["command"] == "connect":
                    assert reply["error"]["code"] == code, reply
                    if code == "recovery_failed":  # Native and Python storage diagnostics differ.
                        for result in (reply, expected):
                            assert result["error"].pop("diagnostic")
                assert reply == expected, (request, reply, expected)
        assert actual[1] == actual[3]  # Replay retains the original target, not the newer status scope.
        assert journals[0].path.read_bytes() == before[0]
        if code == "incompatible":
            # Only the shipping client may retire the obsolete file. The
            # diagnostic worker must scope the old receipt out without deleting it.
            assert not journals[1].path.exists()
        else:
            assert journals[1].path.read_bytes() == before[1]
        return actual

    env = dict(os.environ, HOME=str(native), CFFIXED_USER_HOME=str(native))
    with subprocess.Popen([str(executable)], stdin=subprocess.PIPE, env=env) as placeholder:
        target = (placeholder.pid, str(executable))
        identity = process_identity(placeholder.pid)
        assert identity
        pending = [journal.begin(placeholder.pid, identity, "set_value") for journal in journals]
        first = compare(target, "restart_required")
        assert first[1]["error"]["presentation"] == "hades.error.restartRequired"
        assert first[4]["targetScope"] == {"kind": "process", "pid": placeholder.pid}
        assert compare(target, "restart_required") == first

        with subprocess.Popen([str(executable)], stdin=subprocess.PIPE, env=env):
            compare(None, "ambiguous_target")

        for journal, owner in zip(journals, pending, strict=True):
            journal.confirm(owner, {"requestId": "lost", "value": 54})
        confirmed = compare(target, "restart_required")
        assert confirmed[1]["error"]["presentation"] == "hades.error.commandResultConnectionLost"
        # A PID alone cannot prove that the confirmed receipt belongs to this
        # process, nor that a different lifetime has replaced it.
        previous = json.loads(journals[0].path.read_bytes())
        for journal in journals:
            journal.path.write_text(json.dumps(dict(previous, identity=None)))
        uncertain = compare(target, "restart_required")
        assert uncertain[1]["error"]["presentation"] == "hades.error.restartRequired"

        previous["identity"] = "previous-lifetime"
        for journal in journals:
            journal.path.write_text(json.dumps(previous))
        replaced = compare(target, "incompatible")
        assert replaced[1]["state"]["recovery"] is None
        assert replaced[2]["result"]["status"] == "incompatible"

        for journal in journals:
            journal.path.write_text(json.dumps({"schemaVersion": 99, "pid": placeholder.pid, "identity": identity}))
        compare(target, "recovery_failed")
    compare(None, "game_not_running")
    print("Hades Swift worker: pre-session refusals and persisted receipts match across worker restart")
