"""Exercise factor units and native luck through the standalone starter Worker."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from build_support_fixture import compile_build_tool
from fixture_worker_build import build_fixture_worker
from portable_worker_fixture import worker_exchange


def check():
    with tempfile.TemporaryDirectory(prefix="starter-numeric-") as tmp:
        project = Path(tmp)
        # The starter is deliberately outside Modules. Build it as a new pack.
        for name in ("Sources", "Tools", "Native", "Resources"):
            shutil.copytree(ROOT / name, project / name, ignore=shutil.ignore_patterns("__pycache__"))
        for name in ("app.json", "Info.plist"):
            shutil.copy2(ROOT / name, project / name)
        module = project / "Modules" / MODULE.name
        shutil.copytree(MODULE, module)
        pack = project / "pack"
        worker = pack / "worker" / (MODULE.name + "-worker")
        worker.parent.mkdir(parents=True)
        build_fixture_worker(project, MODULE.name, worker, optimize=False)
        manifest = module / "module.json"
        for item in json.loads(manifest.read_bytes())["appResources"]:
            shutil.copy2(module / item["source"], pack / item["destination"])
        tool = compile_build_tool(project / "builder")
        subprocess.run([tool, "emit-pack-manifest", "--manifest", manifest, "--pack-dir", pack,
                        "--worker", worker.relative_to(pack)], check=True)
        plan = json.loads((pack / "workbench.json").read_bytes())
        luck = next(row for section in plan["sections"] for group in section["groups"]
                    for row in group.get("rows", []) if row["id"] == "luck")
        assert luck["percent"]["meaning"] == "absoluteProbability"
        cases = [(field, value) for field in ("power", "gameSpeed") for value in (1.5, 1.5, 0.25, 3, 0, 1)]
        cases += [("maxHealth", 120), ("health", 110), ("maxHealth", 90)]
        cases += [("luck", value) for value in (0, 100, -1)]
        requests = [dict(id=str(i), command="set_value", params=dict(field=field, value=value))
                    for i, (field, value) in enumerate(cases)]
        replies = worker_exchange(worker, pack / "pack.json", project / "home", requests)
        previous = {}
        for request, reply in zip(requests, replies, strict=True):
            field, value = request["params"]["field"], request["params"]["value"]
            assert reply["id"] == request["id"]
            if field != "luck" and value == 0:
                assert not reply["ok"], reply
                continue
            state = reply["result"]["workbench"]
            assert state["controls"][field]["value"] == state["settings"]["values"][field] == value
            if field in ("power", "gameSpeed"):
                assert state["controls"][field]["readback"] == {"kind": "setting"}
                if value == 1.5:
                    assert previous.setdefault(field, state) == state
        # A lower maximum takes the current value down with it.
        assert state["controls"]["health"]["value"] == 90
        print("reference_pack_numeric_ok")


if __name__ == "__main__":
    check()
