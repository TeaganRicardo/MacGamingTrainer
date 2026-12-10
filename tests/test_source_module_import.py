"""A checkout and the staged App import a game package the same way, from Modules/<id>/."""

import json
import os
from pathlib import Path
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
import json
from pathlib import Path
import sys
import games.reference_fixture as package
from games.reference_fixture import adapter as module, config
from core.registry import create_adapter
from core.save_resolution import load_save_provider

expected_package = Path(sys.argv[2])
expected_resource = Path(sys.argv[3])
expected_manifest = Path(sys.argv[4]).resolve()
assert package.PACKAGE_MANIFEST_PATH == expected_manifest
assert config.MODULE_MANIFEST_PATH == expected_manifest
assert json.loads(config.MODULE_MANIFEST_PATH.read_text(encoding="utf-8"))["id"] == "reference_fixture"
assert Path(package.__file__).resolve() == expected_package.resolve() / '__init__.py'
assert package.PACKAGE_INITIALIZED == 'fixture'
assert Path(module.__file__).resolve().parent == expected_package.resolve()
assert module.__package__ == 'games.reference_fixture'
adapter = create_adapter('reference_fixture', home=Path.home())
try:
    assert type(adapter) is module.ReferenceFixtureAdapter
    assert adapter.metadata()['id'] == 'reference_fixture'
    assert adapter.context.module_resource_path('reference_fixture.en.json') == expected_resource.resolve()
    spec = adapter.context.save_management
    assert spec is not None and spec.provider is not None
    assert load_save_provider(spec.provider).context.module_dir == expected_manifest.parent
    assert adapter.save_workspaces is not None
finally:
    adapter.close()
"""

with TemporaryDirectory(prefix="mgt-source-import-") as temporary:
    base = Path(temporary).resolve()
    # A source checkout can have an App-like directory name.
    checkout = base / "source/Contents/Resources"
    home = base / "home"
    home.mkdir()
    module = create_project(checkout)
    backend = checkout / "Backend"
    assert not (backend / "games" / MODULE_ID).exists()

    manifest_path = module / "module.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    # A nested backend directory must be honored by both import and staging.
    package_dir = module / "python/runtime"
    package_dir.parent.mkdir()
    (module / "backend").rename(package_dir)
    manifest["backend"]["sourceDirectory"] = "python/runtime"
    manifest["saveManagement"]["provider"] = "games.reference_fixture.save_provider:FixtureSaveProvider"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    with (package_dir / "__init__.py").open("a", encoding="utf-8") as stream:
        stream.write(
            "\nfrom core.module_manifest import module_manifest_path\n"
            "PACKAGE_MANIFEST_PATH = module_manifest_path(__name__)\n"
            "PACKAGE_INITIALIZED = 'fixture'\n"
        )
    (package_dir / "config.py").write_text(
        "from core.module_manifest import module_manifest_path\n"
        "MODULE_MANIFEST_PATH = module_manifest_path(__package__)\n",
        encoding="utf-8",
    )

    (package_dir / "save_provider.py").write_text(
        "from core.save_resolution import DefaultSaveProvider\n\n"
        "class FixtureSaveProvider(DefaultSaveProvider):\n"
        "    pass\n",
        encoding="utf-8",
    )

    def check(backend_dir, package, resource, expected_manifest):
        result = probe(backend_dir, home, CHECK, package, resource, expected_manifest)
        assert result.returncode == 0, result.stdout + result.stderr

    # An unrelated invalid module must not prevent a selected module from loading.
    unrelated = checkout / "Modules/unrelated/module.json"
    unrelated.parent.mkdir()
    unrelated.write_text("{}", encoding="utf-8")
    check(backend, package_dir, module / "frontend/Presentation/Localization/reference_fixture.en.json", manifest_path)
    unrelated.unlink()
    unrelated.parent.rmdir()

    resources = base / "Fixture.app/Contents/Resources"
    staged = stage_project(checkout, resources)
    staged_module = resources / "Modules" / MODULE_ID
    assert not (staged / "games" / MODULE_ID).exists()
    check(staged, staged_module / "python/runtime", staged_module / "reference_fixture.en.json", staged_module / "module.json")

    alternate = create_project(base / "alternate")
    result = probe(backend, home, """
from pathlib import Path
import sys
from core.registry import create_adapter
from core.module_manifest import module_manifest_path, ManifestError
root = Path(sys.argv[2])
adapter = create_adapter('reference_fixture', root)
try:
    assert adapter.context.module_dir == root / 'reference_fixture'
    assert module_manifest_path('games.reference_fixture') == adapter.context.module_dir / 'module.json'
finally:
    adapter.close()
try:
    create_adapter('reference_fixture')
except ManifestError as error:
    assert 'another module root' in str(error)
else:
    raise AssertionError('cached adapter from another root was accepted')
""", alternate.parent)
    assert result.returncode == 0, result.stdout + result.stderr

    # Missing or invalid source packages fail without accidentally importing
    # a different module. Each probe uses a new interpreter.
    direct_import = "import games.reference_fixture.adapter"
    for invalid in ("../outside", "missing", "/outside"):
        manifest["backend"]["sourceDirectory"] = invalid
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
        result = probe(backend, home, direct_import)
        assert result.returncode != 0 and "backend.sourceDirectory" in result.stderr, result
    manifest["backend"]["sourceDirectory"] = "python/runtime"
    manifest["id"] = "wrong_id"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    result = probe(backend, home, direct_import)
    assert result.returncode != 0 and "wrong_id" in result.stderr, result
    manifest_path.unlink()
    result = probe(backend, home, direct_import)
    assert result.returncode != 0 and "ModuleNotFoundError" in result.stderr, result

print("source_module_import_ok")
