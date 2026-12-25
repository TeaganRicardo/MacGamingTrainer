"""Exercise the shared launcher and file framing with no Backend on disk."""

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
from portable_worker_fixture import worker_exchange


def check(root, worker, manifest):
    module = json.loads(manifest.read_bytes())
    text = "合法\n\x00" * 20000
    echo = dict(id="wide", command="status", params=dict(probe="echo", text=text))
    status = dict(id="next", command="status")
    replies = worker_exchange(worker, manifest, root / "home", [echo, echo, status])
    assert [reply["id"] for reply in replies] == ["wide", "wide", "next"]
    assert all(reply["ok"] and reply["gameID"] == module["id"] for reply in replies)
    assert replies[0]["result"] == {"echo": text} and replies[0] == replies[1]
    assert replies[2]["result"] == {"connected": False, "enabled": False, "active": False, "sampleScale": 1, "sampleChance": 25, "sampleOutput": 80}


if __name__ == "__main__":
    check(ROOT, *map(Path, sys.argv[1:]))
