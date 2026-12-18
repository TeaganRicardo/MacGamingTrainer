"""Fixed Swift workspace baselines and byte-exact hot-write checkpoints."""

import json
import os
from pathlib import Path
import shutil
import tempfile

from hades_save import build_save, check_edited_save, root_state, roots
from macos_fixture_policy import launch_fixture


def exercise(binary):
    module = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-workspace-") as temporary:
        base = Path(temporary)
        saves = base / "saves"
        saves.mkdir()
        (base / "data").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(module / "data" / name, base / "data" / name)
        manifest = json.loads((module / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(saves)
        (base / "module.json").write_text(json.dumps(manifest))
        (saves / "Profile1.sav").write_bytes(build_save())
        (saves / "Profile2.sav").write_bytes(build_save(100, "initial-target"))
        def authority(values):
            return {"GameState": {"AuthorityFixture": values}}

        (saves / "Profile3.sav").write_bytes(build_save(state=authority({"A": 1, "B": 2, "C": 3})))
        (saves / "Profile4.sav").write_bytes(build_save(100, "authority-target"))
        (base / "external-target.sav").write_bytes(build_save(999, "external-newer-target"))
        (base / "external-source.sav").write_bytes(build_save(88, "later-live-source"))

        launch_fixture([binary, base, "workspace"], journey="hades.save_workspace", provisional=True,
                       env=dict(os.environ, HOME=str(base)), check=True)
        check_edited_save(base / "first-write.sav", roots(root_state(18)))
        check_edited_save(saves / "Profile2.sav", roots(root_state(81)))
        check_edited_save(base / "after-unset.sav", roots(authority({"B": 2, "C": 3})))
        check_edited_save(saves / "Profile4.sav", roots(authority({"Replacement": 17})))
        assert (saves / "Profile1.sav").read_bytes() == (base / "external-source.sav").read_bytes()
