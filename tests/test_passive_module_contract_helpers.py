"""Static module fixtures run without the legacy Python worker checkout."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

with tempfile.TemporaryDirectory(prefix="mgt-passive-module-helpers-") as directory:
    checkout = Path(directory)
    for relative in ("tests/module_contract_helpers.py", "Tools/module_inventory.py"):
        target = checkout / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / relative, target)

    frontend = checkout / "Modules/fixture/frontend"
    frontend.mkdir(parents=True)
    (frontend.parent / "module.json").write_text('{"id":"fixture"}', encoding="utf-8")
    (frontend / "Example.swift").write_text('let title = "fixture.title"\n', encoding="utf-8")
    probe = """
from pathlib import Path
import sys

root = Path.cwd()
sys.path.insert(0, str(root / "tests"))
from module_contract_helpers import check_single_module_production_isolation, verify_source_keys

assert not (root / "Backend").exists()
assert not check_single_module_production_isolation(root, "fixture")
source = root / "Modules/fixture/frontend/Example.swift"
verify_source_keys([source], {"fixture": {"en": {"fixture.title": "Example"}}})
source.write_text('@AppStorage("sharedName") var name = ""\\n', encoding="utf-8")
[error] = check_single_module_production_isolation(root, "fixture")
assert "must not use @AppStorage directly" in error, error
assert not any(name.split(".")[0] in {"core", "debugger", "games"} for name in sys.modules)
"""
    subprocess.run([sys.executable, "-I", "-S", "-B", "-c", probe], cwd=checkout, check=True)

print("passive_module_contract_helpers_ok")
