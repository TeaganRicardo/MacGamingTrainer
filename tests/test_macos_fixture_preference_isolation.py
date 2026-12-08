"""Core native fixtures must never touch the user's real preference tree."""

from pathlib import Path

from module_contract_helpers import assert_no_global_defaults_mutation

TESTS = Path(__file__).resolve().parent

assert_no_global_defaults_mutation(TESTS, exempt=(Path(__file__).name, "module_contract_helpers.py"))

# The test double has to override every accessor the stores use, or a write
# would fall through to the real suite.
double = (TESTS / "fixtures/swift/InMemoryDefaults.swift").read_text(encoding="utf-8")
for accessor in (
    "override func object(forKey defaultName: String) -> Any?",
    "override func string(forKey defaultName: String) -> String?",
    "override func set(_ value: Any?, forKey defaultName: String)",
    "override func removeObject(forKey defaultName: String)",
):
    assert accessor in double, accessor

print("macos_fixture_preference_isolation_ok")
