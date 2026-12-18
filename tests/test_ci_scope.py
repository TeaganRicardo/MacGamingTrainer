"""CI scoping keeps shared coverage, and App builds follow build inputs, not test ownership."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import traceback
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_scope import artifact_plan, ci_plan, compare_test_run, documentation_only, proposed_tests, scheduled_tests
from test_platform import estimated_seconds, platform_for_test, select_tests, tracked_tests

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
        assert scheduled_tests(base, FULL, root) == FULL
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert scheduled_tests(base, FULL, root) == ALPHA_ONLY

    write(BETA, 'MGT_PLATFORM = "macos"\n')
    beta_test_change = commit()
    assert proposed_tests(alpha_change, FULL, root)[0] == BETA_ONLY
    assert builds(alpha_change) == NO_BUILD, "a module test change builds no App"
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        beta_plan = ci_plan(alpha_change, root)
        assert beta_plan["scopes"] == ["beta"]
        assert beta_plan["macos_jobs"] == [{"scope": "beta", "shard": "1/1"}]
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
    # A game-specific legacy reference directory is checked by its portable layout contract.
    legacy_doc = "docs/reference/alpha/README.md"
    write(legacy_doc, "Misplaced module reference")
    legacy = commit()
    assert not documentation_only(docs, root)
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        assert ci_plan(docs, root)["scopes"] == ["alpha"]
        assert not ci_plan(docs, root, macos=True)["run"]
    assert builds(docs) == NO_BUILD
    (root / legacy_doc).unlink()
    docs = commit()
    assert proposed_tests(legacy, FULL, root)[0] == ALPHA_ONLY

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

    # Sharding threshold splits only when >4 tests and estimated_seconds > 360.
    for index in range(6):
        write(f"Modules/alpha/tests/test_alpha_mac_{index}.py", 'MGT_PLATFORM = "macos"\n')
    before_shards = before_docs
    commit()
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        with patch("ci_scope.test_platform.estimated_seconds", return_value=400):
            split_plan = ci_plan(before_shards, root)
            assert [job["shard"] for job in split_plan["macos_jobs"] if job["scope"] == "alpha"] == ["1/2", "2/2"]
        with patch("ci_scope.test_platform.estimated_seconds", return_value=200):
            single_plan = ci_plan(before_shards, root)
            assert [job["shard"] for job in single_plan["macos_jobs"] if job["scope"] == "alpha"] == ["1/1"]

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
    with patch.dict(os.environ, {"MGT_CI_FULL": "0", "GITHUB_EVENT_NAME": "push"}):
        assert ci_plan(linux_change, root, macos=True)["diagnostics"] == ["alpha", "beta"]
    for event in ("pull_request", "workflow_dispatch", "schedule"):
        with patch.dict(os.environ, {"MGT_CI_FULL": "1", "GITHUB_EVENT_NAME": event}):
            plan = ci_plan("HEAD", root, macos=True)
            assert plan["app"] and plan["diagnostics"] == ["alpha", "beta"]
            assert plan["scopes"] == ["core", "alpha", "beta"]

    run = compare_test_run(FULL, ALPHA_ONLY, {path: "pass" for path in ALPHA_ONLY}, ALPHA_ONLY)
    assert not run["missing_from_plan"] and not run["unexpected_in_run"]


def check_closed_linux_group(root: Path) -> None:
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
    registry = "Tools/ci_linux_only_tests.json"
    manifest = "Modules/alpha/module.json"
    private = "Modules/alpha/tests/fixtures/portable_case.py"
    mac_test = "Modules/alpha/tests/test_macos.py"
    entry_source = "from portable_case import value\nassert value > 0\n"
    mac_source = 'MGT_PLATFORM = "macos"\n'
    write(manifest, '{"id":"alpha"}')
    write("app.json", '{"modules":["alpha"]}')
    write(ALPHA, entry_source)
    write(mac_test, mac_source)
    write(private, "value = 1\n")
    no_registry = commit()
    write(registry, json.dumps({ALPHA: [private]}))
    base = commit()
    write(private, "value = 2\n")
    write(ALPHA, entry_source + "assert value < 3\n")
    commit()

    expected_mac = [{"scope": "alpha", "shard": "1/1"}]
    with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
        plan = ci_plan(base, root)
        assert plan["run"] and plan["scopes"] == ["alpha"] and plan["macos_jobs"] == expected_mac
        assert not plan["app"] and not plan["diagnostics"]
        assert "registered Linux candidate (macOS retained)" in plan["reason"]
        unregistered = ci_plan(no_registry, root)
        assert unregistered["macos_jobs"] == expected_mac
        assert "registered Linux candidate" not in unregistered["reason"], "cannot opt in from the PR"
        assert ci_plan("missing-base", root)["macos_jobs"] == expected_mac

    with patch.dict(os.environ, {"MGT_CI_FULL": "1"}):
        assert ci_plan(base, root)["macos_jobs"] == expected_mac, "full-ci and full runs retain macOS"

    # Existing consumers are checked even when they are not touched by the PR.
    for outside_use in ("from portable_case import value\n", "path = 'PORTABLE_CASE.py'\n"):
        git("checkout", "-q", "--detach", base)
        write(mac_test, mac_source + outside_use)
        used_base = commit()
        write(private, "value = 2\n")
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            plan = ci_plan(used_base, root)
            assert plan["macos_jobs"] == expected_mac and "registered Linux candidate" not in plan["reason"]

    # The same old Mac consumer can read the fixture without naming it in code.
    for use_alias in (False, True):
        git("checkout", "-q", "--detach", base)
        if use_alias:
            (root / private).with_name("alias.txt").symlink_to(Path(private).name)
            read = '(data / "alias.txt").read_text()'
        else:
            read = 'next(data.glob("*.py")).read_text()'
        write(mac_test, mac_source + 'from pathlib import Path\n'
              'data = Path(__file__).parent / "fixtures"\n'
              f'assert {read} == "value = 2\\n"\n')
        indirect_base = commit()
        write(private, "value = 2\n")
        commit()
        subprocess.run([sys.executable, str(root / mac_test)], check=True)
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            assert ci_plan(indirect_base, root)["macos_jobs"] == expected_mac, use_alias

    # A lane change in either direction is not a known Linux-only edit.
    for lane in ("macos", "both"):
        git("checkout", "-q", "--detach", base)
        write(ALPHA, f'MGT_PLATFORM = "{lane}"\n' + entry_source)
        lane_base = commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            assert ci_plan(base, root)["macos_jobs"], lane
        write(ALPHA, entry_source)
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            assert ci_plan(lane_base, root)["macos_jobs"] == expected_mac, lane

    for unsafe in ("shared", "unknown", "rename", "delete", "symlink", "packaged"):
        git("checkout", "-q", "--detach", base)
        if unsafe == "packaged":
            # Package the fixture through a differently named link. A textual
            # consumer scan alone cannot establish the archive build plan.
            alias = root / "Modules/alpha/data/packaged.py"
            alias.parent.mkdir()
            alias.symlink_to("../tests/fixtures/portable_case.py")
            write(manifest, json.dumps({"id": "alpha", "appResources": [
                {"source": "data/packaged.py", "destination": "packaged.py"},
            ]}))
        comparison = commit() if unsafe == "packaged" else base
        write(private, "value = 2\n")
        if unsafe == "shared":
            write("tests/fixtures/shared.py", "value = 2\n")
        elif unsafe == "unknown":
            write("Modules/alpha/tests/fixtures/uncatalogued.py", "value = 1\n")
        elif unsafe == "rename":
            (root / private).rename(root / private.replace("portable_case", "moved_case"))
        elif unsafe == "delete":
            (root / private).unlink()
        elif unsafe == "symlink":
            (root / private).unlink()
            (root / private).symlink_to("../test_alpha.py")
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            plan = ci_plan(comparison, root)
        assert plan["macos_jobs"] == expected_mac, (unsafe, plan)
        assert "registered Linux candidate" not in plan["reason"], (unsafe, plan)
        if unsafe == "packaged":
            assert plan["diagnostics"] == ["alpha"]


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
        assert [job["scope"] for job in plan["macos_jobs"]] == plan["scopes"], plan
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
        assert plan["scopes"] == ALL and len(plan["macos_jobs"]) == 3, (case, plan)
        assert "full suite because" in plan["reason"], (case, plan)

    # Nightly, manual and full-ci runs keep every scope.
    plan = plan_after(("tests/core_helper.py", "value = 2\n"), full="1")
    assert plan["scopes"] == ALL and plan["reason"].startswith("full run"), plan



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


with tempfile.TemporaryDirectory(prefix="mgt-ci-portable-") as temporary:
    check_closed_linux_group(Path(temporary))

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

evidence = compare_test_run(FULL, ALPHA_ONLY, {
    ALPHA: "pass", BETA: "fail", SHARED: "fail", "tests/other.py": "pass",
})
assert evidence["full"] == FULL and evidence["proposed"] == ALPHA_ONLY
assert evidence["missing_from_plan"] == [UNKNOWN]
assert evidence["unexpected_in_run"] == ["tests/other.py"]
assert evidence["failed_outside_proposal"] == [BETA, SHARED]
print("ci_scope_shadow_ok")
if shared_inputs_failed:
    raise SystemExit("CI shared input scenarios failed")
