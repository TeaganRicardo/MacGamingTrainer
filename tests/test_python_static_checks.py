"""Static checks follow the module manifests: a third module is covered without editing any list.

Needs the tools in Tools/python_static_requirements.txt and the LLDB-version
Python (`xcrun python3` on macOS, MGT_LLDB_PYTHON elsewhere).
"""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, ROOT, create_project, tool

sys.path.insert(0, str(ROOT / "Tools"))
from module_inventory import discover_module_manifests

PROVIDER = f"games.{MODULE_ID}.saves.provider:SlotSaveProvider"
PROVIDER_SOURCE = """\
from core.save_resolution import DefaultSaveProvider, ResolvedSaveFile

from ..save_rules import SLOT_LIMIT


class SlotSaveProvider(DefaultSaveProvider):
    def restore_busy(self, files: tuple[ResolvedSaveFile, ...]) -> bool:
        return len(files) > SLOT_LIMIT
"""


def static_checks(checkout, *arguments):
    return tool(checkout, "python_static_checks.py", *arguments, check=False)


def stages(completed):
    """Split the check's stdout into {stage name: output}."""
    parts = re.split(r"(?m)^==> (.+)\n", completed.stdout)
    return dict(zip(parts[1::2], parts[2::2]))


def listing(checkout):
    completed = static_checks(checkout, "--list")
    assert completed.returncode == 0, completed.stdout + completed.stderr
    return json.loads(completed.stdout)


real_modules = discover_module_manifests(ROOT)
declared_providers = {}
for game_id, real_manifest in real_modules.items():
    save_management = json.loads(real_manifest.read_text(encoding="utf-8")).get("saveManagement") or {}
    if save_management.get("provider") is not None:
        declared_providers[game_id] = save_management["provider"]

# The checkout's own discovery covers the resolver and every declared provider.
real = json.loads(
    subprocess.run(
        [sys.executable, "-B", ROOT / "Tools/python_static_checks.py", "--list"],
        cwd=ROOT,
        text=True,
        capture_output=True,
        check=True,
    ).stdout
)
assert "Backend/games/__init__.py" in real["sources"], real["sources"]
assert {game_id: entry["target"] for game_id, entry in real["saveProviders"].items()} == declared_providers
assert all(entry["source"] in real["typed"] for entry in real["saveProviders"].values())

with TemporaryDirectory(prefix="mgt-static-checks-") as temporary:
    checkout = Path(temporary).resolve() / "checkout"
    module = create_project(checkout)
    shutil.copytree(ROOT / "Backend/debugger", checkout / "Backend/debugger", ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copy2(ROOT / "pyproject.toml", checkout / "pyproject.toml")
    # Every real module comes along, so the Reference-derived module is an additional one.
    for game_id, real_manifest in real_modules.items():
        source = json.loads(real_manifest.read_text(encoding="utf-8"))["backend"]["sourceDirectory"]
        target = checkout / "Modules" / game_id
        shutil.copytree(real_manifest.parent / source, target / source, ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy2(real_manifest, target / "module.json")

    # A nested backend package and a provider in a nested module with a new name.
    manifest_path = module / "module.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    runtime = module / "python/runtime"
    runtime.parent.mkdir()
    (module / "backend").rename(runtime)
    manifest["backend"]["sourceDirectory"] = "python/runtime"
    manifest["saveManagement"]["provider"] = PROVIDER
    (runtime / "save_rules.py").write_text("SLOT_LIMIT: int = 3\n", encoding="utf-8")
    (runtime / "saves").mkdir()
    (runtime / "saves/__init__.py").write_text("", encoding="utf-8")
    (runtime / "saves/provider.py").write_text(PROVIDER_SOURCE, encoding="utf-8")

    def declare(provider=PROVIDER, save_management=True):
        declared = json.loads(json.dumps(manifest))
        if not save_management:
            del declared["saveManagement"]
        elif provider is ...:
            del declared["saveManagement"]["provider"]
        else:
            declared["saveManagement"]["provider"] = provider
        manifest_path.write_text(json.dumps(declared, indent=2) + "\n", encoding="utf-8")

    declare()
    synthetic = f"Modules/{MODULE_ID}/python/runtime"
    listed = listing(checkout)
    assert set(listed["saveProviders"]) == {*declared_providers, MODULE_ID}, listed["saveProviders"]
    assert listed["saveProviders"][MODULE_ID] == {"target": PROVIDER, "source": f"{synthetic}/saves/provider.py"}
    assert f"{synthetic}/saves/provider.py" in listed["typed"]
    assert {f"{synthetic}/save_rules.py", f"{synthetic}/adapter.py"} <= set(listed["sources"])
    for game_id in real_modules:
        assert any(path.startswith(f"Modules/{game_id}/") for path in listed["sources"]), game_id

    clean = static_checks(checkout)
    assert clean.returncode == 0 and "python_static_checks_ok" in clean.stdout, (
        "Install Tools/python_static_requirements.txt and the LLDB-version Python.\n" + clean.stdout + clean.stderr
    )
    assert "Cannot find implementation" not in clean.stdout

    # Deliberate faults in new files and in what the provider imports.
    (runtime / "undefined_name.py").write_text("def report():\n    return missing_value\n", encoding="utf-8")
    (runtime / "lldb_syntax.py").write_text(
        "def kind(value):\n    match value:\n        case _:\n            return value\n", encoding="utf-8"
    )
    (runtime / "unformatted.py").write_text("VALUE=1\n", encoding="utf-8")
    (runtime / "save_rules.py").write_text('SLOT_LIMIT: str = "3"\n', encoding="utf-8")
    broken = static_checks(checkout)
    report = stages(broken)
    assert broken.returncode == 1, broken.stdout + broken.stderr
    assert re.search(
        rf"F821 Undefined name `missing_value`\n\s*--> {synthetic}/undefined_name.py:2:12", report["ruff check"]
    ), report["ruff check"]
    assert re.search(
        rf"Cannot use `match` statement on Python 3.9.*\n\s*--> {synthetic}/lldb_syntax.py:2:5", report["ruff check"]
    ), report["ruff check"]
    assert re.search(
        rf"File would be reformatted\n\s*--> {synthetic}/unformatted.py:", report["ruff format --check"]
    ), report["ruff format --check"]
    assert f'{synthetic}/saves/provider.py:8: error: Unsupported operand types for > ("int" and "str")' in (
        report["mypy"]
    ), report["mypy"]
    assert f"{synthetic}/lldb_syntax.py:2: invalid syntax" in report["Python 3.9 compile"], report
    assert "FAILED: ruff check, ruff format --check, mypy, Python 3.9 compile" in broken.stderr, broken.stderr
    for name in ("undefined_name.py", "lldb_syntax.py", "unformatted.py"):
        (runtime / name).unlink()
    (runtime / "save_rules.py").write_text("SLOT_LIMIT: int = 3\n", encoding="utf-8")

    # The declared class must exist and construct a SaveProvider.
    declare(f"games.{MODULE_ID}.saves.provider:MissingProvider")
    missing = static_checks(checkout)
    assert missing.returncode == 1
    assert (
        f"Modules/{MODULE_ID}/module.json saveManagement.provider: error: "
        f'Module "games.{MODULE_ID}.saves.provider" has no attribute "MissingProvider"'
    ) in stages(missing)["mypy"], missing.stdout

    # No provider means no provider target.
    for absent in ({"provider": ...}, {"provider": None}, {"save_management": False}):
        declare(**absent)
        listed = listing(checkout)
        assert MODULE_ID not in listed["saveProviders"], absent
        assert not any(path.startswith(f"Modules/{MODULE_ID}/") for path in listed["typed"]), absent

    # An invalid or unresolvable declaration stops the check instead of dropping the provider.
    for provider, message in (
        (f"games.{MODULE_ID}.saves.missing:SlotSaveProvider", "does not resolve to a module in"),
        (f"games.{MODULE_ID}.saves..provider:SlotSaveProvider", "does not resolve to a module in"),
        ("games.hades.save_provider:HadesSaveProvider", "must stay inside the game package"),
        (f"games.{MODULE_ID}.saves.provider", "must be module.path:ClassName"),
        (42, "must be module.path:ClassName"),
    ):
        declare(provider)
        for arguments in (("--list",), ()):
            rejected = static_checks(checkout, *arguments)
            assert rejected.returncode == 1, (provider, rejected.stdout)
            assert f"Modules/{MODULE_ID}/module.json" in rejected.stderr and message in rejected.stderr, (
                provider,
                rejected.stderr,
            )
            assert "==>" not in rejected.stdout, rejected.stdout

print("python_static_checks_ok")
