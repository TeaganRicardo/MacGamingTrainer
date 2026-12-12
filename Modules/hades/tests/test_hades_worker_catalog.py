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
from core.framing import JsonLineFileSession
from core.protocol import JsonlRequestRouter
from games.hades.adapter import HadesAdapter
from module_support import load_manifest
from macos_fixture_policy import launch_fixture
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
    directory = root / "session"
    directory.mkdir(mode=0o700)
    (directory / "session.json").write_text(json.dumps({"version": 1, "inlineBytes": 65536, "hostPID": os.getpid()}))
    session = JsonLineFileSession(directory)
    requests = [{"id": "hi", "command": "hello", "params": {}}]
    requests += [{"id": str(i), "command": "catalog", "params": query} for i, query in enumerate(queries())]
    requests.append(requests[1])  # A replay gets a distinct consumable frame.
    lines = b"".join(json.dumps(request).encode() + b"\n" for request in requests)
    with (root / "requests").open("w+b") as stream:
        stream.write(lines)
        stream.seek(0)
        response = launch_fixture(
            [binary, manifest.source_path, "--game", "hades"], stdin=stream, capture_output=True, check=True,
            journey="hades_swift_worker_catalog", provisional=True,
            env=dict(os.environ, HOME=temporary, CFFIXED_USER_HOME=temporary, MGT_JSONL_SESSION_V1=str(directory)),
        )
    controls = response.stdout.splitlines()
    assert len(controls) == len(requests)
    assert json.loads(controls[1])["type"] == "mgt.file"
    for request, line in zip(requests, controls):
        actual = session.decode(line)
        with patch("logging.exception"):  # Invalid queries intentionally exercise typed errors.
            expected = router.handle(request)
        if expected["ok"]:
            assert actual == expected, request
        else:
            assert not actual["ok"] and actual["error"] == expected["error"], (request, actual["error"])
    assert not list(directory.glob("payload-*.json"))
    print(f"Hades Swift worker: {len(requests)} catalog/hello/receipt comparisons match")
