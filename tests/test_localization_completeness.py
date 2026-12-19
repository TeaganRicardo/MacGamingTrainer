"""Every Core and reference-fixture player localization key resolves in both languages."""

from __future__ import annotations

from pathlib import Path
import json
import re
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from module_contract_helpers import (  # noqa: E402
    LANGUAGES,
    check_module_localization,
    check_swift_no_cjk,
    load_json_localization_table,
    load_strings_table,
    verify_language_pair_parity,
    verify_source_keys,
)
from operator_diagnostic_checks import chinese_diagnostics  # noqa: E402
from reference_module_project import MODULE_ID, create_swift_project  # noqa: E402

TABLES = {
    "host": {
        language: load_strings_table(ROOT / f"Resources/Localization/{language}.lproj/Host.strings")
        for language in LANGUAGES
    }
}
for english in [
    *sorted(ROOT.glob("Sources/*/Presentation/Localization/*.en.json")),
    ROOT / "ContractFixtures/reference_module/frontend/Presentation/Localization/reference_fixture.en.json",
]:
    namespace, pair = load_json_localization_table(english)
    TABLES[namespace] = pair
assert {"host", "referenceFixture"} <= set(TABLES), sorted(TABLES)

# 1. Both languages have the same keys, no blank value and the same {0} arguments.
verify_language_pair_parity(TABLES)

# 2. {term:} placeholders belong strictly outside shared Core and reference tables.
for namespace, tables in TABLES.items():
    for language, entries in tables.items():
        for key, value in entries.items():
            assert not re.findall(r"\{term:([^}]+)\}", value), f"{language} {namespace}.{key} uses disallowed {{term:}}"


def player_source_paths(project: Path):
    """Scan Core/reference sources, skipping module tests cleanly."""
    for root_name in ("Sources", "ContractFixtures"):
        for path in sorted((project / root_name).rglob("*")):
            if path.suffix in (".swift", ".py", ".lua") and path.is_file():
                yield path


# Verify the helper excludes module tests while scanning shipped worker code.
def module_source_paths(project: Path):
    for root_name in ("Sources", "Modules", "ContractFixtures"):
        for path in sorted((project / root_name).rglob("*")):
            if path.suffix not in (".swift", ".py", ".lua") or not path.is_file():
                continue
            if root_name == "Modules" and path.relative_to(project / root_name).parts[1:2] == ("tests",):
                continue
            yield path


with tempfile.TemporaryDirectory(prefix="mgt-localization-scan-") as temporary:
    project = Path(temporary)
    direct = project / "Modules/shared.py"
    module_code = project / "Modules/example/worker/ExampleWorker.swift"
    module_test = project / "Modules/example/tests/test_adapter.py"
    for fixture in (direct, module_code, module_test):
        fixture.parent.mkdir(parents=True, exist_ok=True)
        fixture.write_text("# fixture\n", encoding="utf-8")
    assert set(module_source_paths(project)) == {direct, module_code}

# An absent backend maps to the module root for packaging, but must not make
# test strings and undeclared data part of the localization contract.
with tempfile.TemporaryDirectory(prefix="mgt-localization-roots-") as temporary:
    project = Path(temporary)
    module = create_swift_project(project)
    manifest = module / "module.json"
    raw = json.loads(manifest.read_bytes())
    declared = module / "runtime/active.lua"
    cases = (
        (module / "tests/vector.swift", 'let text = "referenceFixture.syntheticTestID"'),
        (module / "runtime/unused.lua", 'return "referenceFixture.undeclaredAssetID"'),
        (declared, 'return "referenceFixture.error.notConnected"'),
    )
    for path, content in cases:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    raw["appResources"].append({"source": "runtime/active.lua", "destination": "runtime/active.lua"})
    manifest.write_text(json.dumps(raw), encoding="utf-8")

    def scan():
        check_module_localization(MODULE_ID, expected_namespace="referenceFixture", root=project)

    def require_missing(path, key, source):
        original = path.read_bytes() if path.exists() else None
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source.format(key=key), encoding="utf-8")
        try:
            scan()
        except AssertionError as error:
            assert key in str(error), str(error)
        else:
            raise AssertionError(f"missing localization was not checked: {path}")
        finally:
            if original is None:
                path.unlink()
            else:
                path.write_bytes(original)

    with patch("module_support.ROOT", project):
        scan()
        require_missing(module / "frontend/Probe.swift", "referenceFixture.frontendMissing", 'let label = "{key}"')
        require_missing(module / "worker/Probe.swift", "referenceFixture.workerMissing", 'let label = "{key}"')
        require_missing(declared, "referenceFixture.luaMissing", 'return "{key}"')
        (module / "legacy").mkdir()
        raw["backend"] = {"sourceDirectory": "legacy", "adapter": f"games.{MODULE_ID}.adapter:Fixture"}
        manifest.write_text(json.dumps(raw), encoding="utf-8")
        require_missing(module / "legacy/adapter.py", "referenceFixture.legacyMissing", 'KEY = "{key}"')
        scan()


# 3. Every localization key used by the Swift Host, workers and Reference resolves.
prefix_count = verify_source_keys(list(player_source_paths(ROOT)), TABLES, root=ROOT)
assert prefix_count >= 5, prefix_count

# Operator templates are not player localization. Scan all literals in the
# shared runtime (including intermediate constants) and direct diagnostic sinks
# in mixed game sources, without banning translated and user-supplied content.
check_swift_no_cjk(ROOT / "Sources/Core", root=ROOT)
assert chinese_diagnostics('let fallback = "未知"\nonLog?("unknown: \\(fallback)")', fixed_only=True) == [1]
assert chinese_diagnostics(r'NSLog("\u{8BF7}\u{6C42}")') == [1]
assert chinese_diagnostics(r'log(#"\#u{8BF7}"#)') == [1]
assert chinese_diagnostics('WorkerFailure(code, key,\n    diagnostic: "无效", arguments: ["保留"])') == [2]
assert chinese_diagnostics('onLog?("error：code")') == [1]
assert not chinese_diagnostics('let names = ["en": "Save", "zh-CN": "存档"]\nText(names[language])')
assert not chinese_diagnostics('// log("中文")\nlog("user path: \\(path)")')
assert not chinese_diagnostics(r'log(#"\u{8BF7}"#)')
assert not chinese_diagnostics(r'log("\\u{8BF7}")')

for scope in ("Sources", "Modules"):
    for swift in sorted((ROOT / scope).rglob("*.swift")):
        relative = swift.relative_to(ROOT)
        if scope == "Modules" and relative.parts[2] not in ("frontend", "worker"):
            continue
        source = swift.read_text(encoding="utf-8")
        hits = chinese_diagnostics(source, fixed_only=relative.parts[:3] == ("Sources", "Core", "Runtime"))
        assert not hits, f"{relative} has authored Chinese operator messages at lines {hits}"


# Dynamic protocol-failure presentation and diagnostic text are now exercised
# with a prebuilt Swift worker in test_reference_swift_worker.py.
print("localization_completeness_ok")
