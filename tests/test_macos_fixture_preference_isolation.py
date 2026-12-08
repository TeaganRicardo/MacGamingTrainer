"""Core native fixtures must never touch the user's real preference tree."""

from pathlib import Path
import tempfile

from module_contract_helpers import assert_no_global_defaults_mutation, check_module_fixture_preference_isolation

TESTS = Path(__file__).resolve().parent

assert_no_global_defaults_mutation(TESTS, exempt=(Path(__file__).name, "module_contract_helpers.py"))

# Reject unverified `.standard` or unbound variables in strict `InMemoryDefaults()` checks.
with tempfile.TemporaryDirectory(prefix="mgt-defaults-guard-") as temporary:
    fixture = Path(temporary)
    tests_dir = fixture / "Modules/alpha/tests"
    tests_dir.mkdir(parents=True)
    for bad_source in (
        'let d = InMemoryDefaults()\nlet model = AlphaModel(defaults: .standard)\nlet loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n_ = "CFFIXED_USER_HOME"\n',
        'let other = UserDefaults()\nlet _ = InMemoryDefaults()\nlet model = AlphaModel(defaults: other)\nlet loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n_ = "CFFIXED_USER_HOME"\n',
        'let defaults = InMemoryDefaults()\nfunc f() { let defaults = UserDefaults.standard; _ = AlphaModel(defaults: defaults) }\nlet loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n_ = "CFFIXED_USER_HOME"\n',
        'let defaults = InMemoryDefaults()\nvar defaults = UserDefaults.standard\nlet model = AlphaModel(defaults: defaults)\nlet loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n_ = "CFFIXED_USER_HOME"\n',
        'let defaults = InMemoryDefaults()\nfunc helper(defaults: UserDefaults) { _ = AlphaModel(defaults: defaults) }\nlet loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n_ = "CFFIXED_USER_HOME"\n',
        (
            'let defaults = InMemoryDefaults()\n'
            '_ = { (defaults: UserDefaults) in AlphaModel(defaults: defaults) }\n'
            'let loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n'
            '_ = "CFFIXED_USER_HOME"\n'
        ),
        (
            'let model = AlphaModel(defaults: .standard, onDone: { reset(defaults: InMemoryDefaults()) })\n'
            'let loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n'
            '_ = "CFFIXED_USER_HOME"\n'
        ),
    ):
        (tests_dir / "test_alpha_frontend.py").write_text(bad_source, encoding="utf-8")
        try:
            check_module_fixture_preference_isolation(
                "alpha",
                model_file="test_alpha_frontend.py",
                model_ctor="AlphaModel",
                defaults_label="defaults",
                root=fixture,
            )
        except AssertionError:
            pass
        else:
            raise AssertionError(f"Expected strict InMemoryDefaults check to fail for:\n{bad_source}")

    good_source = (
        'let custom = InMemoryDefaults()\n'
        'let model = AlphaModel(defaults: custom as InMemoryDefaults)\n'
        'let direct = AlphaModel(services: configured,\n'
        '    // Give this model its own store.\n'
        '    defaults: InMemoryDefaults() /* fixture storage */)\n'
        'let loc = TrainerLocalizationStore(defaults: InMemoryDefaults())\n'
        '_ = "CFFIXED_USER_HOME"\n'
    )
    (tests_dir / "test_alpha_frontend.py").write_text(good_source, encoding="utf-8")
    check_module_fixture_preference_isolation(
        "alpha",
        model_file="test_alpha_frontend.py",
        model_ctor="AlphaModel",
        defaults_label="defaults",
        root=fixture,
    )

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
