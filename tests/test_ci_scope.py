"""CI scoping keeps shared coverage, and App builds follow build inputs, not test ownership."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_scope import artifact_plan, compare_test_run, documentation_only, proposed_tests, scheduled_tests
from test_platform import platform_for_test, select_tests, tracked_tests

ALPHA = "Modules/alpha/tests/test_alpha.py"
BETA = "Modules/beta/tests/test_beta.py"
SHARED = "tests/test_shared.py"
# A folder without a module manifest is not a module, so its tests are shared.
UNKNOWN = "Modules/future_game/tests/test_unknown.py"
ALPHA_ONLY = [ALPHA, SHARED, UNKNOWN]
FULL = [ALPHA, BETA, SHARED, UNKNOWN]


def check_scenarios(root: Path) -> None:
    def git(*args: str) -> str:
        return subprocess.check_output(["git", "-C", root, *args], text=True).strip()

    def write(path: str, text: str) -> None:
        output = root / path
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(text)

    def commit() -> str:
        git("add", "-A")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        return git("rev-parse", "HEAD")

    def builds(base: str) -> tuple[bool, list[str]]:
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            plan = artifact_plan(base, root)
        return plan["app"], plan["diagnostics"]

    NO_BUILD = (False, [])
    FULL_BUILD = (True, ["alpha", "beta"])

    git("init", "-q")
    for module in ("alpha", "beta"):
        write(f"Modules/{module}/module.json", json.dumps({"id": module}))
        write(f"Modules/{module}/backend/code.py", "value = 1\n")
    write("app.json", json.dumps({"modules": ["alpha", "beta"]}))
    for test in FULL:
        write(test, "pass\n")
    write("tests/fixtures/shared.py", "value = 1\n")
    base = commit()

    # A change inside one module runs that module's tests and the shared ones.
    write("Modules/alpha/backend/code.py", "value = 2\n")
    alpha_change = commit()
    assert proposed_tests(base, FULL, root)[0] == ALPHA_ONLY
    assert builds(base) == (True, ["alpha"])
    assert builds(alpha_change) == FULL_BUILD, "an empty diff builds every product module"
    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        assert artifact_plan(base, root)["diagnostics"] == ["alpha", "beta"]
        assert artifact_plan(base, root)["app"] is True
        assert scheduled_tests(base, FULL, root) == FULL
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert scheduled_tests(base, FULL, root) == ALPHA_ONLY

    write(BETA, "assert True\n")
    beta_test_change = commit()
    assert proposed_tests(alpha_change, FULL, root)[0] == [BETA, SHARED, UNKNOWN]
    assert builds(alpha_change) == NO_BUILD, "a module test change builds no App"

    # Shared files, both modules at once, or a folder that is not a module run every test.
    write("tests/fixtures/shared.py", "value = 2\n")
    shared_change = commit()
    assert proposed_tests(beta_test_change, FULL, root)[0] == FULL
    assert builds(beta_test_change) == NO_BUILD, "a shared test helper builds no App"

    write("Modules/alpha/backend/code.py", "value = 3\n")
    write("Modules/beta/backend/code.py", "value = 3\n")
    mixed_change = commit()
    assert proposed_tests(shared_change, FULL, root)[0] == FULL
    assert builds(shared_change) == FULL_BUILD

    write(UNKNOWN, "assert True\n")
    unknown_change = commit()
    assert proposed_tests(mixed_change, FULL, root)[0] == FULL
    assert builds(mixed_change) == FULL_BUILD, "a folder without a manifest is an uncertain build input"

    # Each kind of module-owned test resource can change without changing discovery.
    previous = unknown_change
    for owner, expected in (("alpha", ALPHA_ONLY), ("beta", [BETA, SHARED, UNKNOWN])):
        for resource in ("fixtures/sample.json", "sample_helper.py", "sample_journey_budgets.py"):
            write(f"Modules/{owner}/tests/{resource}", "{}\n")
            current = commit()
            assert set(tracked_tests(root)) == set(FULL)
            with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
                assert scheduled_tests(previous, FULL, root) == expected, (owner, resource)
            assert builds(previous) == NO_BUILD, (owner, resource)
            with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
                assert scheduled_tests(previous, FULL, root) == FULL
                assert artifact_plan(previous, root)["diagnostics"] == ["alpha", "beta"]
            previous = current

    # Tests and build inputs are classified independently: a test in one module and
    # code in another run every test but build only the module whose code changed.
    write("Modules/alpha/tests/sample_helper.py", "changed = True\n")
    write("Modules/beta/backend/code.py", "value = 4\n")
    split_change = commit()
    assert proposed_tests(previous, FULL, root)[0] == FULL
    assert builds(previous) == (True, ["beta"])

    # Shared build inputs and documentation mixed with tests keep their own meaning.
    write("Sources/Core/Shared.swift", "// shared\n")
    write("Modules/alpha/tests/sample_helper.py", "changed = 2\n")
    shared_input = commit()
    assert builds(split_change) == FULL_BUILD
    write("docs/development/guide.md", "Documentation")
    write("tests/fixtures/shared.py", "value = 3\n")
    previous = commit()
    assert builds(shared_input) == NO_BUILD, "documentation and tests build no App"

    # Deleting or renaming inside one module stays scoped to it.
    (root / "Modules/alpha/backend/code.py").unlink()
    module_deletion = commit()
    assert proposed_tests(previous, FULL, root)[0] == ALPHA_ONLY
    assert builds(previous) == (True, ["alpha"])

    renamed = "Modules/alpha/tests/test_alpha_renamed.py"
    (root / ALPHA).rename(root / renamed)
    alpha_rename = commit()
    renamed_full = [renamed, BETA, SHARED, UNKNOWN]
    assert proposed_tests(module_deletion, renamed_full, root)[0] == [renamed, SHARED, UNKNOWN]

    # Moving a test between a module and tests/ touches a shared path.
    (root / renamed).rename(root / "tests/test_alpha_moved.py")
    commit()
    moved_full = ["tests/test_alpha_moved.py", BETA, SHARED, UNKNOWN]
    assert proposed_tests(alpha_rename, moved_full, root)[0] == moved_full
    assert builds(alpha_rename) == NO_BUILD

    # Moving code into a module's tests changes only that module's App inputs.
    write("Modules/beta/backend/fixture_data.py", "value = 1\n")
    before_move = commit()
    (root / "Modules/beta/backend/fixture_data.py").rename(root / "Modules/beta/tests/fixture_data.py")
    commit()
    assert builds(before_move) == (True, ["beta"])

    # Only known non-build documentation can skip the required lanes.
    before_docs = git("rev-parse", "HEAD")
    write("README.md", "Documentation")
    write("docs/development/guide.md", "Documentation")
    docs = commit()
    assert documentation_only(before_docs, root)
    assert not documentation_only(docs, root)
    write("Modules/alpha/backend/NOTICE.md", "Packaged license")
    packaged_doc = commit()
    assert not documentation_only(docs, root)
    (root / "Modules/alpha/backend/NOTICE.md").rename(root / "docs/development/notice.md")
    commit()
    assert not documentation_only(packaged_doc, root)
    assert not documentation_only("missing-base", root)

    run = compare_test_run(FULL, ALPHA_ONLY, {path: "pass" for path in ALPHA_ONLY}, ALPHA_ONLY)
    assert not run["missing_from_plan"] and not run["unexpected_in_run"]


with tempfile.TemporaryDirectory(prefix="mgt-ci-scope-") as temporary:
    check_scenarios(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-test-discovery-") as temporary:
    root = Path(temporary)
    local = "Modules/alpha/tests/test_local.py"
    untracked = "Modules/alpha/tests/test_untracked.py"
    shared = "tests/test_shared.py"
    for entry in (local, untracked, shared):
        path = root / entry
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('MGT_PLATFORM = "macos"\n' if entry == local else "pass\n")
    subprocess.run(["git", "-C", root, "init", "-q"], check=True)
    subprocess.run(["git", "-C", root, "add", "--", local, shared], check=True)
    assert tracked_tests(root) == [local, shared]
    assert platform_for_test(root / local) == "macos"
    assert platform_for_test(root / shared) == "linux"

    foreground = "Modules/alpha/tests/test_foreground.py"
    renamed = "tests/test_renamed_foreground.py"
    (root / foreground).write_text('MGT_PLATFORM = "macos"\nMGT_FOREGROUND = True\n')
    subprocess.run(["git", "-C", root, "add", "--", foreground], check=True)
    assert select_tests("macos", root, foreground="only") == [foreground]
    assert select_tests("macos", root, foreground="exclude") == [local]
    subprocess.run(["git", "-C", root, "mv", foreground, renamed], check=True)
    assert select_tests("macos", root, foreground="only") == [renamed]
    assert select_tests("macos", root, foreground="exclude") == [local]
    assert set(select_tests("macos", root)) == {local, renamed}

evidence = compare_test_run(FULL, ALPHA_ONLY, {
    ALPHA: "pass", BETA: "fail", SHARED: "fail", "tests/other.py": "pass",
})
assert evidence["full"] == FULL and evidence["proposed"] == ALPHA_ONLY
assert evidence["missing_from_plan"] == [UNKNOWN]
assert evidence["unexpected_in_run"] == ["tests/other.py"]
assert evidence["failed_outside_proposal"] == [BETA]

print("ci_scope_shadow_ok")
