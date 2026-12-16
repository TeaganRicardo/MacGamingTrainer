import json
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))

from core.module_manifest import GameModuleManifest
from games.hades2.terminology import TerminologyRegistry, _reference_path
from supported_build import resolved_resource_source

MANIFEST = json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))
SUPPORTED_BUILD = MANIFEST["supportedBuild"]
SOURCE_REFERENCE = ROOT / "Modules/hades2" / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"


def _staged_reference(resources, bundled_text, *, layout):
    """Place both Hades II reference copies under a checkout or App resources root."""
    module = resources / "Modules/hades2"
    source_reference = module / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"
    bundled_reference = module / "ui_terminology.json"
    source_reference.parent.mkdir(parents=True)
    shutil.copyfile(ROOT / "Modules/hades2/module.json", module / "module.json")
    shutil.copyfile(SOURCE_REFERENCE, source_reference)
    bundled_reference.write_text(bundled_text, encoding="utf-8")
    selected = GameModuleManifest.load(module / "module.json", layout=layout).module_resource_path("ui_terminology.json")
    return selected, bundled_reference


def test_bundled_resource_wins_over_source_tree_fallback():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-bundle-") as temporary:
        resources = Path(temporary) / "Mac Gaming Trainer.app/Contents/Resources"
        bundled_data = json.loads(SOURCE_REFERENCE.read_text(encoding="utf-8"))
        bundled_data["target"]["steamBuild"] = "bundled-resource"
        selected, bundled_reference = _staged_reference(resources, json.dumps(bundled_data), layout="packaged")
        assert selected == bundled_reference.resolve()
        assert TerminologyRegistry.load(selected).target["steamBuild"] == "bundled-resource"


def test_development_execution_falls_back_to_source_reference():
    selected = _reference_path()
    assert selected == SOURCE_REFERENCE.resolve()
    assert TerminologyRegistry.load(selected).target["steamBuild"] == SUPPORTED_BUILD["steamBuildID"]


def test_development_execution_ignores_stale_packaged_reference():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-source-") as temporary:
        checkout = Path(temporary)
        selected, bundled_reference = _staged_reference(checkout, "{invalid", layout="source")
        source_reference = bundled_reference.parent / SUPPORTED_BUILD["referenceDirectory"] / "ui_terminology.json"
        assert selected == source_reference.resolve()
        assert TerminologyRegistry.load(selected).target["steamBuild"] == SUPPORTED_BUILD["steamBuildID"]


def test_present_but_invalid_bundle_is_not_hidden_by_source_fallback():
    with tempfile.TemporaryDirectory(prefix="mgt-terminology-invalid-bundle-") as temporary:
        resources = Path(temporary) / "Mac Gaming Trainer.app/Contents/Resources"
        selected, bundled_reference = _staged_reference(resources, "{invalid", layout="packaged")
        assert selected == bundled_reference.resolve()
        try:
            TerminologyRegistry.load(selected)
        except json.JSONDecodeError:
            pass
        else:
            raise AssertionError("invalid bundled terminology was silently replaced by source data")


def test_hades2_declared_resources():
    manifest = MANIFEST

    assert manifest["appResources"] == [
        {
            "source": "@supportedBuild/ui_terminology.json",
            "destination": "ui_terminology.json",
        },
        {
            "source": "@supportedBuild/installed_source_hashes.json",
            "destination": "hades2.installed_source_hashes.json",
        },
        {
            "source": "frontend/Presentation/Localization/hades2.zh-CN.json",
            "destination": "hades2.zh-CN.json",
        },
        {
            "source": "frontend/Presentation/Localization/hades2.en.json",
            "destination": "hades2.en.json",
        },
        {
            "source": "frontend/Presentation/SidebarIcon.icns",
            "destination": "SidebarIcon.icns",
        },
        {
            "source": "data/SAVE_FORMAT_NOTICE.md",
            "destination": "data/SAVE_FORMAT_NOTICE.md",
        },
    ]
    assert resolved_resource_source(
        manifest["appResources"][0]["source"], SUPPORTED_BUILD
    ) == SOURCE_REFERENCE.relative_to(ROOT / "Modules/hades2").as_posix()

    # A missing table would drop one language back to raw keys at runtime.
    for language in ("zh-CN", "en"):
        table = ROOT / f"Modules/hades2/frontend/Presentation/Localization/hades2.{language}.json"
        assert table.is_file(), f"missing packaged Hades II presentation table: {table}"


for _test in (
    test_bundled_resource_wins_over_source_tree_fallback,
    test_development_execution_falls_back_to_source_reference,
    test_development_execution_ignores_stale_packaged_reference,
    test_present_but_invalid_bundle_is_not_hidden_by_source_fallback,
    test_hades2_declared_resources,
):
    _test()

print("hades2_terminology_packaging_ok")
