"""Actual isolated Dead Cells HXS and Workshop PAK fixtures for both mount journeys."""
import json
from pathlib import Path
import subprocess
import sys

from deadcells_save_vectors import check_scalar_edit, scalar_slot
from fixtures.offline_contract import pak
from test_deadcells_live_commands import build_live_commands_fixture


def prepare(*, home: Path, module: Path, pack: Path) -> None:
    manifest = json.loads((pack / "pack.json").read_bytes())
    assert manifest["capabilities"]["workbench"] == "workbench.json"
    overlay = "native/libMGTDeadCellsCommandMailbox.dylib"
    assert {overlay, "data/direct_overlay_patch.json"} <= set(manifest["capabilities"]["residentResources"])
    for rel in (manifest["worker"]["path"], overlay):
        subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", str(pack / rel)], check=True)

    save = home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat"
    save.parent.mkdir(parents=True)
    save.write_bytes(scalar_slot(42))
    fixtures = home / "DeadCellsPackFixtures"
    fixtures.mkdir()
    (fixtures / "input.pak").write_bytes(pak(json.dumps({"sheets": [{"name": "hero", "lines": [{"props": {"heroLife": 100}}]}]}).encode(), 0))
    (fixtures / "export").mkdir()

    peer = fixtures / "live-peer"
    peer.mkdir()
    binary = build_live_commands_fixture(peer)
    (fixtures / "layout-reports.json").write_bytes(subprocess.check_output([str(binary), "--layout-reports"]))
    (peer / "config.json").write_text(json.dumps({
        "binary": str(binary), "protocol": manifest["moduleProtocolVersion"],
        "python": sys.executable, "script": str(module / "tests/fixtures/PackLivePeer.py"),
    }))
    (peer / "target.json").write_text(json.dumps({"running": False}))


def verify(*, home: Path, module: Path, pack: Path) -> None:
    check_scalar_edit((home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat").read_bytes())
