"""Source and staged game packages use the same import identity and relative imports."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_project, stage_project


def probe(backend, home, script, *arguments):
    return subprocess.run(
        [sys.executable, "-I", "-B", "-c", "import sys; sys.path.insert(0, sys.argv[1])\n" + script,
         str(backend), *map(str, arguments)],
        cwd=home,
        env={**os.environ, "HOME": str(home), "TMPDIR": str(home)},
        text=True,
        capture_output=True,
    )


CHECK = """
from pathlib import Path
import sys
import games.reference_fixture as package
from games.reference_fixture import adapter as module
from core.registry import create_adapter

expected_package = Path(sys.argv[2])
expected_resource = Path(sys.argv[3])
assert Path(package.__file__).resolve() == expected_package.resolve() / '__init__.py'
assert package.PACKAGE_INITIALIZED == 'fixture'
assert Path(module.__file__).resolve().parent == expected_package.resolve()
assert module.__package__ == 'games.reference_fixture'
adapter = create_adapter('reference_fixture', home=Path.home())
try:
    assert type(adapter) is module.ReferenceFixtureAdapter
    assert adapter.metadata()['id'] == 'reference_fixture'
    assert adapter.context.module_resource_path('reference_fixture.en.json') == expected_resource.resolve()
    assert adapter.context.save_management is not None
    assert adapter.save_workspaces is not None
finally:
    adapter.close()
"""

with TemporaryDirectory(prefix="mgt-source-import-") as temporary:
    base = Path(temporary).resolve()
    checkout = base / "checkout"
    home = base / "home"
    home.mkdir()
    module = create_project(checkout)
    backend = checkout / "Backend"
    assert not (backend / "games" / MODULE_ID).exists()

    manifest_path = module / "module.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    # A custom backend directory must be honored by both import and staging.
    (module / "backend").rename(module / "python")
    manifest["backend"]["sourceDirectory"] = "python"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    with (module / "python/__init__.py").open("a", encoding="utf-8") as stream:
        stream.write("\nPACKAGE_INITIALIZED = 'fixture'\n")

    def check(backend_dir, package, resource):
        result = probe(backend_dir, home, CHECK, package, resource)
        assert result.returncode == 0, result.stdout + result.stderr

    # An unrelated invalid module must not prevent a selected module from loading.
    unrelated = checkout / "Modules/unrelated/module.json"
    unrelated.parent.mkdir()
    unrelated.write_text("{}", encoding="utf-8")
    check(backend, module / "python", module / "frontend/Presentation/Localization/reference_fixture.en.json")
    unrelated.unlink()
    unrelated.parent.rmdir()

    resources = base / "Fixture.app/Contents/Resources"
    staged = stage_project(checkout, resources)
    check(staged, staged / "games" / MODULE_ID, resources / "Modules" / MODULE_ID / "reference_fixture.en.json")

    # A standalone runtime can also have a resource-only Modules directory.
    # Without a checkout manifest or app.json it still uses ordinary packages.
    standalone = base / "standalone"
    standalone_backend = standalone / "Backend"
    shutil.copytree(staged, standalone_backend)
    (standalone / "Modules" / MODULE_ID).mkdir(parents=True)
    result = probe(
        standalone_backend, home,
        "from core.registry import discover_manifests; import games.reference_fixture; "
        "assert set(discover_manifests()) == {'reference_fixture'}; "
        "assert games.reference_fixture.PACKAGE_INITIALIZED == 'fixture'",
    )
    assert result.returncode == 0, result.stdout + result.stderr


    # Missing or invalid source packages fail without accidentally importing
    # a different module. Each probe uses a new interpreter.
    direct_import = "import games.reference_fixture.adapter"
    for invalid in ("../outside", "missing", "/outside"):
        manifest["backend"]["sourceDirectory"] = invalid
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        result = probe(backend, home, direct_import)
        assert result.returncode != 0 and "backend.sourceDirectory" in result.stderr, result
    manifest["backend"]["sourceDirectory"] = "python"
    manifest["id"] = "wrong_id"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    result = probe(backend, home, direct_import)
    assert result.returncode != 0 and "wrong_id" in result.stderr, result
    manifest_path.unlink()
    result = probe(backend, home, direct_import)
    assert result.returncode != 0 and "ModuleNotFoundError" in result.stderr, result

print("source_module_import_ok")
