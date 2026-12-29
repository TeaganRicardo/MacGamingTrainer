"""CI scoping keeps shared coverage, and App builds follow build inputs, not test ownership."""

import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import tempfile
import textwrap
import traceback

from ci_cache_fixture import check_test_cache
from ci_product_inputs_fixture import check_product_inputs
from ci_runner_fixture import check_required_gates, check_runners

REPO = Path(__file__).resolve().parents[1]
ROUTER_SCRATCH = tempfile.TemporaryDirectory(prefix="mgt-native-ci-router-")
ROUTER = Path(ROUTER_SCRATCH.name) / "router"
subprocess.run([
    "swiftc", *sorted((REPO / "Tools/CIRouting").glob("*.swift")),
    *(REPO / "Tools/BuildSupport" / f"{name}.swift" for name in ("Manifest", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")),
    "-o", ROUTER,
], check=True, timeout=90)

# Stands in for `Tools/test_platform.sh --macos-weights SCOPE...`: five seconds for each
# tracked Mac test, so a scope without one gets no lane.
WEIGHTS = Path(ROUTER_SCRATCH.name) / "weights.sh"
WEIGHTS.write_text(r"""
shift
for scope; do
  tests="Modules/$scope/tests"
  if [ "$scope" = core ]; then tests=tests; fi
  count=$(git grep -lE '^(# mgt-test: |MGT_PLATFORM = ")(macos|both)' -- ":(glob)$tests/test_*.py" | wc -l)
  if [ "$count" -gt 0 ]; then rows+="${rows:+,}\"$scope\":$((count * 5))"; fi
done
echo "{$rows}"
""")

MAC = "# mgt-test: macos\n"
ALL = "core alpha beta"
TESTS_ONLY = "only tests or non-build documentation changed"
FULL_RUN = "full run; full run"


def route(root: Path, base: str, mode: str, *, full: bool = False, event: str = "push",
          discovery: Path = WEIGHTS, core_release: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(
        [ROUTER, "--base", base, mode, root, discovery], capture_output=True, text=True, timeout=25,
        env={**os.environ, "MGT_CI_FULL": str(int(full)), "MGT_CI_CORE_RELEASE": str(int(core_release)), "GITHUB_EVENT_NAME": event},
    )


def planned(root: Path, base: str, mode: str, **options) -> dict:
    result = route(root, base, mode, **options)
    assert result.returncode == 0, result
    return json.loads(result.stdout)


def pack_declaration(module: str) -> dict:
    return {"id": module, "hostCapabilities": {
        "recoversLostOutcomes": False, "quitResetSettingsPaths": [],
        "presentationKeyPrefix": module + ".", "workbench": "workbench.json",
    }}


def check_plan(root: Path, base: str, scopes: str, lanes: str, apps: str, reason: str, *, mode: str, **options) -> None:
    """Compare every field of a plan.

    `lanes` lists the Mac lanes by name and `apps` the independent packs, after
    "app" when the Core App is built. A reason ending in "..." is a prefix,
    for text that quotes an operating system or Git error.
    """
    plan = planned(root, base, mode, **options)
    core, *packs = apps.split() if apps.startswith("app") else ["", *apps.split()]
    expected = {
        "run": bool(scopes), "scopes": scopes.split(), "app": bool(core), "packs": packs,
        "macos_jobs": [{"name": lane, "scopes": lane.split("+")} for lane in lanes.split()],
    }
    actual = plan.pop("reason")
    compatibility = plan.pop("compatibility")
    assert compatibility in ("none", "representative", "all"), plan
    batches = plan.pop("pack_batches")
    assert [item for row in batches for item in row["packs"]] == packs
    assert all(row == {"name": "+".join(row["packs"]), "packs": row["packs"]}
               and 0 < len(row["packs"]) <= 5 for row in batches)
    assert plan == expected, (base, expected, plan, actual)
    if reason.endswith("..."):
        assert actual.startswith(reason[:-3]), (base, reason, actual)
    else:
        assert actual == reason, (base, reason, actual)


def documentation_only(root: Path, base: str) -> bool:
    status = route(root, base, "--documentation-only").returncode
    assert status in (0, 1)
    return status == 0


def fixture_repository(root: Path):
    """Return git, write and commit for a new repository."""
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
    return git, write, commit


ALPHA = "Modules/alpha/tests/test_alpha.py"
BETA = "Modules/beta/tests/test_beta.py"
SHARED = "tests/test_shared.py"
# A folder without a module manifest is not a module, so its tests are shared.
UNKNOWN = "Modules/future_game/tests/test_unknown.py"
FULL = [ALPHA, BETA, SHARED, UNKNOWN]


def check_scenarios(root: Path) -> None:
    git, write, commit = fixture_repository(root)

    def expect(base: str, scopes: str, lanes: str, apps: str, reason: str, *, full: bool = False) -> None:
        """Check the Linux plan, and that the two narrower questions get the same answer."""
        check_plan(root, base, scopes, lanes, apps, reason, mode="--plan", full=full)
        artifacts = planned(root, base, "--artifacts", full=full)
        assert artifacts["app"] is apps.startswith("app"), (base, artifacts)
        assert artifacts["packs"] == apps.removeprefix("app").split(), (base, artifacts)
        if not reason.endswith("..."):
            assert artifacts["reason"] == (reason.split("; ")[-1] if scopes else TESTS_ONLY), (base, artifacts)
        if not full:
            assert documentation_only(root, base) is (not scopes), base

    EVERY_APP = "app alpha beta"
    ALPHA_TESTS = f"isolated scopes (alpha); {TESTS_ONLY}"
    BETA_TESTS = f"isolated scopes (beta); {TESTS_ONLY}"
    CORE_TESTS = f"isolated scopes (core); {TESTS_ONLY}"
    ALPHA_BUILD = "isolated scopes (alpha); build inputs only in independent packs (alpha)"

    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                **pack_declaration("alpha"),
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
    write("Modules/beta/module.json", json.dumps(pack_declaration("beta")))
    write("Modules/beta/backend/code.py", "value = 1\n")
    write("app.json", json.dumps({"modules": []}))
    for test in FULL:
        write(test, "pass\n")
    write("tests/fixtures/shared.py", "value = 1\n")
    base = commit()

    # A change inside one module runs ONLY that module's tests and pack build (no Core/sibling tests, no Core App).
    write("Modules/alpha/backend/code.py", "value = 2\n")
    alpha_change = commit()
    expect(base, "alpha", "", "alpha", ALPHA_BUILD)
    expect(base, ALL, "", EVERY_APP, FULL_RUN, full=True)
    # An empty diff runs every scope and builds every product module.
    expect(alpha_change, ALL, "", EVERY_APP, "full suite for an empty diff; empty diff")

    write(BETA, MAC)
    beta_test_change = commit()
    # A module test change builds no App.
    expect(alpha_change, "beta", "beta", "", BETA_TESTS)

    # Direct Core test changes run ONLY core scope and build no App.
    write(SHARED, "assert True\n")
    core_test_change = commit()
    expect(beta_test_change, "core", "", "", CORE_TESTS)

    # A shared helper that no test names runs only Core (see check_shared_inputs).
    write("tests/fixtures/shared.py", "value = 2\n")
    shared_change = commit()
    expect(core_test_change, "core", "", "", CORE_TESTS)

    # Mixed module build inputs run both module scopes and both packs, not Core.
    write("Modules/alpha/backend/code.py", "value = 3\n")
    write("Modules/beta/backend/code.py", "value = 3\n")
    mixed_change = commit()
    expect(shared_change, "alpha beta", "beta", "alpha beta",
           "isolated scopes (alpha, beta); build inputs only in independent packs (alpha, beta)")

    write(UNKNOWN, "assert True\n")
    unknown_change = commit()
    # A folder without a manifest is an uncertain build input.
    expect(mixed_change, ALL, "beta", EVERY_APP,
           f"full suite for shared or unknown ownership in {UNKNOWN}; shared or unknown ownership in {UNKNOWN}")

    # Swift worker sources follow the same ownership as Python backend sources.
    write("Modules/alpha/worker/Adapter.swift", "struct Adapter {}\n")
    worker_change = commit()
    expect(unknown_change, "alpha", "", "alpha", ALPHA_BUILD)
    write("Sources/Backend/WorkerRouter.swift", "struct WorkerRouter {}\n")
    previous = commit()
    shared_source = "shared or unknown ownership in Sources/Backend/WorkerRouter.swift"
    expect(worker_change, ALL, "beta", "alpha beta", f"full suite for {shared_source}; shared independent-pack build inputs")

    # Each kind of module-owned test resource stays isolated to that single module.
    for owner, lanes, reason in (("alpha", "", ALPHA_TESTS), ("beta", "beta", BETA_TESTS)):
        for resource in ("fixtures/sample.json", "sample_helper.py", "sample_journey_budgets.py", "SwiftPM/Package.swift"):
            write(f"Modules/{owner}/tests/{resource}", "{}\n")
            current = commit()
            expect(previous, owner, lanes, "", reason)
            expect(previous, ALL, "beta", EVERY_APP, FULL_RUN, full=True)
            previous = current

    # Test change in alpha + build input in beta run [alpha, beta] tests (no core) and build only beta's pack.
    write("Modules/alpha/tests/sample_helper.py", "changed = True\n")
    write("Modules/beta/backend/code.py", "value = 4\n")
    split_change = commit()
    expect(previous, "alpha beta", "beta", "beta", "isolated scopes (alpha, beta); build inputs only in independent packs (beta)")

    # Shared build inputs and documentation mixed with tests keep their own meaning.
    write("Sources/Core/Shared.swift", "struct Core {}\n")
    write("Modules/alpha/tests/sample_helper.py", "changed = 2\n")
    shared_input = commit()
    expect(split_change, "core alpha", "", "app", "isolated scopes (core, alpha); Core App-only build inputs")
    write("docs/development/guide.md", "Documentation")
    write("tests/fixtures/shared.py", "value = 3\n")
    previous = commit()
    expect(shared_input, "core", "", "", CORE_TESTS)

    # Deleting or renaming inside one module stays scoped to it.
    (root / "Modules/alpha/backend/code.py").unlink()
    module_deletion = commit()
    expect(previous, "alpha", "", "alpha", ALPHA_BUILD)

    renamed = "Modules/alpha/tests/test_alpha_renamed.py"
    (root / ALPHA).rename(root / renamed)
    alpha_rename = commit()
    expect(module_deletion, "alpha", "", "", ALPHA_TESTS)

    # Moving a test from a module to tests/ touches both its old and its new scope.
    (root / renamed).rename(root / "tests/test_alpha_moved.py")
    commit()
    expect(alpha_rename, "core alpha", "", "", f"isolated scopes (core, alpha); {TESTS_ONLY}")

    # Moving code into a module's tests changes only that module's pack input.
    write("Modules/beta/backend/fixture_data.py", "value = 1\n")
    before_move = commit()
    (root / "Modules/beta/backend/fixture_data.py").rename(root / "Modules/beta/tests/fixture_data.py")
    commit()
    expect(before_move, "beta", "beta", "beta", "isolated scopes (beta); build inputs only in independent packs (beta)")

    # Known non-build docs and non-packaged evidence markdown skip CI; packaged evidence markdown and backend docs do not.
    before_docs = git("rev-parse", "HEAD")
    write("README.md", "Documentation")
    write("docs/development/guide.md", "Documentation")
    write("Modules/alpha/evidence/notes.md", "Research notes")
    docs = commit()
    expect(before_docs, "", "", "", "documentation-only change")
    assert not documentation_only(root, docs), "an empty diff is not a documentation change"
    write("Modules/alpha/evidence/build1/packaged.md", "Packaged resource doc")
    packaged_evidence = commit()
    expect(docs, "alpha", "", "alpha", ALPHA_BUILD)
    write("Modules/alpha/backend/NOTICE.md", "Packaged license")
    packaged_doc = commit()
    expect(packaged_evidence, "alpha", "", "alpha", ALPHA_BUILD)
    (root / "Modules/alpha/backend/NOTICE.md").rename(root / "docs/development/notice.md")
    commit()
    expect(packaged_doc, "alpha", "", "alpha", ALPHA_BUILD)
    # A base that cannot be read never narrows the run.
    expect("missing-base", ALL, "beta", EVERY_APP, "full suite because scope could not be determined (...")

    # An explicitly packaged file remains a build input under the module's tests directory.
    before_packaged_fixture = git("rev-parse", "HEAD")
    write(packaged_fixture, '{"version": 2}\n')
    edited_packaged_fixture = commit()
    expect(before_packaged_fixture, "alpha", "", "alpha", ALPHA_BUILD)

    (root / packaged_fixture).unlink()
    commit()
    expect(edited_packaged_fixture, "alpha", "", "alpha", ALPHA_BUILD)

    # Deleting a packager-normalized resource (`./evidence/...`) or leaving an unresolvable
    # `appResources` declaration must not be classified as documentation-only.
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                **pack_declaration("alpha"),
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
    expect(added_dot_resource, "alpha", "", "alpha", ALPHA_BUILD)

    write(
        "Modules/beta/module.json",
        json.dumps({**pack_declaration("beta"), "appResources": [{"source": "@supportedBuild/bad.md", "destination": "bad.md"}]}),
    )
    bad_manifest = commit()
    write("Modules/beta/evidence/notes.md", "Unrelated note")
    commit()
    expect(bad_manifest, "beta", "beta", "beta", "isolated scopes (beta); build inputs only in independent packs (beta)")

    # Editing or deleting the resolved target of an in-module symlinked packaged resource
    # (`evidence/packaged-notes.md -> save_editor.md`) must stay a module build input.
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                **pack_declaration("alpha"),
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
    expect(added_symlink, "alpha", "", "alpha", ALPHA_BUILD)
    before_delete_target = git("rev-parse", "HEAD")
    (root / "Modules/alpha/evidence/save_editor.md").unlink()
    commit()
    expect(before_delete_target, "alpha", "", "alpha", ALPHA_BUILD)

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
    expect(before_retarget, ALL, "beta", EVERY_APP, "full suite because scope could not be determined "
           "(symbolic link changed at Modules/alpha/evidence/active-notes.md); build inputs could not be determined (...")

    symlink_path.unlink()
    intermediate.unlink()

    # Restore valid beta manifest before subsequent checks.
    write("Modules/beta/module.json", json.dumps(pack_declaration("beta")))
    write(
        "Modules/alpha/module.json",
        json.dumps(
            {
                **pack_declaration("alpha"),
                "supportedBuild": {"referenceDirectory": "evidence/build1"},
                "appResources": [{"source": "@supportedBuild/packaged.md", "destination": "packaged.md"}],
            }
        ),
    )
    write("Modules/alpha/evidence/build1/packaged.md", "Initial packaged resource\n")

    # Lane grouping packs light multi-scope runs onto 1 runner and heavy runs across at most 2.
    write("tests/test_core_mac.py", MAC)
    write("Modules/alpha/tests/test_alpha_mac.py", MAC)
    write("Modules/beta/tests/test_beta_mac.py", MAC)
    commit()

    def expect_mac(base: str, scopes: str, lanes: str, apps: str, reason: str, **options) -> None:
        check_plan(root, base, scopes, lanes, apps, reason, mode="--macos-plan", **options)

    ONE_LANE = "core+alpha+beta"
    expect_mac("HEAD", ALL, ONE_LANE, EVERY_APP, FULL_RUN, full=True)
    injected = Path(ROUTER_SCRATCH.name) / "injected-weights.sh"
    for weights, lanes in (
        ({"core": 200, "alpha": 500, "beta": 400}, "core+beta alpha"),
        ({"core": 100, "alpha": 300, "beta": 200}, ONE_LANE),
        ({"core": 101, "alpha": 300, "beta": 200}, "core+beta alpha"),
        ({"core": 301, "alpha": 301, "beta": 301}, "core+alpha beta"),
        ({"alpha": 700}, "alpha"),
        ({}, ""),
    ):
        injected.write_text(f"echo '{json.dumps(weights)}'\n")
        expect_mac("HEAD", ALL, lanes, EVERY_APP, FULL_RUN, full=True, discovery=injected)

    # Pure Linux CI/docs changes never book a Mac, but mixed changes still cover their owner.
    prior = git("rev-parse", "HEAD")
    linux_workflow = ".github/workflows/linux-contracts.yml"
    write(linux_workflow, "name: Linux\n")
    write("Tools/run_linux_checks.sh", "true\n")
    write("Tools/python_static_checks.py", "pass\n")
    write("Tools/python_static_requirements.txt", "ruff\n")
    write("docs/illustrations/guide.svg", "<svg/>\n")
    linux_change = commit()
    expect_mac(prior, "", "", "", "no macOS inputs", event="pull_request")
    # Linux must still select its checks.
    expect(prior, ALL, ONE_LANE, EVERY_APP, f"full suite for shared or unknown ownership in {linux_workflow}; "
           f"shared or unknown ownership in {linux_workflow}")
    write("Modules/alpha/backend/code.py", "value = 3\n")
    commit()
    expect_mac(prior, "alpha", "alpha", "alpha", ALPHA_BUILD, event="pull_request")
    mac_workflow = "shared or unknown ownership in .github/workflows/build2-macos.yml"
    write(".github/workflows/build2-macos.yml", "name: Build 2 macOS\n")
    commit()
    expect_mac(linux_change, ALL, ONE_LANE, EVERY_APP, f"full suite for {mac_workflow}; {mac_workflow}", event="pull_request")
    prior_wrapper = git("rev-parse", "HEAD")
    write("build.sh", "echo package\n")
    commit()
    expect_mac(prior_wrapper, "core", "core", "app", "isolated scopes (core); Core App-only build inputs", event="pull_request")
    expect_mac(linux_change, ALL, ONE_LANE, EVERY_APP, f"full suite for {mac_workflow}; {mac_workflow}", event="push")
    for event in ("pull_request", "workflow_dispatch", "schedule"):
        expect_mac("HEAD", ALL, ONE_LANE, EVERY_APP, FULL_RUN, full=True, event=event)

    # Shared reference docs stay cheap, but cannot reintroduce a forbidden game root.
    shared_reference = git("rev-parse", "HEAD")
    write("docs/reference/core/guide.md", "Shared reference")
    before_misplaced = commit()
    expect(shared_reference, "", "", "", "documentation-only change")
    expect_mac(shared_reference, "", "", "", "no macOS inputs", event="pull_request")
    write("docs/reference/alpha/guide.md", "Misplaced game reference")
    misplaced = commit()
    rejected = route(root, before_misplaced, "--plan", event="pull_request")
    assert rejected.returncode == 2 and not rejected.stdout and "docs/reference/alpha" in rejected.stderr, rejected
    expect_mac(before_misplaced, "", "", "", "no macOS inputs", event="pull_request")
    git("rm", "-q", "docs/reference/alpha/guide.md")
    commit()
    # Removing a misplaced document needs no test runner.
    expect(misplaced, "", "", "", "documentation-only change")


def check_linux_only_test_scoping(root: Path) -> None:
    git, write, commit = fixture_repository(root)

    def expect(base: str, scopes: str, lanes: str, apps: str, reason: str, *,
               mode: str = "--macos-plan", full: bool = False) -> None:
        check_plan(root, base, scopes, lanes, apps, reason, mode=mode, full=full)

    LEGACY_MAC = 'MGT_PLATFORM = "macos"\n'
    manifest = "Modules/alpha/module.json"
    alpha_linux_2 = "Modules/alpha/tests/test_alpha_extra.py"
    alpha_mac = "Modules/alpha/tests/test_alpha_macos.py"
    beta_mac = "Modules/beta/tests/test_beta_macos.py"
    core_linux = "tests/test_core_linux.py"
    core_mac = "tests/test_core_macos.py"
    write(manifest, json.dumps(pack_declaration("alpha")))
    write("Modules/beta/module.json", json.dumps(pack_declaration("beta")))
    write("app.json", '{"modules":[]}')
    write(ALPHA, "assert True\n")
    write(alpha_linux_2, "import test_alpha\n")
    write(alpha_mac, MAC)
    write(BETA, "assert True\n")
    write(beta_mac, MAC)
    write(core_linux, "assert True\n")
    write(core_mac, MAC)
    base = commit()

    # Pure Linux test edits (single module, core, transitive Linux consumer, or newly added Linux test) skip macOS.
    write(ALPHA, "assert 1 == 1\n")
    write(core_linux, "assert 2 == 2\n")
    write("tests/test_added_linux.py", "assert 3 == 3\n")
    commit()
    expect(base, "", "", "", "no macOS inputs")
    expect(base, "core alpha", "core+alpha", "", f"isolated scopes (core, alpha); {TESTS_ONLY}", mode="--plan")
    expect(base, ALL, "core+alpha+beta", "app alpha beta", FULL_RUN, full=True)

    # Historical blob deduplication must not collapse distinct candidate paths.
    # Both files share the same base blob; one is executable, and the other
    # disappears from HEAD. Only the Mac consumer of the surviving file matters.
    git("checkout", "-q", "--detach", base)
    retained = "tests/test_batched_history_retained.py"
    removed = "tests/test_batched_history_removed.py"
    write(retained, "assert True  # one shared Git blob\n")
    write(removed, "assert True  # one shared Git blob\n")
    (root / retained).chmod(0o755)
    write(alpha_mac, MAC + "import test_batched_history_retained\n")
    batch_base = commit()
    assert git("rev-parse", f"{batch_base}:{retained}") == git("rev-parse", f"{batch_base}:{removed}")
    write(retained, "assert True  # changed and visible to alpha macOS\n")
    git("rm", "-q", removed)
    commit()
    expect(batch_base, "core alpha", "core+alpha", "",
           f"isolated scopes (core, alpha); excluded 1 Linux-only test(s); {TESTS_ONLY}")

    # Mixed PR: Linux-only test in alpha + backend change in beta schedules macOS ONLY for beta.
    git("checkout", "-q", "--detach", base)
    write(ALPHA, "assert 1 == 1\n")
    write("Modules/beta/backend/code.py", "x = 1\n")
    commit()
    expect(base, "beta", "beta", "beta",
           "isolated scopes (beta); excluded 1 Linux-only test(s); build inputs only in independent packs (beta)")

    # Changing the declared platform in either direction retains macOS, also from
    # the MGT_PLATFORM form that older revisions used and from unreadable source.
    for before_src, after_src in (
        ("assert True  # before\n", MAC),
        ("#!/usr/bin/env python3\n# mgt-test: both\n", "assert True\n"),
        ("# mgt-test: linux\n", "pass\n"),
        ("assert True  # before\n", LEGACY_MAC),
        (LEGACY_MAC, "assert True\n"),
        ('(MGT_PLATFORM) = "macos"\n', "pass\n"),
        ('((MGT_PLATFORM)) = ("macos")\n', "pass\n"),
        ("x =\n", "pass\n"),
    ):
        git("checkout", "-q", "--detach", base)
        write(ALPHA, before_src)
        flip_base = commit()
        write(ALPHA, after_src)
        commit()
        expect(flip_base, "alpha", "alpha", "", f"isolated scopes (alpha); {TESTS_ONLY}")

    # A macOS test may import cases from a Linux-only entrypoint of its own module,
    # as the Hades II Save journeys do. Editing those cases must run the journeys.
    git("checkout", "-q", "--detach", base)
    contracts = "Modules/alpha/tests/test_alpha_save_contracts.py"
    write(contracts, "CASES = (1,)\n")
    write("Modules/alpha/tests/test_alpha_save_journeys_macos.py", MAC + "from test_alpha_save_contracts import CASES\n")
    cases_base = commit()
    write(contracts, "CASES = (1, 2)\n")
    commit()
    expect(cases_base, "alpha", "alpha", "", f"isolated scopes (alpha); {TESTS_ONLY}")

    # A consumer in another module, reached through another Linux-only test or a
    # directory it lists, retains macOS on the consuming scope as well.
    for consumer, changed, scopes in (
        (LEGACY_MAC + "import test_alpha_extra\n", ALPHA, "alpha beta"),
        (MAC + "import test_alpha_extra\n", ALPHA, "alpha beta"),
        (MAC + "from pathlib import Path\nROOT = Path(__file__).resolve().parents[3]\n"
         'CASES = (ROOT / "tests").glob("*.py")\n', core_linux, "core beta"),
    ):
        git("checkout", "-q", "--detach", base)
        write(beta_mac, consumer)
        consumer_base = commit()
        write(changed, "assert 4 == 4\n")
        commit()
        expect(consumer_base, scopes, scopes.replace(" ", "+"), "",
               f"isolated scopes ({scopes.replace(' ', ', ')}); {TESTS_ONLY}")

    # A non-test consumer (tool/workflow) fails closed to full suite.
    git("checkout", "-q", "--detach", base)
    write("Tools/runner.py", "import test_alpha\n")
    tool_base = commit()
    write(ALPHA, "assert 5 == 5\n")
    commit()
    expect(tool_base, ALL, "core+alpha+beta", "", f"full suite because Tools/runner.py refers to {ALPHA}; {TESTS_ONLY}")

    # Packaged test entrypoints still run macOS and build their owner pack.
    git("checkout", "-q", "--detach", base)
    write(manifest, json.dumps({**pack_declaration("alpha"), "appResources": [
        {"source": "tests/test_alpha.py", "destination": "test_alpha.py"},
    ]}))
    pkg_base = commit()
    write(ALPHA, "assert 6 == 6\n")
    commit()
    expect(pkg_base, "alpha", "alpha", "alpha", "isolated scopes (alpha); build inputs only in independent packs (alpha)")


def check_declared_module_scopes(root: Path) -> None:
    """Scope both configured and independently declared modules, including new ones."""
    _, write, commit = fixture_repository(root)
    for name in ("test_platform.sh", "test_platform.swift", "test_platform_weights.json"):
        write(f"Tools/{name}", (REPO / "Tools" / name).read_text())
    discovery = root / "Tools/test_platform.sh"

    def expect(base, scope):
        for mode in ("--plan", "--macos-plan"):
            plan = planned(root, base, mode, event="pull_request", discovery=discovery)
            assert plan["run"] and plan["scopes"] == [scope], plan
            assert plan["macos_jobs"] == [{"name": scope, "scopes": [scope]}], plan

    write("app.json", '{"modules":[]}')
    write("Modules/product/module.json", json.dumps({**pack_declaration("product"), "appResources": []}))
    write("Modules/product/tests/test_product_model.py", MAC)
    write("tests/test_core_model.py", MAC)
    before = commit()
    write("Modules/product/frontend/Layout.swift", "let layoutScale = 1.25")
    current = commit()
    expect(before, "product")

    write("Modules/unbundled/module.json", json.dumps({**pack_declaration("unbundled"), "appResources": []}))
    write("Modules/unbundled/commands.json", "[]")
    write("Modules/unbundled/tests/test_unbundled_model.py", MAC)
    commit()
    expect(current, "unbundled")
    write("Modules/unbundled/commands.json", "[{}]")
    fixed = commit()
    expect(current, "unbundled")

    write("tests/test_core_model.py", MAC + "# changed Core fixture")
    commit()
    expect(fixed, "core")


def check_shared_inputs(root: Path) -> None:
    HEADER = "from pathlib import Path\nimport sys\nROOT = Path(__file__).resolve().parents[3]\n"
    git, write, commit = fixture_repository(root)

    def expect(change: tuple[str, str], scopes: str, apps: str, reason: str, *,
               setup: tuple[str, str] | None = None, full: bool = False) -> None:
        """Plan a commit of this edit on the base, after committing any setup there first."""
        git("checkout", "-q", "--detach", base)
        start = base
        if setup:
            write(*setup)
            start = commit()
        write(*change)
        commit()
        check_plan(root, start, scopes, scopes.replace(" ", "+"), apps, reason, mode="--plan", full=full)

    def isolated(change: tuple[str, str], scopes: str, *, setup: tuple[str, str] | None = None) -> None:
        expect(change, scopes, "", f"isolated scopes ({scopes.replace(' ', ', ')}); {TESTS_ONLY}", setup=setup)

    write("Modules/alpha/module.json", json.dumps(pack_declaration("alpha")))
    write("Modules/beta/module.json", json.dumps(pack_declaration("beta")))
    write("app.json", json.dumps({"modules": []}))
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

    # A helper only Core uses runs only Core; markdown that names it is not a user.
    isolated(("tests/core_helper.py", "value = 2\n"), "core")
    # A helper a module test imports runs that module with Core, also through another helper.
    isolated(("tests/alpha_helper.py", "from indirect import value as other\n"), "core alpha")
    isolated(("tests/indirect.py", "value = 2\n"), "core alpha")
    # A fixture named by path runs the module that names it; a sibling it does not name does not.
    isolated(("tests/fixtures/kit/Thing.swift", "struct Thing { let x = 1 }\n"), "core beta")
    isolated(("tests/fixtures/kit/Other.swift", "struct Other { let x = 1 }\n"), "core")
    # A new helper no test names yet runs only Core.
    isolated(("tests/fixtures/new_case.py", "value = 1\n"), "core")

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
        isolated(change, "core beta", setup=("Modules/beta/tests/test_beta.py", MAC + HEADER + listing))

    # Source facts must distinguish an actual path from formatting and
    # retain a dependency if an expression doesn't prove a sibling directory.
    snippets = (
        ('label = f"{result.testsRun} tests"\n', "core"),
        ('path = f"{ROOT}/tests"\n', "core beta"),
        ('folder = PREFIX + ROOT / "Modules"\npath = folder / "tests"\n', "core beta"),
        ('folder = ROOT / "Modules" / selected["id"]\npath = folder / "tests"\n', "core"),
    )
    for source, expected in snippets:
        isolated(helper, expected, setup=("Modules/beta/tests/test_beta.py", MAC + HEADER + source))

    # Anything that cannot be traced to test code runs every scope.
    for setup, change, reason in (
        ((".github/workflows/ci.yml", "run: python3 tests/core_helper.py\n"), helper,
         ".github/workflows/ci.yml refers to tests/core_helper.py"),
        (("Tools/runner.py", "import core_helper\n"), helper, "Tools/runner.py refers to tests/core_helper.py"),
        (("Modules/future/tests/test_future.py", "import core_helper\n"), helper,
         "Modules/future/tests/test_future.py refers to tests/core_helper.py"),
        (None, ("tests/conftest.py", "value = 1\n"), "tests/conftest.py may be loaded without being named"),
        (None, ("tests/fixtures/.marker", "x\n"), "tests/fixtures/.marker may be loaded without being named"),
    ):
        expect(change, ALL, "", f"full suite because {reason}; {TESTS_ONLY}", setup=setup)

    # Nightly, manual and full-ci runs keep every scope.
    expect(helper, ALL, "app alpha beta", FULL_RUN, full=True)


def check_macos_offline_slot(root: Path) -> None:
    tools = root / "Tools"
    tools.mkdir()
    runner = tools / "run_macos_checks.sh"
    runner.write_bytes((Path(__file__).resolve().parents[1] / "Tools" / runner.name).read_bytes())
    (tools / "test_platform.sh").write_text(
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    printf "tests/test_swift_build_cache_macos.py\\tprobe.test\\tprobe_complete\\n" ;;\n'
        '  *) cat "$SLOT_PLAN" ;;\n'
        'esac\n'
    )
    foreground = "tests/probe_foreground"
    plan = [
        foreground + "_first.py",
        "tests/test_backend_request_outcomes.py",
        "tests/test_swift_build_cache_macos.py",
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
    elif name == "test_swift_build_cache_macos.py":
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
            assert "macOS offline slot (core): 2 isolated test(s)." in output, output
        assert f"executed {len(entries)} of {len(entries)} scheduled" in output, output
        if failure:
            assert f"FAILED: {plan[1 if failure == 'offline' else 2]}" in output, output
        else:
            assert "macos_checks_ok" in output, output


def check_native_speed_preview_routing(root: Path) -> None:
    _git, write, commit = fixture_repository(root)
    write("app.json", '{"modules":[]}')
    for game in ("alpha", "beta"):
        raw = {**pack_declaration(game), "commandContract": {"metadata": "commands.json"},
               "appResources": [{"source": "data/catalog.json", "destination": "data/catalog.json"}]}
        raw["buildRequirements"] = {"minimumMacOS": "26.0"}
        write(f"Modules/{game}/module.json", json.dumps(raw))
        write(f"Modules/{game}/commands.json", "[]")
        write(f"Modules/{game}/data/catalog.json", "{}")
        write(f"Modules/{game}/tests/test_model.py", '# mgt-test: macos\n')
    write("tests/test_core_model.py", "# mgt-test: macos\n")
    write("tests/native_speed_preview/fixture_scenarios.json", '[{"id":"alpha-preview","module":"alpha","start":2,"away":1,"readback":"setting"}]')
    # Old Python peers and frontends are no longer preview inputs.
    write("Modules/alpha/tests/test_peer.py", "pass\n")
    base = commit()

    def plan(previous, *, full=False, mode="--native-preview-plan"):
        return planned(root, previous, mode, full=full)

    cases = [
        ("Sources/Core/Slider.swift", "class Slider {}", True),
        ("Modules/alpha/frontend/Speed.swift", "class Speed {}", False),
        ("Modules/beta/frontend/Speed.swift", "class Speed {}", False),
        ("Modules/alpha/tests/test_peer.py", "print('changed preview peer')\n", False),
        ("Modules/alpha/tests/test_unrelated.py", "pass\n", False),
        ("Modules/alpha/data/catalog.json", '{"new":1}', True),
        ("Modules/beta/data/catalog.json", '{"new":1}', False),
        ("Modules/alpha/commands.json", '[{"name":"status"}]', True),
        ("Modules/beta/commands.json", '[{"name":"status"}]', False),
        ("Modules/alpha/worker/Unrelated.swift", "class Worker {}", False),
        ("tests/fixtures/swift/NativeAccessibility.swift", "struct Probe {}", False),
        ("tests/fixtures/swift/TrainerBackendFixture.swift", "struct Probe {}", False),
        ("tests/fixtures/swift/InMemoryDefaults.swift", "class Defaults {}", True),
        ("Tools/BindingGenerator/Renderer.swift", "enum Renderer {}", False),
        ("Tools/BindingGenerator/Validation.swift", "enum Validation {}", True),
        ("Tools/BuildSupport/BuildIO.swift", "enum IO {}", True),
        ("Tools/BuildSupport/ModuleManifestContract.swift", "enum Contract {}", True),
        (".github/actions/macos-python/action.yml", "name: pinned Python", False),
        ("Tools/python_runtime.json", "{}", False),
        ("Tools/ci_prerequisites/python.sh", "#!/bin/bash\ntrue\n", False),
        ("Tools/BuildSupport/PackManifest.swift", "enum PackManifest {}", True),
        ("Tools/BuildSupport/run.sh", "#!/bin/bash\ntrue\n", True),
        ("Info.plist", "<plist/>", False),
        ("AppIcon.icns", "icon", False),
        ("Resources/Assets.xcassets/AccentColor.colorset/Contents.json", "{}", False),
        ("Tools/BuildSupport/InfoPlist.swift", "enum CoreInfo {}", False),
        ("Tools/BuildSupport/AssetCatalog.swift", "enum WorkerAndAppHashes {}", True),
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
        preview = plan(base)
        assert preview["run"] is required and set(preview) == {"run", "reason"}, (path, preview)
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
    assert regular["scopes"] == ["beta"] and regular["packs"] == ["beta"] and not regular["app"], regular

    assert plan(head, full=True)["run"]
    assert not plan(head)["run"]
    assert plan("missing-base")["run"]
    # Missing or malformed scenario metadata is not an unselected check.
    write("tests/native_speed_preview/fixture_scenarios.json", "not-json")
    malformed = commit()
    assert route(root, head, "--native-preview-plan").returncode != 0
    (root / "tests/native_speed_preview/fixture_scenarios.json").unlink()
    commit()
    assert route(root, malformed, "--native-preview-plan").returncode != 0
    print("native_speed_preview_routing_ok")


def check_native_preview_deployment(work: Path) -> None:
    # Run the actual Core-only fixture staging and native pack integrity tools
    # without compiling a Mac App on the Linux runner.
    from build_support_fixture import compile_build_tool

    preview = REPO / "tests/native_speed_preview"
    declarations = [
        REPO / "Tools/BuildSupport" / f"{name}.swift"
        for name in ("Manifest", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")
    ]
    prepare = work / "prepare"
    subprocess.run(["swiftc", *declarations, REPO / "Tools/BuildSupport/BuildIO.swift",
                    preview / "prepare_workbench.swift", "-o", prepare], check=True, timeout=120)
    staged = work / "fixture"
    staged.mkdir()
    subprocess.run([prepare, REPO, staged], check=True, timeout=120)
    subprocess.run(["swift", preview / "prepare_project.swift", staged], check=True, timeout=60)
    scenarios = json.loads((preview / "fixture_scenarios.json").read_text())
    assert len(scenarios) == 3 and len({row["module"] for row in scenarios}) == 3
    paths = (staged / "FixturePaths.swift").read_text()
    nonces = dict(re.findall(r'"([a-z0-9_-]+:(?:en|zh-CN))": "([A-F0-9-]{36})"', paths))
    assert set(nonces) == {f"{scenario['id']}:{locale}" for scenario in scenarios for locale in ("en", "zh-CN")}
    assert len(set(nonces.values())) == 6
    for key, nonce in nonces.items():
        home = staged / "peers" / key.split(":")[0] / f"home-{nonce}"
        assert home.is_dir() and not any(home.iterdir()), home
    floors = [json.loads((REPO / "app.json").read_text())["minimumMacOS"]]
    tool = compile_build_tool(work / "verify-pack")
    for scenario in scenarios:
        module = REPO / "Modules" / scenario["module"]
        actual = json.loads((module / "module.json").read_bytes())
        floor = (actual.get("frontend") or actual.get("buildRequirements", {})).get("minimumMacOS", "26.0")
        floors.append(floor)
        folder = staged / "peers" / scenario["id"]
        source, pack = folder / "source", folder / "pack"
        declaration = json.loads((source / "module.json").read_bytes())
        assert "frontend" not in declaration and declaration["buildRequirements"]["minimumMacOS"] == floor
        assert declaration["hostCapabilities"]["workbench"] == actual["hostCapabilities"]["workbench"]
        assert (source / "commands.json").read_bytes() == (module / actual["commandContract"]["metadata"]).read_bytes()
        assert json.loads((pack / "preview-seed.json").read_bytes()) == scenario
        expected = {"preview-seed.json"}
        for resource in actual["appResources"]:
            relative = resource["source"]
            if relative.startswith("@supportedBuild/"):
                relative = actual["supportedBuild"]["referenceDirectory"] + "/" + relative.removeprefix("@supportedBuild/")
            src = module / relative
            dest = resource["destination"]
            expected.add(dest)
            if src.is_dir():
                for asset in src.rglob("*"):
                    if asset.is_file():
                        assert (pack / dest / asset.relative_to(src)).read_bytes() == asset.read_bytes()
            else:
                assert (pack / dest).read_bytes() == src.read_bytes()
        assert {entry["destination"] for entry in declaration["appResources"]} == expected
        worker = pack / "worker/preview-worker"
        worker.parent.mkdir()
        worker.write_bytes(b"#!/bin/sh\nexit 0\n")
        worker.chmod(0o755)
        subprocess.run([tool, "emit-pack-manifest", "--manifest", source / "module.json", "--pack-dir", pack,
                        "--worker", "worker/preview-worker"], cwd=REPO, check=True, capture_output=True)
        subprocess.run([tool, "verify-pack", pack], cwd=REPO, check=True, capture_output=True)
        sealed = json.loads((pack / "pack.json").read_bytes())
        assert sealed["id"] == scenario["module"] and sealed["worker"]["path"] == "worker/preview-worker"
        assert sealed["capabilities"]["workbench"] == actual["hostCapabilities"]["workbench"]
        assert not sealed["capabilities"]["recoversLostOutcomes"]

    minimum = max(floors, key=lambda value: tuple(map(int, value.split("."))))
    plist = plistlib.loads((staged / "WorkbenchPreview.app/Contents/Info.plist").read_bytes())
    package = (staged / "staged-workbench/MacGamingTrainer/Package.swift").read_text()
    project = (staged / "NativeSpeedPreview.xcodeproj/project.pbxproj").read_text()
    assert plist["LSMinimumSystemVersion"] == minimum
    assert f'.macOS("{minimum}")' in package
    assert re.findall(r'MACOSX_DEPLOYMENT_TARGET = "([^"]+)"', project) == [minimum] * 3
    assert "__MGT_PREVIEW_MINIMUM_MACOS__" not in project
    graph = json.loads(subprocess.check_output(["swift", "package", "--package-path",
                        str(staged / "staged-workbench/MacGamingTrainer"), "dump-package"], text=True, timeout=60))
    assert {target["name"] for target in graph["targets"]} == {"TrainerCore", "WorkbenchPreview"}
    assert not (staged / "staged-workbench/MacGamingTrainer/Modules").exists()
    print("native_preview_deployment_ok", minimum, "three verified packs, fixed Core-only graph")


def discovered(root: Path, *args: str) -> list[str]:
    return subprocess.check_output(["bash", root / "Tools/test_platform.sh", *args], text=True).splitlines()


def weights(root: Path, *scopes: str) -> dict[str, int]:
    return json.loads("".join(discovered(root, "--macos-weights", *scopes)))


def check_discovery(root: Path) -> None:
    """Only tracked tests run, in the scope that owns them and on the platforms they declare."""
    git, write, _commit = fixture_repository(root)
    local = "Modules/alpha/tests/test_local.py"
    shared = "tests/test_shared.py"
    for name in ("test_platform.sh", "test_platform.swift"):
        write(f"Tools/{name}", (REPO / "Tools" / name).read_text())
    write("Tools/test_platform_weights.json", json.dumps({shared: 40}))
    write("Modules/alpha/module.json", '{"id": "alpha"}')
    write("Modules/alpha/tests/test_untracked.py", MAC)
    write(local, MAC)
    write(shared, "pass\n")
    git("add", "--", local, shared)
    for platform, scope, tests in (
        ("macos", "all", [local]), ("macos", "alpha", [local]), ("macos", "core", []),
        ("linux", "all", [shared]),
    ):
        assert discovered(root, platform, "--scope", scope) == tests, (platform, scope)
    assert weights(root, "core", "alpha") == {"alpha": 5}
    write(shared, "#!/usr/bin/env python3\n# mgt-test: both\n")
    for platform, alpha in (("linux", []), ("macos", [local])):
        assert discovered(root, platform, "--scope", "core") == [shared]
        assert discovered(root, platform, "--scope", "alpha") == alpha
    assert weights(root, "core", "alpha") == {"alpha": 5, "core": 40}
    # Both routes must inspect the fixture's modified checkout, not the
    # source directory from which the native tool was compiled.
    compiled = dict(os.environ)
    if not compiled.get("MGT_TEST_PLATFORM_TOOL"):
        tool = root / "test-platform"
        subprocess.run(["bash", REPO / "Tools/test_platform.sh", "--compile", tool], check=True, timeout=90)
        compiled["MGT_TEST_PLATFORM_TOOL"] = str(tool)
    interpreted = {key: value for key, value in compiled.items() if key != "MGT_TEST_PLATFORM_TOOL"}
    args = ["bash", root / "Tools/test_platform.sh", "macos", "--scope", "all"]
    assert subprocess.check_output(args, text=True, env=interpreted) == subprocess.check_output(
        args, text=True, env=compiled,
    )


def check_independent_pack_routes(root: Path) -> None:
    git, write, commit = fixture_repository(root)
    all_packs = ("alpha", "beta", "gamma", "transitional")
    scopes = ("core", *all_packs)
    # Even a configured module may not silently disappear into the removed
    # bundled path. Reject a nonempty product, then a frontend-less product
    # which still has a legacy module.
    write("app.json", json.dumps({"modules": ["alpha"]}))
    for owner in all_packs:
        write(f"Modules/{owner}/module.json", json.dumps(pack_declaration(owner)))
        write(f"Modules/{owner}/workbench.json", "{}")
        write(f"Modules/{owner}/tests/test_worker.py", MAC)
    write("Modules/transitional/module.json", json.dumps({**pack_declaration("transitional"),
                                                            "frontend": {"swiftModule": "Legacy"}}))
    write("tests/test_core.py", MAC)
    prior = commit()
    for mode in ("--artifacts", "--macos-plan", "--plan"):
        rejected = route(root, prior, mode, full=True)
        assert rejected.returncode != 0 and "Core-only product requires app.json modules to be empty" in rejected.stderr, rejected
    write("app.json", json.dumps({"modules": []}))
    incomplete = commit()
    for mode in ("--artifacts", "--macos-plan", "--plan"):
        rejected = route(root, prior, mode)
        assert rejected.returncode != 0 and "Core-only product requires independently declared packs" in rejected.stderr, rejected
        rejected = route(root, incomplete, mode, full=True)
        assert rejected.returncode != 0 and "Core-only product requires independently declared packs" in rejected.stderr, rejected
    write("Modules/transitional/module.json", json.dumps(pack_declaration("transitional")))
    cutover = commit()

    def check(base: str, *, app=False, packs=(), scopes=(), full=False, event="push") -> None:
        artifacts = planned(root, base, "--artifacts", full=full, event=event)
        assert (artifacts["app"], artifacts["packs"]) == (app, list(packs)), artifacts
        mac = planned(root, base, "--macos-plan", full=full, event=event)
        assert mac["app"] == app and mac["packs"] == list(packs), mac
        assert mac["scopes"] == list(scopes), mac
        linux = planned(root, base, "--plan", full=full, event=event)
        assert linux["scopes"] == list(scopes) and linux["packs"] == list(packs), linux

    check(prior, app=True, packs=all_packs, scopes=scopes)
    # Core bundle metadata / packaging inputs do not change independent
    # game workers or the mounted Core/Pack fixture. No special-case parser
    # for individual version fields is needed.
    for path in ("Info.plist", "AppIcon.icns", "Resources/Assets.xcassets/AccentColor.colorset/Contents.json",
                 "Sources/App.swift", "build.sh", "Tools/build_app_products.sh", "Tools/BuildSupport/InfoPlist.swift"):
        write(path, "Core-owned build input")
        newer = commit()
        for event in ("push", "pull_request"):
            check(cutover, app=True, scopes=("core",), event=event)
        cutover = newer
    write("Info.plist", "Core version change")
    write("Modules/beta/worker/OnlyBeta.swift", "let worker = 1")
    mixed_product = commit()
    check(cutover, app=True, packs=("beta",), scopes=("core", "beta"))

    write("Modules/alpha/tests/test_worker.py", MAC + 'from artifact_helper import value\n')
    write("tests/artifact_helper.py", "value = 1")
    shared_test = commit()
    write("AppIcon.icns", "new icon")
    write("tests/artifact_helper.py", "value = 2")
    mixed_core_test = commit()
    check(shared_test, app=True, scopes=("core", "alpha"))

    for path in ("Sources/Backend/WorkerRuntime.swift",):
        write(path, "Shared pack runtime input")
        newer = commit()
        check(mixed_core_test, packs=all_packs, scopes=scopes)
        mixed_core_test = newer
    # An unreferenced native input does not build unrelated Packs. Native
    # transitive consumer coverage is exercised by the production graph fixture.
    for path in ("Native/CommandMailbox/Bridge.c", "Native/ProcessTimeWarp/Clock.c"):
        write(path, "/* not a declared producer input */")
        newer = commit()
        check(mixed_core_test, scopes=("core",))
        mixed_core_test = newer
    # Shared product configuration remains broad and uncertain paths fail closed.
    write("app.json", json.dumps({"modules": [], "minimumMacOS": "27"}))
    cutover = commit()
    check(mixed_core_test, app=True, packs=all_packs, scopes=scopes)
    write("Modules/beta/workbench.json", '{"version": 1}')
    beta = commit()
    for event in ("push", "pull_request"):
        check(cutover, packs=("beta",), scopes=("beta",), event=event)
    write("Modules/gamma/workbench.json", '{"version": 1}')
    gamma = commit()
    check(cutover, packs=("beta", "gamma"), scopes=("beta", "gamma"))
    check(beta, packs=("gamma",), scopes=("gamma",))
    write("Modules/alpha/worker/Worker.swift", "let value = 1")
    write("Modules/beta/workbench.json", '{"version": 2}')
    mixed = commit()
    check(gamma, packs=("alpha", "beta"), scopes=("alpha", "beta"))
    write("Sources/Core/Runtime/Contract.swift", "let value = 2")
    shared = commit()
    for event in ("push", "pull_request"):
        check(mixed, app=True, scopes=("core",), event=event)
    check(shared, app=True, packs=all_packs, scopes=scopes, full=True)
    write("Modules/beta/tests/test_worker.py", MAC + "assert True")
    cutover = commit()
    check(shared, scopes=("beta",))
    for owner in all_packs:
        write(f"Modules/{owner}/workbench.json", '{"version": 5}')
        newer = commit()
        for event in ("push", "pull_request"):
            check(cutover, packs=(owner,), scopes=(owner,), event=event)
        cutover = newer
    write("Sources/Core/Runtime/Contract.swift", "let value = 3")
    core_change = commit()
    for event in ("push", "pull_request"):
        check(cutover, app=True, scopes=("core",), event=event)
    check(core_change, app=True, packs=all_packs, scopes=scopes, full=True)

    # This one mounted journey needs the actual signed pack candidates.
    # Test-only changes select the same pack job without a Core App build.
    write("Modules/alpha/tests/pack_parity/AlphaPackParity.swift", "let receipt = 1")
    owner_parity = commit()
    for event in ("push", "pull_request"):
        check(core_change, packs=("alpha",), scopes=("alpha",), event=event)
    write("Modules/gamma/tests/pack_parity/prepare.py", "pass")
    mixed_parity = commit()
    check(core_change, packs=("alpha", "gamma"), scopes=("alpha", "gamma"))
    check(owner_parity, packs=("gamma",), scopes=("gamma",))
    write("Modules/beta/worker/Worker.swift", "let value = 4")
    mixed_source = commit()
    check(owner_parity, packs=("beta", "gamma"), scopes=("beta", "gamma"))
    write("tests/stage5_pack_parity.py", "pass")
    shared_parity = commit()
    check(mixed_source, packs=all_packs, scopes=("core",))
    write("tests/fixtures/swift/pack_parity/MountedPackParity.swift", "let receipt = 2")
    shared_helper = commit()
    check(shared_parity, packs=all_packs, scopes=("core",))
    write("Modules/alpha/tests/test_worker.py", MAC + "assert 3")
    ordinary = commit()
    check(shared_helper, scopes=("alpha",))
    write("Modules/alpha/tests/pack_parity/README.md", "Fixture notes")
    commit()
    check(ordinary, scopes=("alpha",))

    # A Linux entry is also imported by the mounted fixture. Unrelated
    # business commands with the same name as its entrypoint aren't edges.
    live = "Modules/alpha/tests/test_live_commands.py"
    helper = "Modules/alpha/tests/fixtures/live_fixture.py"
    write(live, "from fixtures.live_fixture import peer")
    write(helper, "peer = 1")
    write("Modules/alpha/tests/pack_parity/prepare.py", "from test_live_commands import peer")
    write("Modules/beta/worker/Actions.swift", 'let command = "prepare"')
    write("Modules/alpha/tools/fields.py", '"""See test_live_commands.py"""')
    before = commit()
    write(live, "from fixtures.live_fixture import peer as other")
    changed = commit()
    check(before, packs=("alpha",), scopes=("alpha",))
    write(helper, "peer = 2")
    local = commit()
    check(changed, packs=("alpha",), scopes=("alpha",))
    write("Modules/gamma/tests/pack_parity/prepare.py", "from test_live_commands import peer")
    cross = commit()
    write(live, "from fixtures.live_fixture import peer")
    commit()
    check(cross, packs=("alpha", "gamma"), scopes=("alpha", "gamma"))


def check_core_independence(root: Path) -> None:
    """Full Core is fixed-cost in owner builds/journeys, even at 100 Packs."""
    git, write, commit = fixture_repository(root)
    write("app.json", json.dumps({"modules": []}))
    write("tests/test_core.py", MAC)
    ui = "Sources/Core/UI/TrainerShell.swift"
    interface = "Sources/Core/Runtime/TrainerBackendSession.swift"
    shared = "Sources/Core/Runtime/BackendWire.swift"
    info = {"CFBundleIdentifier": "com.example.trainer", "CFBundleShortVersionString": "0.7.0",
            "CFBundleVersion": "13", "LSUIElement": True}
    write("Info.plist", plistlib.dumps(info).decode())
    write(ui, "let version = 0")
    write(interface, "let version = 0")
    write(shared, "let version = 0")
    base = commit()
    existing = []
    for count in (10, 50, 100):
        for i in range(len(existing), count):
            owner = f"game_{i:03d}"
            existing.append(owner)
            module = pack_declaration(owner)
            module["appResources"] = [{"source": "data/editor.json", "destination": "workbench.json"}]
            write(f"Modules/{owner}/module.json", json.dumps(module))
            workbench = {"management": {"fileTransform": {}}} if owner == "game_000" else {}
            write(f"Modules/{owner}/data/editor.json", json.dumps(workbench))
            write(f"Modules/{owner}/tests/test_worker.py", MAC)
        base = commit()
        write(ui, f"let version = {count}")
        end = commit()
        for mode in ("--plan", "--macos-plan"):
            private = planned(root, base, mode)
            assert private["app"] and private["scopes"] == ["core"], private
            assert private["packs"] == private["pack_batches"] == [], private
            assert private["compatibility"] == "representative", private
            assert private["macos_jobs"] == [{"name": "core", "scopes": ["core"]}]
        full = planned(root, end, "--macos-plan", full=True)
        assert full["packs"] == existing and full["scopes"] == ["core", *existing]
        assert full["compatibility"] == "all"
        assert [p for batch in full["pack_batches"] for p in batch["packs"]] == existing
        assert all(len(batch["packs"]) <= 5 for batch in full["pack_batches"])
        all_jobs = [p for lane in full["macos_jobs"] for p in lane["scopes"]]
        assert sorted(all_jobs) == sorted(full["scopes"]) and len(all_jobs) == len(full["scopes"])
        assert all(len(lane["scopes"]) <= 5 for lane in full["macos_jobs"])
        base = end
    release = planned(root, base, "--macos-plan", core_release=True, event="workflow_dispatch")
    assert release["app"] and release["packs"] == release["pack_batches"] == []
    assert release["scopes"] == ["core"] and release["compatibility"] == "all"
    for presentation in ("Sources/Core/Save/TrainerSaveEditorView.swift", "Sources/Core/Save/TrainerSaveManagerView.swift",
                         "Sources/Core/Save/TrainerSaveRecoveryView.swift", "Sources/Core/Host/TrainerPresentationLanguage.swift"):
        write(presentation, "let version = 1")
        end = commit()
        p = planned(root, base, "--macos-plan")
        assert p["app"] and p["packs"] == [] and p["scopes"] == ["core"] and p["compatibility"] == "representative", p
        base = end
    for capability_path, mode in (
        ("Sources/Core/Pack/TrainerFileTransformWindow.swift", "all"),
        ("Sources/Core/Pack/TrainerFileTransformEditor.swift", "representative"),
        ("Sources/Core/Input/TrainerFileTransformCatalog.swift", "all"),
    ):
        write(capability_path, "let version = 1")
        end = commit()
        for platform in ("--plan", "--macos-plan"):
            p = planned(root, base, platform)
            assert p["app"] and p["packs"] == [] and p["scopes"] == ["core", "game_000"], p
            assert p["compatibility"] == mode, p
        base = end
    for contract in ("Sources/Core/Pack/TrainerPackModel.swift", "Sources/Core/Pack/TrainerPackGame.swift",
                     "Sources/Core/Pack/TrainerPackManagement.swift", "Sources/Core/Pack/TrainerPackShortcutActions.swift",
                     "Sources/Core/Pack/TrainerPackInputs.swift", "Sources/Core/Host/TrainerHost.swift"):
        write(contract, "let version = 1")
        end = commit()
        p = planned(root, base, "--macos-plan")
        assert p["app"] and p["packs"] == [] and p["scopes"] == ["core"] and p["compatibility"] == "all", p
        base = end
    write(interface, "let version = 1")
    end = commit()
    p = planned(root, base, "--macos-plan")
    assert p["app"] and p["packs"] == [] and p["scopes"] == ["core"] and p["compatibility"] == "all", p
    write(shared, "let version = 1")
    shared_end = commit()
    p = planned(root, end, "--macos-plan")
    assert p["app"] and p["packs"] == existing and p["scopes"] == ["core", *existing] and p["compatibility"] == "all", p
    write("tests/fixtures/pack_compatibility/releases.json", "{}")
    fixture_end = commit()
    p = planned(root, shared_end, "--macos-plan")
    assert not p["app"] and p["packs"] == [] and p["scopes"] == ["core"] and p["compatibility"] == "all", p
    write("tests/fixtures/core_compatibility/release.json", "{}")
    reverse_end = commit()
    p = planned(root, fixture_end, "--macos-plan")
    assert not p["app"] and p["packs"] == existing and p["scopes"] == ["core"] and p["compatibility"] == "none", p
    write("tests/released_pack_compatibility.py", "pass")
    shared_helper_end = commit()
    p = planned(root, reverse_end, "--macos-plan")
    assert not p["app"] and p["packs"] == existing and p["scopes"] == ["core"] and p["compatibility"] == "all", p
    write("tests/test_delivered_archive_macos.py", MAC)
    end = commit()
    p = planned(root, shared_helper_end, "--macos-plan")
    assert p["app"] and p["packs"] == [] and p["scopes"] == ["core"] and p["compatibility"] == "none", p
    info["CFBundleShortVersionString"], info["CFBundleVersion"] = "0.7.1", "14"
    write("Info.plist", plistlib.dumps(info).decode())
    version_end = commit()
    p = planned(root, end, "--macos-plan")
    assert p["run"] and p["app"] and p["packs"] == p["scopes"] == p["macos_jobs"] == [] and p["compatibility"] == "none", p
    linux = planned(root, end, "--plan")
    assert not linux["run"] and linux["scopes"] == [], linux
    release = planned(root, end, "--macos-plan", core_release=True)
    assert release["app"] and release["scopes"] == ["core"] and release["compatibility"] == "all", release
    info["CFBundleIdentifier"] = "com.example.changed"
    write("Info.plist", plistlib.dumps(info).decode())
    info_end = commit()
    p = planned(root, version_end, "--macos-plan")
    assert p["app"] and p["packs"] == [] and p["scopes"] == ["core"], p
    info["CFBundleVersion"] = "15"
    info["LSUIElement"] = 1
    write("Info.plist", plistlib.dumps(info).decode())
    typed_info_end = commit()
    p = planned(root, info_end, "--macos-plan")
    assert p["app"] and p["scopes"] == ["core"], p
    write("Modules/game_000/worker/Worker.swift", "let value = 1")
    end = commit()
    p = planned(root, typed_info_end, "--macos-plan")
    assert not p["app"] and p["packs"] == ["game_000"] and p["scopes"] == ["game_000"] and p["compatibility"] == "none", p
    write("README.md", "docs only")
    docs_end = commit()
    p = planned(root, end, "--macos-plan")
    assert not p["run"] and p["packs"] == [] and p["compatibility"] == "none", p
    write("Unknown.toml", "unclassified")
    commit()
    p = planned(root, docs_end, "--macos-plan")
    assert p["app"] and p["packs"] == existing and p["compatibility"] == "all", p


def check_linux_event_policy(root: Path) -> None:
    """Run the workflow's actual shell with the real router over whole Git ranges."""
    workflow = (REPO / ".github/workflows/linux-contracts.yml").read_text()
    mac = (REPO / ".github/workflows/build2-macos.yml").read_text()

    def condition(source: str, job: str) -> str:
        section = re.split(r"\n  [A-Za-z0-9_-]+:\n", source.split(f"\n  {job}:\n", 1)[1], maxsplit=1)[0]
        return next(line.strip().removeprefix("if: ") for line in section.splitlines()
                    if line.strip().startswith("if: "))

    # Drafts intentionally defer both the planner and aggregate, just like Mac.
    # Ready-for-review reuses the same head but starts a fresh required check.
    assert condition(workflow, "scope") == condition(mac, "scope")
    assert condition(workflow, "backend-contracts") == condition(mac, "build")
    assert "types: [opened, reopened, synchronize, ready_for_review]" in workflow
    full_policy = next(line.strip() for line in workflow.splitlines() if "MGT_CI_FULL:" in line)
    assert "'workflow_dispatch'" in full_policy and "'full-ci'" in full_policy
    assert "'push'" not in full_policy and "!= 'pull_request'" not in full_policy, full_policy
    # Scoped main ranges must not share a concurrency group. GitHub replaces
    # waiting runs even with cancel-in-progress disabled.
    assert "github.event.pull_request.number || format('{0}-{1}', github.event_name, github.run_id)" in workflow
    assert "cancel-in-progress: ${{ github.event_name == 'pull_request' }}" in workflow
    assert "PUSH_BEFORE: ${{ github.event.before }}" in workflow
    step = workflow.split("      - name: Decide scopes\n", 1)[1].split("\n  checks:", 1)[0]
    script = textwrap.dedent(step.split("        run: |\n", 1)[1])
    git, write, commit = fixture_repository(root)
    write("Modules/alpha/module.json", json.dumps({
        **pack_declaration("alpha"), "supportedBuild": {"referenceDirectory": "evidence/build1"},
        "appResources": [{"source": "@supportedBuild/packaged.md", "destination": "packaged.md"}],
    }))
    write("Modules/alpha/evidence/build1/packaged.md", "packaged\n")
    write("app.json", json.dumps({"modules": []}))
    write("tests/test_core.py", "pass\n")
    write("Modules/alpha/tests/test_alpha.py", "pass\n")
    write("Modules/beta/module.json", json.dumps(pack_declaration("beta")))
    write("Modules/beta/tests/test_beta.py", "pass\n")
    # Only bypass compilation; every policy decision still uses the actual native router.
    wrapper = "exec " + shlex.quote(str(ROUTER)) + ' "$@" "$PWD" ' + shlex.quote(str(WEIGHTS)) + "\n"
    write("Tools/ci_scope.sh", wrapper)
    initial = commit()

    def run(before: str, expected: list[str], *, event: str = "push", full: bool = False,
            sha: str | None = None, failure: str | None = None, checkout: Path | None = None) -> None:
        checkout = checkout or root
        output, summary = checkout / "output", checkout / "summary"
        output.write_text("")
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
            cwd=checkout, env={**os.environ, "GITHUB_EVENT_NAME": event, "PUSH_BEFORE": before,
                           "GITHUB_SHA": sha or subprocess.check_output(
                               ["git", "-C", checkout, "rev-parse", "HEAD"], text=True).strip(), "MGT_CI_FULL": str(int(full)),
                           "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(summary)},
            capture_output=True, text=True, timeout=45,
        )
        if failure:
            assert result.returncode != 0 and failure in result.stderr, result
            assert not output.read_text(), result
            output.unlink()
            return
        assert result.returncode == 0, (before, event, result.stdout, result.stderr)
        plan = dict(line.split("=", 1) for line in output.read_text().splitlines())
        assert json.loads(plan["scopes"]) == expected, (before, event, plan)
        assert plan["run"] == str(bool(expected)).lower(), plan
        assert sorted(scope for lane in json.loads(plan["lanes"]) for scope in lane["scopes"]) == sorted(expected), plan
        output.unlink()
        summary.unlink()

    all_scopes = ["core", "alpha", "beta"]
    write("README.md", "readme\n")
    first_docs = commit()
    write("docs/guide.md", "guide\n")
    second_docs = commit()
    run(initial, [])  # Multiple docs commits, not merely a docs tip.
    run(first_docs, [])
    run("", all_scopes)
    run("0" * 40, all_scopes)
    run("f" * 40, all_scopes)
    run(second_docs, all_scopes)  # Empty diff is not proof of docs-only.
    run(initial, all_scopes, sha=initial)  # Event/checkout mismatch fails closed.
    run(initial, all_scopes, event="workflow_dispatch", full=True)
    run("", [], event="pull_request", full=False)
    run("", all_scopes, event="pull_request", full=True)
    # A real classifier failure (raw changed symlink) retains full checks.
    (root / "docs/link.md").symlink_to("guide.md")
    commit()
    run(second_docs, all_scopes)
    git("reset", "--hard", second_docs)
    # Fetch the actual event base when checkout's depth does not include it.
    git("branch", "docs-push", second_docs)
    with tempfile.TemporaryDirectory(prefix="mgt-ci-shallow-") as temporary:
        shallow = Path(temporary) / "checkout"
        subprocess.run(["git", "clone", "-q", "--depth=1", "--branch=docs-push", root.as_uri(), shallow], check=True)
        run(initial, [], checkout=shallow)
        assert subprocess.check_output(["git", "-C", shallow, "rev-parse", "--is-shallow-repository"], text=True).strip() == "false"
    # A docs-only verdict never bypasses the normal planner's path guard.
    write("docs/reference/alpha/guide.md", "forbidden old module docs location\n")
    commit()
    run(second_docs, [], failure="docs/reference/alpha")
    git("reset", "--hard", second_docs)
    write("Modules/alpha/worker/Adapter.swift", "struct Adapter {}\n")
    code = commit()
    write("README.md", "docs tip after code\n")
    commit()
    run(second_docs, ["alpha"])  # Never skip the earlier code commit in a push.
    run(code, [])
    before_packaged = git("rev-parse", "HEAD")
    write("Modules/alpha/evidence/build1/packaged.md", "changed packaged\n")
    packaged = commit()
    run(before_packaged, ["alpha"])  # Markdown shipped in a product is not docs-only.
    write("Modules/beta/worker/Adapter.swift", "struct Adapter {}\n")
    both = commit()
    run(packaged, ["beta"])
    run(second_docs, ["alpha", "beta"])
    write("Sources/Backend/Shared.swift", "struct Shared {}\n")
    shared = commit()
    run(both, all_scopes)
    git("checkout", "--orphan", "unrelated")
    git("rm", "-rf", ".")
    write("README.md", "unrelated\n")
    unrelated = commit()
    git("checkout", "--detach", shared)
    assert git("rev-parse", "HEAD") == shared
    assert subprocess.run(["git", "-C", root, "merge-base", "--is-ancestor", unrelated, "HEAD"],
                          capture_output=True).returncode == 1
    run(unrelated, all_scopes)  # A valid but nonancestor event range is not trusted.




def check_lane_bipartition(root: Path) -> None:
    """Whole-scope bipartition is deterministic on ties, beats greedy, and covers every ordered subset once."""
    import itertools
    git, write, commit = fixture_repository(root)
    modules = ["alpha", "beta", "delta", "epsilon", "gamma"]
    scopes = ("core", *modules)
    write("app.json", json.dumps({"modules": []}))
    write("tests/test_core.py", MAC)
    for mod in modules:
        write(f"Modules/{mod}/module.json", json.dumps(pack_declaration(mod)))
        write(f"Modules/{mod}/workbench.json", "{}")
        write(f"Modules/{mod}/tests/test_{mod}.py", MAC)
    base = commit()

    def run_with_weights(weight_map: dict[str, int], *, base_ref: str = base, full: bool = True) -> list[dict]:
        script = root / "custom_weights.sh"
        script.write_text(
            "#!/usr/bin/env bash\n"
            "printf '%s\n' " + shlex.quote(json.dumps(weight_map, sort_keys=True)) + "\n"
        )
        script.chmod(0o755)
        return planned(root, base_ref, "--macos-plan", full=full, discovery=script)["macos_jobs"]

    # Exact bipartition beats greedy on [500, 400, 300, 300, 300]: {500, 400}=900 vs {300, 300, 300}=900.
    s0, s1, s2, s3, s4 = scopes[:5]
    opt_lanes = run_with_weights({s0: 500, s1: 400, s2: 300, s3: 300, s4: 300})
    assert opt_lanes == [
        {"name": f"{s0}+{s1}", "scopes": [s0, s1]},
        {"name": f"{s2}+{s3}+{s4}", "scopes": [s2, s3, s4]},
    ], opt_lanes

    # Deterministic tie-breaking on equal weights: input order preserved and repeated calls match.
    tie_weights = {s1: 350, s2: 350, s3: 350, s4: 350}
    tie_lanes = run_with_weights(tie_weights)
    assert tie_lanes == run_with_weights(tie_weights), tie_lanes
    assert tie_lanes == [
        {"name": f"{s1}+{s2}", "scopes": [s1, s2]},
        {"name": f"{s3}+{s4}", "scopes": [s3, s4]},
    ], tie_lanes

    # Every non-empty ordered subset of a fixed six-scope representative
    # corpus. Exhaustively exploring the repository's actual N would make a
    # shared Core test grow as 2**N.
    repo_weights = dict(zip(scopes, (418, 131, 91, 107, 202, 27)))
    for size in range(1, len(scopes) + 1):
        for subset in itertools.combinations(scopes, size):
            sub_weights = {s: repo_weights[s] for s in subset}
            lanes = run_with_weights(sub_weights)
            total = sum(sub_weights.values())
            if size == 1 or total <= 600:
                assert lanes == [{"name": "+".join(subset), "scopes": list(subset)}], (subset, lanes)
            else:
                assert len(lanes) == 2, (subset, lanes)
                assert all(lane["scopes"] for lane in lanes), (subset, lanes)
                assert all(lane["name"] == "+".join(lane["scopes"]) for lane in lanes), (subset, lanes)
                flat = [s for lane in lanes for s in lane["scopes"]]
                assert sorted(flat) == sorted(subset) and len(flat) == len(subset), (subset, lanes)
                for lane in lanes:
                    assert lane["scopes"] == [s for s in subset if s in lane["scopes"]], (subset, lane)
                assert lanes[0]["scopes"][0] == subset[0], (subset, lanes)

    # Full placement matches the exact bipartition of the fixed representative weights.
    full_lanes = run_with_weights(repo_weights)
    assert len(full_lanes) == 2 and sum(len(l["scopes"]) for l in full_lanes) == len(scopes), full_lanes
    assert len(full_lanes[0]["scopes"]) > 1 and full_lanes[0]["scopes"][0] == "core", full_lanes

def check_repository() -> None:
    """A full run covers every scope once, and discovery lists every tracked test where it declares."""
    modules = sorted(path.parent.name for path in (REPO / "Modules").glob("*/module.json"))
    scopes = ["core", *modules]
    plan, preview = (json.loads(subprocess.check_output(
        ["bash", REPO / "Tools/ci_scope.sh", "--base", "HEAD", mode], text=True, env={**os.environ, "MGT_CI_FULL": "1"},
    )) for mode in ("--macos-plan", "--native-preview-plan"))
    lanes = plan.pop("macos_jobs")
    assert plan.pop("compatibility") == "all"
    batches = plan.pop("pack_batches")
    assert [item for row in batches for item in row["packs"]] == modules
    assert all(0 < len(row["packs"]) <= 5 for row in batches)
    assert not json.loads((REPO / "app.json").read_text())["modules"]
    packs = modules
    assert plan == {
        "run": True, "scopes": scopes, "app": True, "reason": FULL_RUN,
        "packs": packs,
    }, plan
    assert preview["run"] is (REPO / "tests/native_speed_preview/fixture_scenarios.json").exists()
    assigned = [scope for lane in lanes for scope in lane["scopes"]]
    actual_weights = weights(REPO, *scopes)
    assert len(assigned) == len(set(assigned)) and sorted(assigned) == sorted(actual_weights), lanes
    if len(actual_weights) > 10:
        assert all(len(lane["scopes"]) <= 5 for lane in lanes), lanes
    assert all(lane == {"name": "+".join(lane["scopes"]), "scopes": lane["scopes"]} for lane in lanes), lanes

    paths = subprocess.check_output(
        ["git", "-C", REPO, "ls-files", ":(glob)tests/test_*.py", ":(glob)Modules/*/tests/test_*.py"], text=True,
    ).splitlines()
    declared = {}
    for path in paths:
        lines = (REPO / path).read_text().splitlines()
        header = lines[lines[0].startswith("#!")]
        declared[path] = header.split()[2:] if header.startswith("# mgt-test: ") else ["linux"]
    macos = [path for path in paths if declared[path][0] in ("macos", "both")]
    assert discovered(REPO, "macos", "--scope", "all") == macos
    assert discovered(REPO, "linux", "--scope", "all") == [path for path in paths if declared[path][0] in ("linux", "both")]

    seconds = json.loads((REPO / "Tools/test_platform_weights.json").read_text())
    owned = {scope: [path for path in macos if path.startswith("tests/" if scope == "core" else f"Modules/{scope}/")]
             for scope in scopes}
    assert weights(REPO, *scopes) == {
        scope: seconds.get(scope, sum(seconds.get(path, 5) for path in tests)) for scope, tests in owned.items() if tests
    }
    coverage = []
    for scope, tests in owned.items():
        coverage.extend("\t".join((path, *declared[path][1:])) for path in tests if declared[path][1:])
        if scope in packs:
            coverage.append(f"tests/stage5_pack_parity.py\tnative.stage5_pack_parity.{scope}\tstage5_pack_parity_scope_ok_{scope}")
    assert discovered(REPO, "macos", "--scope", "all", "--native-numeric-coverage") == coverage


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
with tempfile.TemporaryDirectory(prefix="mgt-ci-linux-events-") as temporary:
    check_linux_event_policy(Path(temporary))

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

with tempfile.TemporaryDirectory(prefix="mgt-ci-declared-module-") as temporary:
    check_declared_module_scopes(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-ci-independent-packs-") as temporary:
    check_independent_pack_routes(Path(temporary))

with tempfile.TemporaryDirectory() as temporary:
    check_core_independence(Path(temporary))
with tempfile.TemporaryDirectory() as temporary:
    check_product_inputs(Path(temporary), planned, fixture_repository)

with tempfile.TemporaryDirectory(prefix="mgt-ci-lane-bipartition-") as temporary:
    check_lane_bipartition(Path(temporary))

with tempfile.TemporaryDirectory(prefix="mgt-test-discovery-") as temporary:
    check_discovery(Path(temporary))
check_repository()
print("ci_scope_ok")
if shared_inputs_failed:
    raise SystemExit("CI shared input scenarios failed")
