"""Every Core and reference-fixture player localization key resolves in both languages."""

from __future__ import annotations

from pathlib import Path
import json
import re
import shutil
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
    load_declared_module_localization,
    load_strings_table,
    verify_language_pair_parity,
    verify_source_keys,
)
from manifest_contract import GameModuleManifest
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
    ROOT / "ContractFixtures/reference_module/resources/Localization/reference_fixture.en.json",
]:
    namespace, pair = load_json_localization_table(english)
    TABLES[namespace] = pair
namespace, pair = load_declared_module_localization(GameModuleManifest.load(ROOT / "ContractFixtures/reference_pack/module.json"))
TABLES[namespace] = pair
assert {"host", "referenceFixture", "referencePack"} <= set(TABLES), sorted(TABLES)

# 1. Both languages have the same keys, no blank value and the same {0} arguments.
verify_language_pair_parity(TABLES)

# Matching unsupported placeholders in both languages used to pass parity
# while the player saw the literal token instead of the two values.
for specifier in ("%@", "%2$@", "%d", "%lld", "%.2f", "%s"):
    invalid = {language: {"fixture.adjusted": f"{specifier} / {specifier}"} for language in LANGUAGES}
    try:
        verify_language_pair_parity({"fixture": invalid})
    except AssertionError as error:
        assert "fixture.adjusted" in str(error) and specifier in str(error), str(error)
    else:
        raise AssertionError(f"Accepted unsupported localization placeholder {specifier}")
verify_language_pair_parity({"fixture": {
    "en": {"fixture.rate": "{0}% chance at 50% speed"},
    "zh-CN": {"fixture.rate": "50% 速度下有 {0}% 的概率"},
}})

# Shared chrome has one owner in both languages. Game-specific domain,
# diagnostics and profile descriptions stay in their respective module tables.
shared_glossary = {
    "host.section.values": ("Values", "数值调整"),
    "host.section.common": ("Common Controls", "常用功能"),
    "host.section.management": ("Game Management", "游戏管理"),
    "host.disclosure.expand": ("Expand", "展开"),
    "host.disclosure.collapse": ("Collapse", "收起"),
    "host.workbench.search": ("Search functions…", "搜索功能…"),
    "host.workbench.searchEmpty": ("No matching functions.", "未找到匹配的功能。"),
    "host.diagnostics.title": ("Run Diagnostics", "运行自检"),
    "host.profile.title": ("Custom Profiles", "自定义配置"),
    "host.hotkeys.decreaseGameSpeed": ("Decrease Game Speed", "降低游戏速度"),
    "host.hotkeys.increaseGameSpeed": ("Increase Game Speed", "提高游戏速度"),
    "host.saveEditor.title": ("Save Editor", "存档编辑器"),
    "host.saveEditor.readSourcePicker": ("Read Source", "读取来源"),
    "host.saveEditor.read": ("Read Source", "重新读取"),
    "host.status.buildDetail": ("Build {0}", "构建 {0}"),
    "host.status.buildDetailWithPID": ("Build {0} · PID {1}", "构建 {0} · PID {1}"),
    "host.status.versionDetail": ("Version {0}", "版本 {0}"),
    "host.status.versionDetailWithPID": ("Version {0} · PID {1}", "版本 {0} · PID {1}"),
    "host.showInFinder": ("Show in Finder", "在 Finder 中显示"),
}
for key, (english, chinese) in shared_glossary.items():
    assert TABLES["host"]["en"][key] == english and TABLES["host"]["zh-CN"][key] == chinese, key

# Players see these notices next to the localized Save Editor and feature
# controls. Check vocabulary in context without freezing the entire sentences.
for language, entries in TABLES["host"].items():
    assert entries["host.saveEditor.title"] in entries["host.saveEditor.invalidResponse"], language
    assert entries["host.save.retryRestore"] in entries["host.save.restoreExplanation"], language
    for key in ("host.feature.phase.waiting", "host.feature.phase.mismatch"):
        assert not re.search(r"\bruntime\b|运行时", entries[key], re.IGNORECASE), key
    for key in ("host.backend.error.protocolMismatch", "host.saveEditor.unsupportedContract"):
        assert ("module" if language == "en" else "游戏模块") in entries[key], key
        if language == "zh-CN":
            assert not re.search(r"\b(?:App|Backend|Save Editor)\b", entries[key], re.IGNORECASE), key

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

    def require_missing(path, key, source, check=scan):
        original = path.read_bytes() if path.exists() else None
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source.format(key=key), encoding="utf-8")
        try:
            check()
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
        require_missing(module / "worker/Probe.swift", "referenceFixture.workerMissing", 'let label = "{key}"')
        probe = module / "worker/Probe.swift"
        for text in ("未经本地化的文案", "卡戎之井"):
            probe.write_text(f'let label = "{text}"', encoding="utf-8")
            try:
                scan()
            except AssertionError as error:
                assert "hard-codes player text" in str(error), str(error)
            else:
                raise AssertionError("Worker CJK copy bypassed the localization guard")
            finally:
                probe.unlink()
        require_missing(declared, "referenceFixture.luaMissing", 'return "{key}"')

        # The actual pure Pack has no frontend. Give the two source tables
        # unrelated filenames and directories; the sealed destination names
        # must still drive all Worker localization checks.
        pure = project / "Modules/reference_pack"
        shutil.copytree(ROOT / "ContractFixtures/reference_pack", pure)
        declaration = pure / "module.json"
        pure_raw = json.loads(declaration.read_bytes())
        for resource in pure_raw["appResources"]:
            if resource["destination"] in ("reference_pack.en.json", "reference_pack.zh-CN.json"):
                moved = pure / "tables" / resource["destination"].split(".")[-2] / "strings.json"
                moved.parent.mkdir(parents=True)
                (pure / resource["source"]).rename(moved)
                resource["source"] = moved.relative_to(pure).as_posix()
        declaration.write_text(json.dumps(pure_raw), encoding="utf-8")
        def scan_pure():
            check_module_localization("reference_pack", expected_namespace="referencePack", check_swift_cjk=True, root=project)
        scan_pure()
        require_missing(pure / "worker/Probe.swift", "referencePack.workerMissing", 'let label = "{key}"', scan_pure)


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

for swift in sorted((ROOT / "Sources").rglob("*.swift")):
    relative = swift.relative_to(ROOT)
    source = swift.read_text(encoding="utf-8")
    hits = chinese_diagnostics(source, fixed_only=relative.parts[:3] == ("Sources", "Core", "Runtime"))
    assert not hits, f"{relative} has authored Chinese operator messages at lines {hits}"


# Dynamic protocol-failure presentation and diagnostic text are now exercised
# with a prebuilt Swift worker in test_reference_swift_worker.py.
print("localization_completeness_ok")
