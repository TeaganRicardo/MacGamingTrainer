"""Actual isolated Dead Cells HXS and Workshop PAK fixtures for both mount journeys."""
import json
from pathlib import Path
import subprocess

from deadcells_save_vectors import check_scalar_edit, scalar_slot
from fixtures.offline_contract import pak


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


def verify(*, home: Path, module: Path, pack: Path) -> None:
    check_scalar_edit((home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat").read_bytes())
