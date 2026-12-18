"""Every Core and reference-fixture player localization key resolves in both languages."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

import core.protocol  # noqa: E402,F401 - loads every CoreSaveError subclass
from core.errors import CoreSaveError  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    LANGUAGES,
    check_swift_no_cjk,
    load_json_localization_table,
    load_strings_table,
    verify_language_pair_parity,
    verify_source_keys,
)
from operator_diagnostic_checks import chinese_diagnostics  # noqa: E402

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
    for root_name in ("Sources", "Backend", "ContractFixtures"):
        for path in sorted((project / root_name).rglob("*")):
            if path.suffix in (".swift", ".py", ".lua") and path.is_file():
                yield path


# Verify test helper excludes Modules/<id>/tests while scanning Modules/<id>/backend.
def module_source_paths(project: Path):
    for root_name in ("Sources", "Modules", "Backend", "ContractFixtures"):
        for path in sorted((project / root_name).rglob("*")):
            if path.suffix not in (".swift", ".py", ".lua") or not path.is_file():
                continue
            if root_name == "Modules" and path.relative_to(project / root_name).parts[1:2] == ("tests",):
                continue
            yield path


with tempfile.TemporaryDirectory(prefix="mgt-localization-scan-") as temporary:
    project = Path(temporary)
    direct = project / "Modules/shared.py"
    module_code = project / "Modules/example/backend/adapter.py"
    module_test = project / "Modules/example/tests/test_adapter.py"
    for fixture in (direct, module_code, module_test):
        fixture.parent.mkdir(parents=True, exist_ok=True)
        fixture.write_text("# fixture\n", encoding="utf-8")
    assert set(module_source_paths(project)) == {direct, module_code}

# 3. Every Core/reference localization key used in Core/Backend/ContractFixtures resolves.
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


# 4. Every CoreSaveError subclass & Core server protocol failure carries a Host key.
def subclasses(base):
    for subclass in base.__subclasses__():
        yield subclass
        yield from subclasses(subclass)


save_errors = [cls for cls in subclasses(CoreSaveError) if not cls.__name__.startswith("_")]
assert save_errors
for cls in save_errors:
    assert getattr(cls, "presentation_key", "") in TABLES["host"]["en"], cls.__name__

SERVER_PROBE = r"""
import sys
sys.path.insert(0, sys.argv[1])
from core.adapter import GameAdapter, GameAdapterContext
import core.server as server
class Fixture(GameAdapter):
    def __init__(self):
        super().__init__(GameAdapterContext('fixture', 'Fixture', 1, None, {}))
    def dispatch(self, command, params, request_id):
        return {}
    def close(self):
        pass
server.create_adapter = lambda game_id: Fixture()
server.main(['--game', 'fixture'])
"""
with tempfile.TemporaryDirectory(prefix="mgt-localization-") as temporary:
    environment = {key: value for key, value in os.environ.items() if not key.startswith("MGT_")}
    environment.update(HOME=temporary, CFFIXED_USER_HOME=temporary)
    requests = (
        "not json",
        '{"id": "", "command": "status", "params": {}}',
        '{"id": "a", "command": "status", "params": {}}',
        '{"id": "a", "command": "other", "params": {}}',
        '{"id": "b", "command": "status", "params": {"v": NaN}}',
    )
    served = subprocess.run(
        [sys.executable, "-c", SERVER_PROBE, str(ROOT / "Backend")],
        input="\n".join(requests) + "\n",
        capture_output=True,
        text=True,
        env=environment,
        timeout=60,
    )
    replies = [json.loads(line) for line in served.stdout.splitlines() if line.strip()]
    assert [reply.get("ok") for reply in replies] == [False, False, True, False, False], (replies, served.stderr)
    for reply in replies:
        if reply.get("ok") is False:
            assert reply["error"]["presentation"] in TABLES["host"]["en"], reply
            assert reply["error"].get("diagnostic"), reply

print("localization_completeness_ok")
