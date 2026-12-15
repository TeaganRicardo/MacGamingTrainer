"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
from pathlib import Path
import sys
import subprocess
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_project, stage_project, tool

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from package_app import app_build_identity


def test_build_identity_checkout_states():
    selection = {"id": MODULE_ID, "moduleIDs": [MODULE_ID]}
    with TemporaryDirectory(prefix="mgt-build-identity-") as temporary:
        base = Path(temporary).resolve()
        unknown = app_build_identity(base, selection)
        assert unknown["sourceRevision"] == unknown["sourceState"] == unknown["origin"] == "unknown"
        source = base / "source"
        source.mkdir()
        index_project(source)
        nested = source / "not-the-checkout-root"
        nested.mkdir()
        assert app_build_identity(nested, selection)["sourceRevision"] == "unknown"
        tracked = source / "tracked"
        tracked.write_text("one")
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        subprocess.run(["git", "-C", str(source), "-c", "user.name=fixture",
                        "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "-qm", "fixture"], check=True)
        clean = app_build_identity(source, selection)
        assert clean["sourceState"] == "clean" and len(clean["sourceRevision"]) in [40, 64]
        assert app_build_identity(source, selection) == clean
        tracked.write_text("two")
        dirty = app_build_identity(source, selection)
        assert dirty["sourceState"] == "dirty" and dirty["sourceRevision"] == clean["sourceRevision"]
        assert set(dirty) == {"sourceRevision", "sourceState", "origin", "productSelection", "moduleIDs"}
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        assert app_build_identity(source, selection)["sourceState"] == "dirty"
        subprocess.run(["git", "-C", str(source), "restore", "--source=HEAD", "--staged", "--worktree", "tracked"],
                       check=True)
        (source / "new-source").write_text("untracked")
        assert app_build_identity(source, selection)["sourceState"] == "dirty"


def index_project(checkout):
    subprocess.run(["git", "init", "-q", str(checkout)], check=True)
    subprocess.run(["git", "-C", str(checkout), "add", "-A"], check=True)


def test_indexed_file_replaced_by_directory():
    with TemporaryDirectory(prefix="mgt-input-file-type-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_project(checkout)
        paths = (
            module / "backend/nested/fixture.py",
            checkout / "Backend/core/nested/fixture.py",
        )
        for path in paths:
            path.parent.mkdir()
            path.write_text("# synthetic fixture\n", encoding="utf-8")

        # Real directories in a standalone source export are traversal nodes.
        resources = base / "Export.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "backend/nested/fixture.py").is_file()
        assert (resources / "Backend/core/nested/fixture.py").is_file()

        index_project(checkout)
        paths[0].unlink()
        paths[0].mkdir()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.py" in invalid.stderr, invalid.stderr

        paths[0].rmdir()
        paths[0].write_text("# synthetic fixture\n", encoding="utf-8")
        paths[1].unlink()
        paths[1].mkdir()
        invalid = tool(
            checkout, "package_app.py", "stage-source-tree", checkout,
            checkout / "Backend/core", base / "core", check=False,
        )
        assert invalid.returncode == 1 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.py" in invalid.stderr, invalid.stderr


def test_declared_lua_is_in_packaging_inventory():
    with TemporaryDirectory(prefix="mgt-input-declared-lua-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_project(checkout)
        manifest_path = module / "module.json"
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        index_project(checkout)
        script = module / "backend/scripts/fixture.lua"
        script.parent.mkdir()
        script.write_text("-- synthetic fixture\n", encoding="utf-8")

        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "buildRequirements.luaScripts" in invalid.stderr, invalid.stderr
        assert "packaging inventory" in invalid.stderr and "scripts/fixture.lua" in invalid.stderr, invalid.stderr

        subprocess.run(["git", "-C", str(checkout), "add", str(script)], check=True)
        tool(checkout, "validate_game_module.py", MODULE_ID)
        resources = base / "Indexed.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "backend/scripts/fixture.lua").read_bytes() == script.read_bytes()

        # Even indexed files excluded by runtime policy cannot be declared.
        excluded = module / "backend/__pycache__/fixture.lua"
        excluded.parent.mkdir()
        excluded.write_text("-- excluded fixture\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(checkout), "add", "-f", str(excluded)], check=True)
        raw["buildRequirements"]["luaScripts"] = ["__pycache__/fixture.lua"]
        manifest_path.write_text(json.dumps(raw), encoding="utf-8")
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "packaging inventory" in invalid.stderr, invalid.stderr


if __name__ == "__main__":
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    print("build_input_contract_ok")
