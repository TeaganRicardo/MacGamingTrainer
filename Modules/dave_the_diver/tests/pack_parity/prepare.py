"""Dave's actual opaque save files in the shared isolated pack fixture HOME."""
import json
from pathlib import Path
import subprocess

LOCAL = "Library/Application Support/com.nexon.dave/SteamSData/"
STEAM = "Library/Application Support/Steam/userdata/90001/1868140/remote/"
FILES = {
    LOCAL + "90001/GameSave_00_GD.sav": b"slot-data",
    LOCAL + "90001/GameSave_00_PZ.sav": b"slot-state",
    LOCAL + "90002/GameSave_00_GD.sav": b"second-account",
    STEAM + "GameSave_00_GD.sav": b"steam-copy",
}
IGNORED = LOCAL + "90002/GameSave_00_GD.sav.old"


def prepare(*, home: Path, module: Path, pack: Path) -> None:
    manifest = json.loads((pack / "pack.json").read_bytes())
    assert manifest["capabilities"]["workbench"] == "workbench.json"
    assert "native/libMGTCommandMailbox.dylib" in manifest["capabilities"]["residentResources"]
    assert "dave_the_diver.item_catalog.json" in manifest["resources"]
    for relative in (manifest["worker"]["path"], "native/libMGTCommandMailbox.dylib"):
        subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", str(pack / relative)], check=True)
    for relative, data in FILES.items():
        target = home / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    (home / IGNORED).write_bytes(b"ignored")


def verify(*, home: Path, module: Path, pack: Path) -> None:
    for relative, data in FILES.items():
        assert (home / relative).read_bytes() == data
    assert (home / IGNORED).read_bytes() == b"ignored"

    settings = home / "Library/Application Support/MacGamingTrainer/dave_the_diver/dave-settings.json"
    if settings.exists():
        recorded = json.loads(settings.read_bytes())
        assert recorded["desired"] == [] and recorded["desiredSpeed"] == 1
        assert recorded["desiredRates"] == {"moneyMultiplier": 2, "itemMultiplier": 2}
        assert recorded["desiredLocks"] == {}
