"""Run the prebuilt Swift Host and Save worker on one independently staged module."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import traceback

# -I -S leaves only this explicit fixture directory on the import path.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from hades_save_all import check_all
from hades_save_evidence import stage_value
from hades_save_aspects import check_aspects
from hades_save_backups import check_backups
from hades_save_balances import check_balances
from hades_save_browse import check_browse
from hades_save_interrupted import check_interrupted_apply
from hades_save_mirror import check_mirror
from hades_save_narrative import check_narrative
from hades_save_records import check_records
from hades_save_relationships import check_relationships
from hades_save_resource_editor import check_resource_editor
from hades_save_runs import check_runs
from hades_save_scalar import check_scalar
from hades_save_scope_native import check_mixed_workspace, check_scope, check_workspace_edges
from hades_save_wire_errors import check_wire_errors
from hades_save_workspace_tails import check_workspace_tails


def main(host, worker, module):
    assert not (module / "backend").exists() and not (module.parents[1] / "Backend").exists()
    manifest = module / "module.json"

    def request(label, command="save_editor_inventory", **params):
        return {"id": label, "command": command, "params": params}

    def pack_request(item):
        command = item["command"]
        params = dict(item["params"])
        if command == "save_editor_open":
            params.setdefault("contract", 1)
        if command == "save_editor_stage" and "value" in params:
            params["value"] = stage_value(params["value"])
        if command == "save_editor_query" and params.get("domain") == "advanced" and "parentId" in params:
            parent = params.pop("parentId")
            if parent is not None:
                params["navigation"] = parent
        return {**item, "params": params}

    def run_case(case):
        started = time.monotonic()
        home = module.parents[1] / "homes" / case.__name__
        saves = home / "saves"
        saves.mkdir(parents=True)
        snapshots = home / "Library/Application Support/MacGamingTrainer/hades/saves/snapshots"

        def run(*batch, stopped=False):
            inputs, outputs = home / "requests.json", home / "replies.json"
            inputs.write_text(json.dumps([pack_request(item) for item in batch]))
            if outputs.exists():
                outputs.unlink()
            subprocess.run([host, worker, manifest, inputs, outputs], cwd=home, check=True, timeout=35,
                           env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                                    MGT_TEST_HADES_RUNNING="0" if stopped else "1"))
            rows = json.loads(outputs.read_bytes())
            assert [row["id"] for row in rows] == [item["id"] for item in batch]
            assert all(row["gameID"] == "hades" for row in rows)
            return rows

        if case is check_all:
            case(saves, request, run)
        elif case is check_workspace_tails:
            case(saves, snapshots, request, run, worker=worker, manifest=manifest)
        else:
            case(saves, snapshots, request, run)
        print(f"Hades Save receipt case {case.__name__}: {time.monotonic() - started:.2f}s", flush=True)

    cases = (
        check_all, check_aspects, check_backups, check_balances, check_browse, check_interrupted_apply, check_mirror,
        check_narrative, check_records, check_relationships, check_resource_editor, check_runs,
        check_scalar, check_scope, check_workspace_edges, check_mixed_workspace, check_wire_errors, check_workspace_tails,
    )
    # The module/manifest and compiler outputs are read-only. Each case owns
    # its home, request/reply files, Save roots, snapshots and worker processes.
    failures = []
    with ThreadPoolExecutor(max_workers=2) as executor:
        futures = {case: executor.submit(run_case, case) for case in cases}
        for case, future in futures.items():
            try:
                future.result()
            except Exception as error:
                print(f"Hades Save receipt fixture failed: {case.__name__}", file=sys.stderr)
                traceback.print_exception(type(error), error, error.__traceback__)
                failures.append(case.__name__)
    if failures:
        raise RuntimeError("Hades Save receipt fixtures failed: " + ", ".join(failures))
    assert not any(name.partition(".")[0] in {"core", "games", "debugger"} for name in sys.modules)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]))
