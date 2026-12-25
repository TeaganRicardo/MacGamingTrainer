"""CI scoping keeps shared coverage, and App builds follow build inputs, not test ownership."""

import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import traceback
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from oracles.ci_scope import (
    artifact_plan as prior_artifact_plan, ci_plan as prior_ci_plan,
    documentation_only as prior_documentation_only, proposed_tests,
)
from ci_cache_fixture import check_test_cache
from ci_runner_fixture import check_required_gates, check_runners
from module_inventory import ModuleInventoryError
from oracles.test_platform import (
    estimated_seconds, native_numeric_coverage, platform_for_test, select_tests, shard, tracked_tests,
)

REPO = Path(__file__).resolve().parents[1]
ROUTER_SCRATCH = tempfile.TemporaryDirectory(prefix="mgt-native-ci-router-")
ROUTER = Path(ROUTER_SCRATCH.name) / "router"
subprocess.run([
    "swiftc", *sorted((REPO / "Tools/CIRouting").glob("*.swift")),
    *(REPO / "Tools/BuildSupport" / f"{name}.swift" for name in ("Manifest", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")),
    "-o", ROUTER,
], check=True, timeout=90)

# Synthetic repositories below retain deliberately historical Python AST
# declarations. Supply those fixture weights without changing their inputs;
# the production launcher is also compared to the old planner at the end.
LEGACY_WEIGHTS = Path(ROUTER_SCRATCH.name) / "legacy-weights.sh"
LEGACY_WEIGHTS.write_text(
    "PYTHONPATH=" + repr(os.pathsep.join((str(REPO / "Tools"), str(REPO / "tests")))) + " python3 - \"$@\" <<'PY'\n"
    "from pathlib import Path\n"
    "import json, sys\n"
    "from oracles.test_platform import estimated_seconds, select_tests\n"
    "weights = {}\n"
    "for scope in sys.argv[2:]:\n"
    "    if tests := select_tests('macos', Path.cwd(), scope=scope):\n"
    "        weights[scope] = estimated_seconds(tests)\n"
    "print(json.dumps(weights))\n"
    "PY\n",
)


def ci_plan(base: str, root: Path, *, macos: bool = False) -> dict:
    expected = prior_ci_plan(base, root, macos=macos)
    result = subprocess.run(
        [ROUTER, "--base", base, "--macos-plan" if macos else "--plan", root, LEGACY_WEIGHTS],
        capture_output=True, text=True, check=True, timeout=25,
    )
    actual = json.loads(result.stdout)
    # Swift and Python wrap OS/Git exceptions differently; all routing fields
    # and reasons for successfully classified inputs must agree.
    if "could not be determined" in expected["reason"]:
        assert "could not be determined" in actual["reason"], (base, expected, actual)
        actual["reason"] = expected["reason"]
    assert actual == expected, (base, expected, actual)
    return actual

def artifact_plan(base: str, root: Path) -> dict:
    expected = prior_artifact_plan(base, root)
    actual = json.loads(subprocess.check_output(
        [ROUTER, "--base", base, "--artifacts", root, LEGACY_WEIGHTS], text=True,
    ))
    if "could not be determined" in expected["reason"]:
        assert "could not be determined" in actual["reason"], (expected, actual)
        actual["reason"] = expected["reason"]
    assert actual == expected, (base, expected, actual)
    return actual


def documentation_only(base: str, root: Path) -> bool:
    status = subprocess.run(
        [ROUTER, "--base", base, "--documentation-only", root, LEGACY_WEIGHTS],
        check=False, capture_output=True,
    ).returncode
    assert status in (0, 1)
    actual = status == 0
    assert actual == prior_documentation_only(base, root), base
    return actual


ALPHA = "Modules/alpha/tests/test_alpha.py"
BETA = "Modules/beta/tests/test_beta.py"
SHARED = "tests/test_shared.py"
# A folder without a module manifest is not a module, so its tests are shared.
UNKNOWN = "Modules/future_game/tests/test_unknown.py"
ALPHA_ONLY = [ALPHA]
BETA_ONLY = [BETA]
CORE_ONLY = [SHARED]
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
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                "id": "alpha",
                "supportedBuild": {"referenceDirectory": "evidence/build1"},
                "appResources": [
                    {"source": "@supportedBuild/packaged.md", "destination": "packaged.md"},
                    {"source": "./tests/fixtures/packaged.json", "destination": "packaged.json"},
                ],
            }
        ),
    )
    write("Modules/alpha/evidence/build1/packaged.md", "Initial packaged resource\n")
    packaged_fixture = "Modules/alpha/tests/fixtures/packaged.json"
    write(packaged_fixture, '{"version": 1}\n')
    write("Modules/alpha/backend/code.py", "value = 1\n")
    write("Modules/beta/module.json", json.dumps({"id": "beta"}))
    write("Modules/beta/backend/code.py", "value = 1\n")
    write("app.json", json.dumps({"modules": ["alpha", "beta"]}))
    for test in FULL:
        write(test, "pass\n")
    write("tests/fixtures/shared.py", "value = 1\n")
    base = commit()

    # A change inside one module runs ONLY that module's tests and diagnostic build (no Core/sibling tests, no unified App).
    write("Modules/alpha/backend/code.py", "value = 2\n")
    alpha_change = commit()
    assert proposed_tests(base, FULL, root)[0] == ALPHA_ONLY
    assert builds(base) == (False, ["alpha"])
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        plan = ci_plan(base, root)
        assert plan == {
            "run": True,
            "scopes": ["alpha"],
            "macos_jobs": [],
            "app": False,
            "diagnostics": ["alpha"],
            "reason": plan["reason"],
        }
    assert builds(alpha_change) == FULL_BUILD, "an empty diff builds every product module"
    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        full_plan = ci_plan(base, root)
        assert full_plan["scopes"] == ["core", "alpha", "beta"]
        assert artifact_plan(base, root)["diagnostics"] == ["alpha", "beta"]
        assert artifact_plan(base, root)["app"] is True
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert ci_plan(base, root)["scopes"] == ["alpha"]

    write(BETA, 'MGT_PLATFORM = "macos"\n')
    beta_test_change = commit()
    assert proposed_tests(alpha_change, FULL, root)[0] == BETA_ONLY
    assert builds(alpha_change) == NO_BUILD, "a module test change builds no App"
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        beta_plan = ci_plan(alpha_change, root)
        assert beta_plan["scopes"] == ["beta"]
        assert beta_plan["macos_jobs"] == [{"name": "beta", "scopes": ["beta"], "shard": "1/1"}]
        assert beta_plan["app"] is False and beta_plan["diagnostics"] == []

    # Direct Core test changes run ONLY core scope and build no App.
    write(SHARED, "assert True\n")
    core_test_change = commit()
    assert proposed_tests(beta_test_change, FULL, root)[0] == CORE_ONLY
    assert builds(beta_test_change) == NO_BUILD
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        core_plan = ci_plan(beta_test_change, root)
        assert core_plan["scopes"] == ["core"]
        assert core_plan["macos_jobs"] == []

    # A shared helper that no test names runs only Core (see check_shared_inputs).
    write("tests/fixtures/shared.py", "value = 2\n")
    shared_change = commit()
    assert proposed_tests(core_test_change, FULL, root)[0] == CORE_ONLY
    assert builds(core_test_change) == NO_BUILD, "a shared test helper builds no App"

    # Mixed module build inputs run both module scopes (no core) and full App build.
    write("Modules/alpha/backend/code.py", "value = 3\n")
    write("Modules/beta/backend/code.py", "value = 3\n")
    mixed_change = commit()
    assert proposed_tests(shared_change, FULL, root)[0] == [ALPHA, BETA]
    assert builds(shared_change) == FULL_BUILD

    write(UNKNOWN, "assert True\n")
    unknown_change = commit()
    assert proposed_tests(mixed_change, FULL, root)[0] == FULL
    assert builds(mixed_change) == FULL_BUILD, "a folder without a manifest is an uncertain build input"

    # Swift worker sources follow the same ownership as Python backend sources.
    write("Modules/alpha/worker/Adapter.swift", "struct Adapter {}\n")
    worker_change = commit()
    assert proposed_tests(unknown_change, FULL, root)[0] == ALPHA_ONLY
    write("Sources/Backend/WorkerRouter.swift", "struct WorkerRouter {}\n")
    previous = commit()
    assert proposed_tests(worker_change, FULL, root)[0] == FULL

    # Each kind of module-owned test resource stays isolated to that single module.
    for owner, expected in (("alpha", ALPHA_ONLY), ("beta", BETA_ONLY)):
        for resource in ("fixtures/sample.json", "sample_helper.py", "sample_journey_budgets.py", "swiftpm-test-contracts.json"):
            write(f"Modules/{owner}/tests/{resource}", "{}\n")
            current = commit()
            assert set(tracked_tests(root)) == set(FULL)
            with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
                assert proposed_tests(previous, FULL, root)[0] == expected, (owner, resource)
                if resource == "swiftpm-test-contracts.json":
                    route = ci_plan(previous, root)
                    assert route["scopes"] == [owner] and not route["app"] and not route["diagnostics"]
            assert builds(previous) == NO_BUILD, (owner, resource)
            with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
                assert ci_plan(previous, root)["scopes"] == ["core", "alpha", "beta"]
                assert artifact_plan(previous, root)["diagnostics"] == ["alpha", "beta"]
            previous = current

    # Test change in alpha + build input in beta run [alpha, beta] tests (no core) and build only beta's diagnostic App.
    write("Modules/alpha/tests/sample_helper.py", "changed = True\n")
    write("Modules/beta/backend/code.py", "value = 4\n")
    split_change = commit()
    assert proposed_tests(previous, FULL, root)[0] == [ALPHA, BETA]
    assert builds(previous) == (False, ["beta"])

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
    assert builds(previous) == (False, ["alpha"])

    renamed = "Modules/alpha/tests/test_alpha_renamed.py"
    (root / ALPHA).rename(root / renamed)
    alpha_rename = commit()
    renamed_full = [renamed, BETA, SHARED, UNKNOWN]
    assert proposed_tests(module_deletion, renamed_full, root)[0] == [renamed]

    # Moving a test between a module and tests/ touches a shared helper path (dir rename) -> alpha + core via move?
    # Note: moving Modules/alpha/tests/... -> tests/test_alpha_moved.py has one path in alpha and one direct Core test!
    (root / renamed).rename(root / "tests/test_alpha_moved.py")
    commit()
    moved_full = ["tests/test_alpha_moved.py", BETA, SHARED, UNKNOWN]
    assert proposed_tests(alpha_rename, moved_full, root)[0] == ["tests/test_alpha_moved.py", SHARED]
    assert builds(alpha_rename) == NO_BUILD

    # Moving code into a module's tests changes only that module's diagnostic App input.
    write("Modules/beta/backend/fixture_data.py", "value = 1\n")
    before_move = commit()
    (root / "Modules/beta/backend/fixture_data.py").rename(root / "Modules/beta/tests/fixture_data.py")
    commit()
    assert builds(before_move) == (False, ["beta"])

    # Known non-build docs and non-packaged evidence markdown skip CI; packaged evidence markdown and backend docs do not.
    before_docs = git("rev-parse", "HEAD")
    write("README.md", "Documentation")
    write("docs/development/guide.md", "Documentation")
    write("Modules/alpha/evidence/notes.md", "Research notes")
    docs = commit()
    assert documentation_only(before_docs, root)
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert ci_plan(before_docs, root)["run"] is False
    assert not documentation_only(docs, root)
    write("Modules/alpha/evidence/build1/packaged.md", "Packaged resource doc")
    packaged_evidence = commit()
    assert not documentation_only(docs, root)
    write("Modules/alpha/backend/NOTICE.md", "Packaged license")
    packaged_doc = commit()
    assert not documentation_only(packaged_evidence, root)
    (root / "Modules/alpha/backend/NOTICE.md").rename(root / "docs/development/notice.md")
    commit()
    assert not documentation_only(packaged_doc, root)
    assert not documentation_only("missing-base", root)

    # An explicitly packaged file remains a build input under the module's tests directory.
    before_packaged_fixture = git("rev-parse", "HEAD")
    write(packaged_fixture, '{"version": 2}\n')
    edited_packaged_fixture = commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        fixture_plan = ci_plan(before_packaged_fixture, root)
    assert fixture_plan["run"] and fixture_plan["scopes"] == ["alpha"]
    assert (fixture_plan["app"], fixture_plan["diagnostics"]) == (False, ["alpha"])

    (root / packaged_fixture).unlink()
    commit()
    assert builds(edited_packaged_fixture) == (False, ["alpha"])

    # Deleting a packager-normalized resource (`./evidence/...`) or leaving an unresolvable
    # `appResources` declaration must not be classified as documentation-only.
    before_dot_resource = git("rev-parse", "HEAD")
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                "id": "alpha",
                "supportedBuild": {"referenceDirectory": "evidence/build1"},
                "appResources": [
                    {"source": "@supportedBuild/packaged.md", "destination": "packaged.md"},
                    {"source": "./evidence/packaged_dot.md", "destination": "packaged_dot.md"},
                ],
            }
        ),
    )
    write("Modules/alpha/evidence/packaged_dot.md", "Packaged dot resource")
    added_dot_resource = commit()
    (root / "Modules/alpha/evidence/packaged_dot.md").unlink()
    commit()
    assert not documentation_only(added_dot_resource, root)
    assert builds(added_dot_resource) == (False, ["alpha"])
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        dot_plan = ci_plan(added_dot_resource, root)
        assert dot_plan["run"] is True and dot_plan["scopes"] == ["alpha"]

    before_bad_manifest = git("rev-parse", "HEAD")
    write(
        "Modules/beta/module.json",
        json.dumps({"id": "beta", "appResources": [{"source": "@supportedBuild/bad.md", "destination": "bad.md"}]}),
    )
    bad_manifest = commit()
    write("Modules/beta/evidence/notes.md", "Unrelated note")
    commit()
    assert not documentation_only(bad_manifest, root)

    # Editing or deleting the resolved target of an in-module symlinked packaged resource
    # (`evidence/packaged-notes.md -> save_editor.md`) must stay a module build input.
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                "id": "alpha",
                "supportedBuild": {"referenceDirectory": "evidence/build1"},
                "appResources": [
                    {"source": "@supportedBuild/packaged.md", "destination": "packaged.md"},
                    {"source": "evidence/packaged-notes.md", "destination": "packaged-notes.md"},
                ],
            }
        ),
    )
    write("Modules/alpha/evidence/save_editor.md", "Save editor notes v1\n")
    symlink_path = root / "Modules/alpha/evidence/packaged-notes.md"
    symlink_path.symlink_to("save_editor.md")
    added_symlink = commit()
    write("Modules/alpha/evidence/save_editor.md", "Save editor notes v2\n")
    commit()
    assert not documentation_only(added_symlink, root)
    assert builds(added_symlink) == (False, ["alpha"])
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        symlink_edit_plan = ci_plan(added_symlink, root)
        assert symlink_edit_plan["run"] is True and symlink_edit_plan["scopes"] == ["alpha"]
    before_delete_target = git("rev-parse", "HEAD")
    (root / "Modules/alpha/evidence/save_editor.md").unlink()
    commit()
    assert not documentation_only(before_delete_target, root)
    assert builds(before_delete_target) == (False, ["alpha"])
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        symlink_delete_plan = ci_plan(before_delete_target, root)
        assert symlink_delete_plan["run"] is True and symlink_delete_plan["scopes"] == ["alpha"]

    # Changing an intermediate link changes the packaged resource without editing its endpoints.
    write("Modules/alpha/evidence/save_editor.md", "Save editor notes\n")
    write("Modules/alpha/evidence/alternate.md", "Alternate save editor notes\n")
    intermediate = symlink_path.with_name("active-notes.md")
    intermediate.symlink_to("save_editor.md")
    symlink_path.unlink()
    symlink_path.symlink_to(intermediate.name)
    before_retarget = commit()
    intermediate.unlink()
    intermediate.symlink_to("alternate.md")
    commit()

    assert not documentation_only(before_retarget, root)
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        retarget_plan = ci_plan(before_retarget, root)
    assert retarget_plan["run"] and retarget_plan["scopes"] == ["core", "alpha", "beta"]
    assert (retarget_plan["app"], retarget_plan["diagnostics"]) == FULL_BUILD

    symlink_path.unlink()
    intermediate.unlink()

    # Restore valid beta manifest before subsequent checks.
    write("Modules/beta/module.json", json.dumps({"id": "beta"}))
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                "id": "alpha",
                "supportedBuild": {"referenceDirectory": "evidence/build1"},
                "appResources": [{"source": "@supportedBuild/packaged.md", "destination": "packaged.md"}],
            }
        ),
    )
    write("Modules/alpha/evidence/build1/packaged.md", "Initial packaged resource\n")
    before_docs = commit()
    assert before_dot_resource != before_bad_manifest and before_docs

    # Lane grouping packs light multi-scope runs onto 1 runner and heavy runs across at most 2.
    write("tests/test_core_mac.py", 'MGT_PLATFORM = "macos"\n')
    write("Modules/alpha/tests/test_alpha_mac.py", 'MGT_PLATFORM = "macos"\n')
    write("Modules/beta/tests/test_beta_mac.py", 'MGT_PLATFORM = "macos"\n')
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        light_plan = ci_plan("HEAD", root, macos=True)
        assert light_plan["macos_jobs"] == [
            {"name": "core+alpha+beta", "scopes": ["core", "alpha", "beta"], "shard": "1/1"}
        ]
        weights = {
            "tests/test_core_mac.py": 200,
            "Modules/alpha/tests/test_alpha_mac.py": 500,
            "Modules/beta/tests/test_beta_mac.py": 400,
        }
        with patch("oracles.ci_scope.test_platform.estimated_seconds", side_effect=lambda tests: weights[tests[-1]]):
            balanced_plan = prior_ci_plan("HEAD", root, macos=True)
            assert balanced_plan["macos_jobs"] == [
                {"name": "core+beta", "scopes": ["core", "beta"], "shard": "1/1"},
                {"name": "alpha", "scopes": ["alpha"], "shard": "1/1"},
            ]

    # Pure Linux CI/docs changes never book a Mac, but mixed changes still cover their owner.
    prior = git("rev-parse", "HEAD")
    write(".github/workflows/linux-contracts.yml", "name: Linux\n")
    write("Tools/run_linux_checks.sh", "true\n")
    write("docs/illustrations/guide.svg", "<svg/>\n")
    linux_change = commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0", "GITHUB_EVENT_NAME": "pull_request"}):
        assert not ci_plan(prior, root, macos=True)["run"]
        assert ci_plan(prior, root)["run"], "Linux must still select its checks"
        write("Modules/alpha/backend/code.py", "value = 3\n")
        commit()
        scoped = ci_plan(prior, root, macos=True)
        assert scoped["scopes"] == ["alpha"] and scoped["diagnostics"] == ["alpha"] and not scoped["app"]
        write(".github/workflows/build2-macos.yml", "name: Build 2 macOS\n")
        commit()
        unified = ci_plan(linux_change, root, macos=True)
        assert unified["app"] and unified["diagnostics"] == [] and unified["scopes"] == ["core", "alpha", "beta"]
        prior_wrapper = git("rev-parse", "HEAD")
        write("build.sh", "echo package\n")
        commit()
        wrapper = ci_plan(prior_wrapper, root, macos=True)
        assert wrapper["app"] and wrapper["diagnostics"] == ["alpha", "beta"]
        assert wrapper["scopes"] == ["core", "alpha", "beta"]
    with patch.dict(os.environ, {"MGT_CI_FULL": "0", "GITHUB_EVENT_NAME": "push"}):
        assert ci_plan(linux_change, root, macos=True)["diagnostics"] == ["alpha", "beta"]
    for event in ("pull_request", "workflow_dispatch", "schedule"):
        with patch.dict(os.environ, {"MGT_CI_FULL": "1", "GITHUB_EVENT_NAME": event}):
            plan = ci_plan("HEAD", root, macos=True)
            assert plan["app"] and plan["diagnostics"] == ["alpha", "beta"]
            assert plan["scopes"] == ["core", "alpha", "beta"]

    # Shared reference docs stay cheap, but cannot reintroduce a forbidden game root.
    shared_reference = git("rev-parse", "HEAD")
    write("docs/reference/core/guide.md", "Shared reference")
    before_misplaced = commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0", "GITHUB_EVENT_NAME": "pull_request"}):
        assert not ci_plan(shared_reference, root)["run"]
        assert not ci_plan(shared_reference, root, macos=True)["run"]
        write("docs/reference/alpha/guide.md", "Misplaced game reference")
        misplaced = commit()
        try:
            ci_plan(before_misplaced, root)
        except ModuleInventoryError as error:
            assert "docs/reference/alpha" in str(error)
        else:
            raise AssertionError("docs-only CI accepted a forbidden game reference directory")
        assert not ci_plan(before_misplaced, root, macos=True)["run"]
        git("rm", "-q", "docs/reference/alpha/guide.md")
        commit()
        assert not ci_plan(misplaced, root)["run"], "removing a misplaced document needs no test runner"


def check_linux_only_test_scoping(root: Path) -> None:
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
    manifest = "Modules/alpha/module.json"
    alpha_linux_2 = "Modules/alpha/tests/test_alpha_extra.py"
    alpha_mac = "Modules/alpha/tests/test_alpha_macos.py"
    beta_mac = "Modules/beta/tests/test_beta_macos.py"
    core_linux = "tests/test_core_linux.py"
    core_mac = "tests/test_core_macos.py"
    write(manifest, '{"id":"alpha"}')
    write("Modules/beta/module.json", '{"id":"beta"}')
    write("app.json", '{"modules":["alpha","beta"]}')
    write(ALPHA, "assert True\n")
    write(alpha_linux_2, "import test_alpha\n")
    write(alpha_mac, 'MGT_PLATFORM = "macos"\n')
    write(BETA, "assert True\n")
    write(beta_mac, 'MGT_PLATFORM = "macos"\n')
    write(core_linux, "assert True\n")
    write(core_mac, 'MGT_PLATFORM = "macos"\n')
    base = commit()

    # Pure Linux test edits (single module, core, transitive Linux consumer, or newly added Linux test) skip macOS.
    write(ALPHA, "assert 1 == 1\n")
    write(core_linux, "assert 2 == 2\n")
    write("tests/test_added_linux.py", "assert 3 == 3\n")
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        mac = ci_plan(base, root, macos=True)
        linux = ci_plan(base, root, macos=False)
        assert mac["run"] is False and mac["macos_jobs"] == []
        assert linux["run"] is True and linux["scopes"] == ["core", "alpha"]

    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        assert ci_plan(base, root, macos=True)["run"] is True

    # Historical blob deduplication must not collapse distinct candidate paths.
    # Both files share the same base blob; one is executable, and the other
    # disappears from HEAD. Only the Mac consumer of the surviving file matters.
    git("checkout", "-q", "--detach", base)
    retained = "tests/test_batched_history_retained.py"
    removed = "tests/test_batched_history_removed.py"
    write(retained, "assert True  # one shared Git blob\n")
    write(removed, "assert True  # one shared Git blob\n")
    (root / retained).chmod(0o755)
    write(alpha_mac, 'MGT_PLATFORM = "macos"\nimport test_batched_history_retained\n')
    batch_base = commit()
    assert git("rev-parse", f"{batch_base}:{retained}") == git("rev-parse", f"{batch_base}:{removed}")
    write(retained, "assert True  # changed and visible to alpha macOS\n")
    git("rm", "-q", removed)
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        batch_plan = ci_plan(batch_base, root, macos=True)
        assert batch_plan["scopes"] == ["core", "alpha"]
        assert batch_plan["reason"].endswith("excluded 1 Linux-only test(s); only tests or non-build documentation changed")

    # Mixed PR: Linux-only test in alpha + backend change in beta schedules macOS ONLY for beta.
    git("checkout", "-q", "--detach", base)
    write(ALPHA, "assert 1 == 1\n")
    write("Modules/beta/backend/code.py", "x = 1\n")
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        mixed = ci_plan(base, root, macos=True)
        assert mixed["scopes"] == ["beta"]
        assert mixed["diagnostics"] == ["beta"]
        assert mixed["macos_jobs"] == [{"name": "beta", "scopes": ["beta"], "shard": "1/1"}]

    # Flipping MGT_PLATFORM in either direction retains macOS.
    for before_src, after_src in (
        ("assert True  # before\n", 'MGT_PLATFORM = "macos"\n'),
        ('MGT_PLATFORM = "macos"\n', "assert True\n"),
        ('(MGT_PLATFORM) = "macos"\n', "pass\n"),
        ('((MGT_PLATFORM)) = ("macos")\n', "pass\n"),
        ("x =\n", "pass\n"),
    ):
        git("checkout", "-q", "--detach", base)
        write(ALPHA, before_src)
        flip_base = commit()
        write(ALPHA, after_src)
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            flip_plan = ci_plan(flip_base, root, macos=True)
            assert flip_plan["run"] is True and flip_plan["scopes"] == ["alpha"]

    # Direct or transitive macOS test consumers retain macOS on the consuming scopes.
    git("checkout", "-q", "--detach", base)
    write(beta_mac, 'MGT_PLATFORM = "macos"\nimport test_alpha_extra\n')
    consumer_base = commit()
    write(ALPHA, "assert 4 == 4\n")
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        consumer_plan = ci_plan(consumer_base, root, macos=True)
        assert consumer_plan["run"] is True and consumer_plan["scopes"] == ["alpha", "beta"]

    # A non-test consumer (tool/workflow) fails closed to full suite.
    git("checkout", "-q", "--detach", base)
    write("Tools/runner.py", "import test_alpha\n")
    tool_base = commit()
    write(ALPHA, "assert 5 == 5\n")
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        tool_plan = ci_plan(tool_base, root, macos=True)
        assert tool_plan["run"] is True and tool_plan["scopes"] == ["core", "alpha", "beta"]

    # Packaged test entrypoints still run macOS and build their owner diagnostic App.
    git("checkout", "-q", "--detach", base)
    write(manifest, json.dumps({"id": "alpha", "appResources": [
        {"source": "tests/test_alpha.py", "destination": "test_alpha.py"},
    ]}))
    pkg_base = commit()
    write(ALPHA, "assert 6 == 6\n")
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        pkg_plan = ci_plan(pkg_base, root, macos=True)
        assert pkg_plan["run"] is True and pkg_plan["diagnostics"] == ["alpha"]


def check_shared_inputs(root: Path) -> None:
    ALL = ["core", "alpha", "beta"]
    MAC = 'MGT_PLATFORM = "macos"\n'
    HEADER = "from pathlib import Path\nimport sys\nROOT = Path(__file__).resolve().parents[3]\n"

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

    def plan_after(*changes: tuple[str, str], setup: tuple[tuple[str, str], ...] = (), full: str = "0") -> dict:
        """Plan a commit of these edits on the base, after committing any setup there first."""
        git("checkout", "-q", "--detach", base)
        for path, text in setup:
            write(path, text)
        start = commit() if setup else base
        for path, text in changes:
            write(path, text)
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": full}):
            return ci_plan(start, root)

    git("init", "-q")
    write("Modules/alpha/module.json", json.dumps({"id": "alpha"}))
    write("Modules/beta/module.json", json.dumps({"id": "beta"}))
    write("app.json", json.dumps({"modules": ["alpha", "beta"]}))
    write("tests/test_core.py", MAC + "from core_helper import value\n")
    write("tests/core_helper.py", "value = 1\n")
    write("tests/alpha_helper.py", "from indirect import value\n")
    write("tests/indirect.py", "value = 1\n")
    write("tests/fixtures/kit/Thing.swift", "struct Thing {}\n")
    write("tests/fixtures/kit/Other.swift", "struct Other {}\n")
    # sys.path entries for tests/ do not reach a file by themselves.
    write("Modules/alpha/tests/test_alpha.py", MAC + HEADER + 'sys.path.insert(0, str(ROOT / "tests"))\n'
          "from alpha_helper import value\n")
    write("Modules/beta/tests/test_beta.py", MAC + HEADER + 'sys.path[:0] = [\n    str(ROOT / "tests"),\n]\n'
          'SOURCES = [ROOT / "tests/fixtures/kit/Thing.swift"]\n'
          'OWN = ROOT / "Modules" / "beta" / "tests"\n')
    write("docs/guide.md", "tests/core_helper.py and alpha_helper are documented here.\n")
    base = commit()

    def scopes(*changes: tuple[str, str], setup: tuple[tuple[str, str], ...] = ()) -> list[str]:
        plan = plan_after(*changes, setup=setup)
        assert [scope for job in plan["macos_jobs"] for scope in job["scopes"]] == plan["scopes"], plan
        assert not plan["app"] and not plan["diagnostics"], plan
        return plan["scopes"]

    # A helper only Core uses runs only Core; markdown that names it is not a user.
    assert scopes(("tests/core_helper.py", "value = 2\n")) == ["core"]
    # A helper a module test imports runs that module with Core, also through another helper.
    assert scopes(("tests/alpha_helper.py", "from indirect import value as other\n")) == ["core", "alpha"]
    assert scopes(("tests/indirect.py", "value = 2\n")) == ["core", "alpha"]
    # A fixture named by path runs the module that names it; a sibling it does not name does not.
    assert scopes(("tests/fixtures/kit/Thing.swift", "struct Thing { let x = 1 }\n")) == ["core", "beta"]
    assert scopes(("tests/fixtures/kit/Other.swift", "struct Other { let x = 1 }\n")) == ["core"]
    # A new helper no test names yet runs only Core.
    assert scopes(("tests/fixtures/new_case.py", "value = 1\n")) == ["core"]

    # A directory a module test names reaches every file in it, in any spelling.
    other = ("tests/fixtures/kit/Other.swift", "struct Other { let x = 1 }\n")
    helper = ("tests/core_helper.py", "value = 2\n")
    for listing, change in (
        ('KIT = ROOT / "tests/fixtures/kit"\n', other),
        ('KIT = ROOT / "tests" / "fixtures" / "kit"\n', other),
        ('HELPERS = (ROOT / "tests").glob("*.py")\n', helper),
        ('HELPERS = sorted(Path(__file__).resolve().parents[3].joinpath("tests").iterdir())\n', helper),
        ('subprocess.run(["probe", str(ROOT / "tests")])\n', helper),
    ):
        beta = (("Modules/beta/tests/test_beta.py", MAC + HEADER + listing),)
        assert scopes(change, setup=beta) == ["core", "beta"], listing

    # Source facts must distinguish an actual path from formatting and
    # retain a dependency if an expression doesn't prove a sibling directory.
    snippets = (
        ('label = f"{result.testsRun} tests"\n', ["core"]),
        ('path = f"{ROOT}/tests"\n', ["core", "beta"]),
        ('folder = PREFIX + ROOT / "Modules"\npath = folder / "tests"\n', ["core", "beta"]),
        ('folder = ROOT / "Modules" / selected["id"]\npath = folder / "tests"\n', ["core"]),
    )
    for source, expected in snippets:
        beta = (("Modules/beta/tests/test_beta.py", MAC + HEADER + source),)
        assert scopes(helper, setup=beta) == expected, source

    # Anything that cannot be traced to test code runs every scope.
    unresolved = {
        "a workflow names it": ((".github/workflows/ci.yml", "run: python3 tests/core_helper.py\n"), helper),
        "a tool names it": (("Tools/runner.py", "import core_helper\n"), helper),
        "an unknown module folder names it": (("Modules/future/tests/test_future.py", "import core_helper\n"), helper),
        "Python loads it unnamed": ((), ("tests/conftest.py", "value = 1\n")),
        "it has no name to search for": ((), ("tests/fixtures/.marker", "x\n")),
    }
    for case, (setup, change) in unresolved.items():
        plan = plan_after(change, setup=(setup,) if setup else ())
        assert plan["scopes"] == ALL and [s for job in plan["macos_jobs"] for s in job["scopes"]] == ALL, (case, plan)
        assert "full suite because" in plan["reason"], (case, plan)

    # Nightly, manual and full-ci runs keep every scope.
    plan = plan_after(("tests/core_helper.py", "value = 2\n"), full="1")
    assert plan["scopes"] == ALL and plan["reason"].startswith("full run"), plan



def check_macos_offline_slot(root: Path) -> None:
    tools = root / "Tools"
    tools.mkdir()
    runner = tools / "run_macos_checks.sh"
    runner.write_bytes((Path(__file__).resolve().parents[1] / "Tools" / runner.name).read_bytes())
    (tools / "test_platform.sh").write_text(
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    printf "tests/test_core_percent_fields.py\\tprobe.test\\tprobe_complete\\n" ;;\n'
        '  *) cat "$SLOT_PLAN" ;;\n'
        'esac\n'
    )
    foreground = "tests/probe_foreground"
    plan = [
        foreground + "_first.py",
        "tests/test_backend_request_outcomes.py",
        "tests/test_core_percent_fields.py",
        "tests/test_delivered_archive_macos.py",
        foreground + "_last.py",
    ]
    fixture = """
import fcntl
import os
from pathlib import Path
import time

state = Path(os.environ["SLOT_STATE"])
name = Path(__file__).name
offline = name in {"test_backend_request_outcomes.py", "test_delivered_archive_macos.py"}
assert os.environ["MGT_MACOS_TEST_PATH"] == "tests/" + name
overlap = os.environ["SLOT_OVERLAP"] == "1"
home = Path(os.environ["HOME"])
tmp = Path(os.environ["TMPDIR"])
assert home == tmp / "home"
assert tmp.name.startswith("offline.") == (overlap and offline)
with (state / name).open("a") as receipt:
    receipt.write(str(tmp) + "\\n")

def mark(tag):
    (state / tag).touch()

def wait_for(tag):
    deadline = time.monotonic() + 6
    while not (state / tag).exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert (state / tag).exists(), tag

with (state / ("offline-lock" if offline else "foreground-lock")).open("a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if name == "probe_foreground_first.py":
        mark("native-started")
        if overlap:
            wait_for("offline-completed")
        mark("native-first-done")
    elif name == "test_backend_request_outcomes.py":
        if overlap:
            wait_for("native-started")
        mark("offline-completed")
        if os.environ["SLOT_FAILURE"] == "offline":
            raise SystemExit(7)
    elif name == "test_core_percent_fields.py":
        wait_for("native-first-done")
        if os.environ["SLOT_FAILURE"] != "native":
            print("macos_fixture_watchdog_done journey=probe.test profile=local budget=1s "
                  "elapsed=0.1s returncode=0 native_completion=probe_complete")
        mark("native-numeric-done")
    elif name == "probe_foreground_last.py":
        wait_for("native-numeric-done")
"""
    (root / "tests").mkdir()
    for test in plan:
        (root / test).write_text(fixture)
    index = root / "plan"
    for trial, overlap, failure, entries in (
        ("serial", False, "", plan),
        ("overlap", True, "", plan),
        ("bad-offline", True, "offline", plan),
        ("missing-numeric-marker", True, "native", plan),
        ("empty", True, "", []),
    ):
        state = root / trial
        state.mkdir()
        index.write_text("".join(test + "\n" for test in entries))
        args = ["bash", str(runner), "--scope", "core"]
        if overlap:
            args.append("--overlap-offline")
        result = subprocess.run(
            args, cwd=root, text=True, capture_output=True, timeout=25,
            env={**os.environ, "SLOT_STATE": str(state), "SLOT_PLAN": str(index),
                 "SLOT_OVERLAP": str(int(overlap)), "SLOT_FAILURE": failure,
                 "GITHUB_STEP_SUMMARY": str(state / "summary")},
        )
        output = result.stdout + result.stderr
        assert result.returncode == bool(failure), output
        paths = {}
        for test in entries:
            receipts = (state / Path(test).name).read_text().splitlines()
            assert len(receipts) == 1, (trial, test, receipts)
            paths[test] = receipts[0]
        if overlap and entries:
            assert paths[plan[1]] != paths[plan[3]]
            assert "macOS offline slot (core, shard 1/1): 2 isolated test(s)." in output, output
        assert f"executed {len(entries)} of {len(entries)} scheduled" in output, output
        if failure:
            assert f"FAILED: {plan[1 if failure == 'offline' else 2]}" in output, output
        else:
            assert "macos_checks_ok" in output, output


def check_native_speed_preview_routing(root: Path) -> None:
    def write(path, source):
        file = root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(source)

    def git(*args):
        return subprocess.check_output(["git", "-C", root, *args], text=True).strip()

    def commit():
        git("add", "-A")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture")
        return git("rev-parse", "HEAD")

    git("init", "-q")
    write("app.json", '{"modules":["alpha","beta"]}')
    for game in ("alpha", "beta"):
        write(f"Modules/{game}/module.json", json.dumps({
            "id": game, "frontend": {"sourceDirectory": "frontend"},
            "appResources": [{"source": "data/catalog.json", "destination": "data/catalog.json"}],
        }))
        write(f"Modules/{game}/data/catalog.json", "{}")
        write(f"Modules/{game}/tests/test_model.py", '# mgt-test: macos\n')
    write("tests/test_core_model.py", "# mgt-test: macos\n")
    write("tests/native_speed_preview/fixture_scenarios.json", '[{"module":"alpha","worker":"test_peer.py"}]')
    # Even a Linux-only reusable peer must trigger the independent preview
    # when scenario metadata selects it.
    write("Modules/alpha/tests/test_peer.py", "pass\n")
    base = commit()

    def plan(previous, *, full=False, mode="--native-preview-plan"):
        with patch.dict(os.environ, {"MGT_CI_FULL": "1" if full else "0"}):
            return json.loads(subprocess.check_output(
                [ROUTER, "--base", previous, mode, root, LEGACY_WEIGHTS], text=True,
            ))

    cases = [
        ("Sources/Core/Slider.swift", "class Slider {}", True),
        ("Modules/alpha/frontend/Speed.swift", "class Speed {}", True),
        ("Modules/beta/frontend/Speed.swift", "class Speed {}", False),
        ("Modules/alpha/tests/test_peer.py", "print('changed preview peer')\n", True),
        ("Modules/alpha/tests/test_unrelated.py", "pass\n", False),
        ("Modules/alpha/data/catalog.json", '{"new":1}', True),
        ("Modules/alpha/worker/Unrelated.swift", "class Worker {}", False),
        ("tests/fixtures/swift/NativeAccessibility.swift", "struct Probe {}", True),
        ("Tools/BindingGenerator/Renderer.swift", "enum Renderer {}", True),
        ("Tools/BuildSupport/BuildIO.swift", "enum IO {}", True),
        ("Tools/BuildSupport/ModuleManifestContract.swift", "enum Contract {}", True),
        (".github/actions/macos-python/action.yml", "name: pinned Python", True),
        ("Tools/python_runtime.json", "{}", True),
        ("Tools/ci_prerequisites/python.sh", "#!/bin/bash\ntrue\n", True),
        ("Tools/BuildSupport/Signing.swift", "enum Signing {}", False),
        ("Tools/CIRouting/PreviewInputs.swift", "struct Routing {}", True),
        ("Tools/CIRouting/main.swift", "struct Plan {}", True),
        ("Tools/ci_scope.sh", "#!/bin/bash\ntrue\n", True),
        (".github/workflows/native-speed-preview.yml", "name: Native speed previews", True),
        (".github/workflows/build2-macos.yml", "name: Build 2 macOS", False),
        ("tests/native_speed_preview/HostedSpeedPreview.swift", "struct Preview {}", True),
        ("docs/guide.md", "Documentation only", False),
    ]
    for path, source, required in cases:
        write(path, source)
        head = commit()
        route = plan(base)
        assert route["run"] is required and set(route) == {"run", "reason"}, (path, route)
        if path.startswith("tests/native_speed_preview/") or path == ".github/workflows/native-speed-preview.yml":
            regular = plan(base, mode="--macos-plan")
            assert not regular["run"] and not regular["app"] and regular["macos_jobs"] == [], (path, regular)
        if path == "Modules/beta/frontend/Speed.swift":
            assert plan(base, mode="--macos-plan")["scopes"] == ["beta"]
        base = head

    # A mixed change still gives the normal lane its actual module owner,
    # without forcing an additional Core lane to host the preview.
    write("tests/native_speed_preview/HostedSpeedPreview.swift", "struct ChangedPreview {}")
    write("Modules/beta/frontend/Speed.swift", "class ChangedSpeed {}")
    head = commit()
    assert plan(base)["run"]
    regular = plan(base, mode="--macos-plan")
    assert regular["scopes"] == ["beta"] and regular["diagnostics"] == ["beta"], regular

    assert plan(head, full=True)["run"]
    assert not plan(head)["run"]
    assert plan("missing-base")["run"]
    # Missing or malformed scenario metadata is not an unselected check.
    write("tests/native_speed_preview/fixture_scenarios.json", "not-json")
    malformed = commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        args = [ROUTER, "--base", head, "--native-preview-plan", root, LEGACY_WEIGHTS]
        assert subprocess.run(args, capture_output=True).returncode != 0
        (root / "tests/native_speed_preview/fixture_scenarios.json").unlink()
        commit()
        args[2] = malformed
        assert subprocess.run(args, capture_output=True).returncode != 0
    print("native_speed_preview_routing_ok")


def check_native_preview_deployment(work: Path) -> None:
    # Exercise the real native staging tools, not a hard-coded deployment
    # constant or a macOS/Xcode build. This remains a Linux-side contract.
    preview = REPO / "tests/native_speed_preview"
    declarations = [
        REPO / "Tools/BuildSupport" / f"{name}.swift"
        for name in ("Manifest", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")
    ]
    bindings, prepare = work / "bindings", work / "prepare"
    subprocess.run([
        "swiftc", *declarations, REPO / "Tools/BuildSupport/BuildManifest.swift",
        *sorted((REPO / "Tools/BindingGenerator").glob("*.swift")), "-o", bindings,
    ], check=True, timeout=120)
    subprocess.run([
        "swiftc", *declarations, REPO / "Tools/BuildSupport/BuildIO.swift",
        preview / "prepare_workbench.swift", "-o", prepare,
    ], check=True, timeout=120)
    staged = work / "fixture"
    staged.mkdir()
    subprocess.run([prepare, REPO, staged, bindings], check=True, timeout=120)
    subprocess.run(["swift", preview / "prepare_project.swift", staged, sys.executable], check=True, timeout=60)
    scenarios = json.loads((preview / "fixture_scenarios.json").read_text())
    floors = [json.loads((REPO / "app.json").read_text())["minimumMacOS"]]
    floors.extend(json.loads((REPO / f"Modules/{row['module']}/module.json").read_text())["frontend"]["minimumMacOS"]
                  for row in scenarios)
    minimum = max(floors, key=lambda value: tuple(map(int, value.split("."))))
    plist = plistlib.loads((staged / "WorkbenchPreview.app/Contents/Info.plist").read_bytes())
    package = (staged / "staged-workbench/MacGamingTrainer/Package.swift").read_text()
    project = (staged / "NativeSpeedPreview.xcodeproj/project.pbxproj").read_text()
    assert plist["LSMinimumSystemVersion"] == minimum
    assert f'.macOS("{minimum}")' in package
    assert re.findall(r'MACOSX_DEPLOYMENT_TARGET = "([^"]+)"', project) == [minimum] * 3
    assert "__MGT_PREVIEW_MINIMUM_MACOS__" not in project
    print("native_preview_deployment_ok", minimum)


# Keep the existing scenarios running and make both failures diagnosable if
# the new group and an existing group fail in the same invocation.
shared_inputs_failed = False
try:
    with tempfile.TemporaryDirectory(prefix="mgt-ci-shared-inputs-") as temporary:
        check_shared_inputs(Path(temporary))
except Exception:
    shared_inputs_failed = True
    traceback.print_exc()
else:
    print("ci_scope_shared_inputs_ok")


with tempfile.TemporaryDirectory(prefix="mgt-native-preview-route-") as temporary:
    check_native_speed_preview_routing(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-native-preview-deployment-") as temporary:
    check_native_preview_deployment(Path(temporary))

check_required_gates()
with tempfile.TemporaryDirectory(prefix="mgt-ci-check-runners-") as temporary:
    check_runners(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-ci-cache-") as temporary:
    check_test_cache(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-ci-offline-slot-") as temporary:
    check_macos_offline_slot(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-ci-portable-") as temporary:
    check_linux_only_test_scoping(Path(temporary))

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
    assert tracked_tests(root, scope="core") == [shared]
    assert tracked_tests(root, scope="alpha") == [local]
    assert platform_for_test(root / local) == "macos"
    assert platform_for_test(root / shared) == "linux"
    assert select_tests("macos", root) == [local]
    assert select_tests("macos", root, scope="core") == []
    assert select_tests("macos", root, scope="alpha") == [local]
    assert estimated_seconds([local]) == 5
    (root / shared).write_text('MGT_PLATFORM = "both"\n')
    for lane in ("linux", "macos"):
        assert select_tests(lane, root, scope="core") == [shared]
        assert shared not in select_tests(lane, root, scope="alpha")

with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
    repo_root = Path(__file__).resolve().parents[1]
    repo_plan = ci_plan("HEAD", repo_root, macos=True)
    native_plan = subprocess.check_output(
        ["bash", repo_root / "Tools/ci_scope.sh", "--base", "HEAD", "--macos-plan"], text=True,
    )
    native = json.loads(native_plan)
    preview = json.loads(subprocess.check_output(
        ["bash", repo_root / "Tools/ci_scope.sh", "--base", "HEAD", "--native-preview-plan"], text=True,
    ))
    assert preview["run"] is (repo_root / "tests/native_speed_preview/fixture_scenarios.json").exists()
    assert native == repo_plan
    assert len(repo_plan["macos_jobs"]) == 2
    assert sorted(s for job in repo_plan["macos_jobs"] for s in job["scopes"]) == sorted(repo_plan["scopes"])
# Only the Swift tool discovers production tests; keep the old parser here as
# an independently computed oracle for current headers and lane selection.
def discovered(*args):
    return subprocess.check_output(["bash", REPO / "Tools/test_platform.sh", *args], text=True).splitlines()


for platform in ("linux", "macos"):
    expected = select_tests(platform, REPO)
    assert discovered(platform, "--scope", "all") == expected
    for part in (1, 2):
        assert discovered(platform, "--scope", "all", "--shard", f"{part}/2") == shard(expected, part, 2)
assert discovered("macos", "--scope", "all", "--native-numeric-coverage") == [
    "\t".join(row) for row in native_numeric_coverage(REPO)
]
print("ci_scope_ok")
if shared_inputs_failed:
    raise SystemExit("CI shared input scenarios failed")
