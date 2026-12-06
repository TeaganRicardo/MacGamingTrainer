"""CI shadow mode keeps shared coverage and accounts for both ends of a rename."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_scope import compare_test_run, diagnostic_modules, proposed_tests, scheduled_tests
from test_platform import platform_for_test, tracked_tests

ALPHA = "tests/test_alpha.py"
BETA = "tests/test_beta.py"
SHARED = "tests/test_shared.py"
UNKNOWN = "tests/test_unknown.py"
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

    git("init", "-q")
    for module in ("alpha", "beta"):
        write(f"Modules/{module}/module.json", json.dumps({"id": module}))
        write(f"Modules/{module}/backend/code.py", "value = 1\n")
    write("app.json", json.dumps({"modules": ["alpha", "beta"]}))
    write(ALPHA, "MGT_TEST_OWNER = 'alpha'\n")
    write(BETA, "MGT_TEST_OWNER = 'beta'\n")
    write(SHARED, "pass\n")
    write(UNKNOWN, "MGT_TEST_OWNER = 'future_game'\n")
    write("tests/fixtures/shared.py", "value = 1\n")
    base = commit()

    write("Modules/alpha/backend/code.py", "value = 2\n")
    alpha_change = commit()
    assert proposed_tests(base, FULL, root)[0] == ALPHA_ONLY
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(base, root) == ["alpha"]
        assert diagnostic_modules(alpha_change, root) == ["alpha", "beta"]
    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        assert diagnostic_modules(base, root) == ["alpha", "beta"]

    write("Modules/beta/backend/code.py", "value = 2\n")
    beta_change = commit()
    assert proposed_tests(alpha_change, FULL, root)[0] == [BETA, SHARED, UNKNOWN]
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(alpha_change, root) == ["beta"]
        assert diagnostic_modules(base, root) == ["alpha", "beta"]

    write("tests/fixtures/shared.py", "value = 2\n")
    shared_change = commit()
    assert proposed_tests(base, FULL, root)[0] == FULL
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(beta_change, root) == ["alpha", "beta"]

    (root / "Modules/alpha/backend/code.py").unlink()
    module_deletion = commit()
    assert proposed_tests(shared_change, FULL, root)[0] == ALPHA_ONLY
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(shared_change, root) == ["alpha"]

    (root / ALPHA).rename(root / "tests/test_alpha_renamed.py")
    renamed = commit()
    renamed_alpha = ["tests/test_alpha_renamed.py", BETA, SHARED, UNKNOWN]
    assert proposed_tests(module_deletion, renamed_alpha, root)[0] == [renamed_alpha[0], SHARED, UNKNOWN]
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(module_deletion, root) == ["alpha"]

    (root / "tests/test_alpha_renamed.py").rename(root / "tests/fixtures/alpha.py")
    moved_to_fixture = commit()
    after_delete = [BETA, SHARED, UNKNOWN]
    assert proposed_tests(renamed, after_delete, root)[0] == after_delete
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(renamed, root) == ["alpha", "beta"]

    write(ALPHA, "MGT_TEST_OWNER = 'beta'\n")
    cross_owner_add = commit()
    assert proposed_tests(moved_to_fixture, FULL, root)[0] == FULL

    write(ALPHA, "MGT_TEST_OWNER = 'alpha'\n")
    ownership_change = commit()
    assert proposed_tests(cross_owner_add, FULL, root)[0] == FULL
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert diagnostic_modules(cross_owner_add, root) == ["alpha", "beta"]

    (root / ALPHA).unlink()
    test_deletion = commit()
    assert proposed_tests(ownership_change, after_delete, root)[0] == [SHARED, UNKNOWN]

    write(UNKNOWN, "MGT_TEST_OWNER = 'future_game'\npass\n")
    commit()
    assert proposed_tests(test_deletion, after_delete, root)[0] == after_delete

    assert proposed_tests(alpha_change, FULL, root)[0] == FULL

    before_local = git("rev-parse", "HEAD")
    alpha_local = "Modules/alpha/tests/test_local.py"
    beta_local = "Modules/beta/tests/test_local.py"
    write(alpha_local, "pass\n")
    commit()
    write(beta_local, "pass\n")
    before_module_change = commit()
    write(alpha_local, "assert True\n")
    commit()
    local_full = [alpha_local, beta_local, *after_delete]
    assert proposed_tests(before_local, local_full, root)[0] == local_full
    local_scope = [alpha_local, SHARED, UNKNOWN]
    assert proposed_tests(before_module_change, local_full, root)[0] == local_scope
    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        assert scheduled_tests(before_module_change, local_full, root) == local_full
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert scheduled_tests(before_module_change, local_full, root) == local_scope

    run = compare_test_run(local_full, local_scope, {path: "pass" for path in local_scope}, local_scope)
    assert not run["missing_from_plan"] and not run["unexpected_in_run"]

    conflicting = "Modules/alpha/tests/test_conflicting_owner.py"
    malformed = "Modules/alpha/tests/test_malformed_owner.py"
    undeclared = "Modules/unknown/tests/test_undeclared_module.py"
    write(conflicting, "MGT_TEST_OWNER = 'beta'\n")
    write(malformed, "MGT_TEST_OWNER = guest\n")
    write(undeclared, "MGT_TEST_OWNER = 'alpha'\n")
    ambiguous_base = commit()
    expanded = [*local_full, conflicting, malformed, undeclared]
    write(beta_local, "assert True\n")
    assert_beta = commit()
    assert proposed_tests(ambiguous_base, expanded, root)[0] == [
        beta_local, BETA, SHARED, UNKNOWN, conflicting, malformed, undeclared,
    ]

    for path, marker in (
        (conflicting, "MGT_TEST_OWNER = 'beta'"),
        (malformed, "MGT_TEST_OWNER = guest"),
        (undeclared, "MGT_TEST_OWNER = 'alpha'"),
    ):
        write(path, marker + "\npass\n")
        previous = assert_beta
        assert_beta = commit()
        assert proposed_tests(previous, expanded, root)[0] == expanded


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

evidence = compare_test_run(FULL, ALPHA_ONLY, {
    ALPHA: "pass", BETA: "fail", SHARED: "fail", "tests/other.py": "pass",
})
assert evidence["full"] == FULL and evidence["proposed"] == ALPHA_ONLY
assert evidence["missing_from_plan"] == [UNKNOWN]
assert evidence["unexpected_in_run"] == ["tests/other.py"]
assert evidence["failed_outside_proposal"] == [BETA]

print("ci_scope_shadow_ok")
