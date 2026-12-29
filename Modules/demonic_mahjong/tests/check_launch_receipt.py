"""Check an already-built pack's launch command without opening Steam."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from portable_worker_fixture import worker_exchange


def check(pack: Path):
    manifest = pack / "pack.json"
    spec = json.loads(manifest.read_text())
    module = json.loads((Path(__file__).resolve().parents[1] / "module.json").read_text())
    assert spec["targetApplication"] == module["targetApplication"]
    for key in ("steamBuildID", "uuid", "architecture", "originalExecutableSHA256", "buildVersion"):
        assert spec["supportedBuild"][key] == module["supportedBuild"][key]
    source = json.loads((pack / "demonic_mahjong.installed_source_hashes.json").read_text())
    assert source["target"]["gameVersion"] == spec["supportedBuild"]["buildVersion"]
    assert source["target"]["steamBuild"] == spec["supportedBuild"]["steamBuildID"]
    worker = pack / spec["worker"]["path"]
    # No valid launch on macOS: never open Steam during a contract check.
    requests = [
        {"id": "before", "command": "status"},
        {"id": "rejected", "command": "launch", "params": {"url": "other"}},
    ]
    if sys.platform == "linux":
        # A Linux process scan cannot establish the real macOS target.
        requests.append({"id": "unidentified", "command": "launch"})
    requests.append({"id": "after", "command": "status"})
    with TemporaryDirectory() as temp:
        replies = worker_exchange(worker, manifest, Path(temp), requests)
    assert [reply["id"] for reply in replies] == [req["id"] for req in requests]
    assert replies[1]["error"]["code"] == "invalid_request", replies[1]
    if sys.platform == "linux":
        assert replies[2]["error"]["code"] == "target_unidentified", replies[2]
    before = replies[0]["result"]["workbench"]
    assert before["connected"] is False
    if sys.platform == "linux":
        assert before["status"]["key"] == "demonicMahjong.status.unknown"
        assert "gameVersion" not in before
    assert replies[-1]["result"]["workbench"] == before


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
