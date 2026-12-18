"""Fixed Swift workspace baselines and byte-exact hot-write checkpoints."""

import json
import os
from pathlib import Path
import shutil
import struct
import tempfile

from hades_save import Entries, build_save, check_edited_save, container, root_state, roots, sized
from hades_save_evidence import verified_checkpoint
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
        def ownership(key, value, sibling):
            return authority(Entries([(Entries([("KeyLeaf", key)]), Entries([("ValueLeaf", value)])), ("Sibling", sibling)]))

        (saves / "Profile5.sav").write_bytes(build_save(state={"GameState": {
            "Resources": {"MetaPoints": 12}, "UnknownFutureField": {"Marker": "original"},
        }}))
        (saves / "Profile6.sav").write_bytes(build_save(100, "physical-owner-target"))
        (saves / "Profile7.sav").write_bytes(build_save(state=ownership(1, 2, 3)))
        cache = "CompletedRunsCache"
        for slot in (8, 9, 10):
            state = {"GameState": Entries([(cache, 1), (cache, 2)])}
            (saves / f"Profile{slot}.sav").write_bytes(build_save(state=state))
        (saves / "Profile11.sav").write_bytes(build_save(state={"GameState": {
            "DiscardEarlierSibling": 9, "ImportedCounter": 55,
        }}))
        (saves / "Profile12.sav").write_bytes(build_save())
        (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile12"))
        (saves / "Profile13.sav").write_bytes(build_save(90, "capture-target"))
        (saves / "Profile13.sjson").write_bytes(b"initial companion")
        concurrent_target = saves / "Profile14.sav"
        concurrent_target.write_bytes(build_save(91, "post-verify-target"))
        concurrent_target.chmod(0o600)
        (saves / "Profile14.sjson").write_bytes(b"original-unrelated-settings")
        interrupted_target = saves / "Profile15.sav"
        interrupted_before = build_save(92, "lost-ack-target")
        interrupted_target.write_bytes(interrupted_before)
        external_after_verify = build_save(777, "concurrent-target-writer")
        (base / "post-verify-newer.sav").write_bytes(external_after_verify)
        (base / "external-target.sav").write_bytes(build_save(999, "external-newer-target"))
        (base / "external-source.sav").write_bytes(build_save(88, "later-live-source"))
        (base / "external-target-second.sav").write_bytes(build_save(700, "do-not-rebase"))

        launch_fixture([binary, base, "workspace"], journey="hades.save_workspace", provisional=True,
                       env=dict(os.environ, HOME=str(base)), check=True)
        target_inode = interrupted_target.stat().st_ino
        launch_fixture([binary, base, "workspace-restart"], journey="hades.save_workspace", provisional=True,
                       env=dict(os.environ, HOME=str(base)), check=True)
        assert interrupted_target.stat().st_ino == target_inode
        check_edited_save(interrupted_target, roots(root_state(55)))
        assert concurrent_target.read_bytes() == external_after_verify and concurrent_target.stat().st_mode & 0o777 == 0o600
        assert (saves / "Profile14.sjson").read_bytes() == b"concurrent-unrelated-settings"
        storage = base / "failed-rollback-trainer/saves"
        recovery, = (storage / "transactions").glob(".rollback-*")
        marker = json.loads((recovery / "unresolved-targets.json").read_bytes())
        (identity,) = marker["targets"]
        assert identity["relativePath"] == "Profile15.sav" and identity["resolved"] is False
        assert (recovery / "files/main/Profile15.sav").read_bytes() == interrupted_before
        snapshot, = (storage / "snapshots").iterdir()
        files = verified_checkpoint(snapshot.parent, snapshot.name)
        assert (files / "main/Profile15.sav").read_bytes() == interrupted_before
        check_edited_save(base / "first-write.sav", roots(root_state(18)))
        for name, balance in (("second-write", 18), ("cold-write", 19), ("hot-retry", 32)):
            continued = root_state(balance)
            continued["GameState"]["Resources"]["GiftPoints"] = 7
            check_edited_save(base / f"{name}.sav", roots(continued))
        check_edited_save(saves / "Profile2.sav", roots(root_state(81)))
        check_edited_save(base / "after-unset.sav", roots(authority({"B": 2, "C": 3})))
        check_edited_save(saves / "Profile4.sav", roots(authority({"Replacement": 17})))
        check_edited_save(base / "physical-edits.sav", roots(ownership(11, 22, 33)))
        for name, values, completed in (
            ("non-effective", [77, 2], 2), ("effective", [1, 77], 77),
            ("remove-effective", [1], 1), ("rename", [55], 55),
        ):
            header = bytearray(container(b"", compressed=b"")[8:-4])
            struct.pack_into("<I", header, 12 + len(sized(b"RoomPreRun\xff")), completed)
            state = {"GameState": Entries([(cache, count) for count in values])}
            check_edited_save(base / f"header-{name}.sav", roots(state), header=bytes(header))
        check_edited_save(saves / "Profile13.sav", roots(root_state(55)))
        assert (saves / "Profile13.sjson").read_bytes() == b"external companion edit"
        assert not (saves / "activeProfile").exists()
        assert (saves / "Profile1.sav").read_bytes() == (base / "external-source.sav").read_bytes()
