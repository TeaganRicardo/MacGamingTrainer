"""CI scoping keeps shared coverage, and App builds follow build inputs, not test ownership."""

from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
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
from ci_checkout_inventory import check_repository
from ci_product_inputs_fixture import check_product_inputs
from ci_runner_fixture import check_required_gates, check_runners

REPO = Path(__file__).resolve().parents[1]
ROUTER_SCRATCH = tempfile.TemporaryDirectory(prefix="mgt-native-ci-router-")
ROUTER = Path(ROUTER_SCRATCH.name) / "router"
subprocess.run([
    "swiftc", "-whole-module-optimization", "-num-threads", "4", *sorted((REPO / "Tools/CIRouting").glob("*.swift")),
    *(REPO / "Tools/BuildSupport" / f"{name}.swift" for name in ("Manifest", "ProductInputPaths", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")),
    "-o", ROUTER,
], check=True, timeout=90)

# Match the CI job's compiled discovery for the real checkout and every
# synthetic index. Swift's interpreter can treat @native as a response file.
DISCOVERY_ENV = dict(os.environ)
if not DISCOVERY_ENV.get("MGT_TEST_PLATFORM_TOOL"):
    tool = Path(ROUTER_SCRATCH.name) / "test-platform"
    subprocess.run(["bash", REPO / "Tools/test_platform.sh", "--compile", tool], check=True, timeout=90)
    DISCOVERY_ENV["MGT_TEST_PLATFORM_TOOL"] = str(tool)

# Stands in for `Tools/test_platform.sh --macos-scopes SCOPE...`.
DISCOVERY = Path(ROUTER_SCRATCH.name) / "discovery.sh"
DISCOVERY.write_text(r"""
set -euo pipefail
shift
# One index read even in the 100-module replay. Include legacy declarations
# here because the scenarios also exercise base revisions predating headers.
git grep -lE '^(# mgt-test: |MGT_PLATFORM = ")(macos|both)' -- ':(glob)tests/test_*.py' ':(glob)Modules/*/tests/test_*.py' |
awk -F/ -v selected="$*" '
BEGIN { n = split(selected, ids, " ") }
$1 == "tests" { count["core"]++; next }
{ count[$2]++ }
END {
    sep = ""
    printf "["
    for(i = 1; i <= n; i++) if (count[ids[i]]) {
        printf "%s\"%s\"", sep, ids[i]
        sep = ","
    }
    print "]"
}' || [ "${PIPESTATUS[*]}" = "1 0" ]
""")

MAC = "# mgt-test: macos\n"
ALL = "core alpha beta"
TESTS_ONLY = "only tests or non-build documentation changed"
FULL_RUN = "full run; full run"


def route(root: Path, base: str, mode: str, *, full: bool = False, event: str = "push",
          discovery: Path = DISCOVERY, core_release: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(
        [ROUTER, "--base", base, mode, root, discovery], capture_output=True, text=True, timeout=25,
        env={**DISCOVERY_ENV, "MGT_CI_FULL": str(int(full)), "MGT_CI_CORE_RELEASE": str(int(core_release)), "GITHUB_EVENT_NAME": event},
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
        "macos_scopes": lanes.replace("+", " ").split(),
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
        # Disposable histories never need a background maintenance job per commit.
        git("-c", "maintenance.auto=false", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "commit", "-qm", "fixture")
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
        for resource in ("tests/fixtures/sample.json", "tests/sample_helper.py",
                         "tests/sample_journey_budgets.py", "tests/SwiftPM/Package.swift"):
            write(f"Modules/{owner}/{resource}", "{}\n")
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
    # Malformed or unplanned discovery cannot silently turn into a green matrix.
    injected = Path(ROUTER_SCRATCH.name) / "injected-discovery.sh"
    for owners in (["core", "core"], ["ghost"], ["beta", "alpha"]):
        injected.write_text(f"echo '{json.dumps(owners)}'\n")
        assert route(root, "HEAD", "--verify-plan", full=True, discovery=injected).returncode != 0

    # Pure Linux CI/docs changes never book a Mac, but mixed changes still cover their owner.
    prior = git("rev-parse", "HEAD")
    linux_workflow = "Tools/python_static_checks.py"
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
    write(".github/workflows/build2-macos.yml", "name: Verify\n")
    commit()
    expect_mac(linux_change, ALL, ONE_LANE, EVERY_APP, "full suite for shared workflow", event="pull_request")
    prior_wrapper = git("rev-parse", "HEAD")
    write("build.sh", "echo package\n")
    commit()
    expect_mac(prior_wrapper, "core", "core", "app", "isolated scopes (core); Core App-only build inputs", event="pull_request")
    expect_mac(linux_change, ALL, ONE_LANE, EVERY_APP, "full suite for shared workflow", event="push")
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

    # The Mac reader discovers the Linux case by directory, without naming
    # its stem. Check the actual files it reads through each history change.
    git("checkout", "-q", "--detach", base)
    case_file = "Modules/alpha/tests/test_cases_blue.py"
    reader = MAC + "from pathlib import Path\n"
    scan = 'print([p.read_text().strip() for p in cases.glob("test_cases_*.py")])\n'
    write(alpha_mac, reader + 'owner = "alpha"\n'
          'cases: Path = Path(__file__).resolve().parents[3].joinpath("Modules", owner, "tests")\n' + scan)
    prior = commit()
    for value in ["first", "changed", None]:
        if value is None:
            (root / case_file).unlink()
        else:
            write(case_file, f"# {value}\n")
        head = commit()
        actual = subprocess.check_output([sys.executable, "-IB", root / alpha_mac], text=True)
        assert actual.strip() == str([f"# {value}"] if value else [])
        expect(prior, "alpha", "alpha", "", f"isolated scopes (alpha); {TESTS_ONLY}")
        prior = head

    for path, local in (
        ("Path(__file__).resolve().parent", True),
        ('module / "tests"', True),
        ('(Path(__file__).resolve().parents[3] / "Modules" / "alpha" / "tests")', True),
        ('Path(__file__).resolve().parents[1].joinpath("tests")', True),
        ('Path(__file__).resolve().parents[1] / subdir', True),
        ('Path(__file__).resolve().parents[2].joinpath("alpha", "tests", ".")', True),
        ('Path(__file__).resolve().parents[2].joinpath("beta", "tests")', False),
        ('Path(__file__).resolve().parents[2].joinpath("alpha", "tests", "fixtures")', False),
        ('Path(__file__).resolve().parents[3] / "tests"', False),
        ('Path(__file__).resolve().parents[3] / "Modules" / "beta" / "tests"', False),
        ('Path(__file__).resolve().parent / "fixtures"', False),
    ):
        git("checkout", "-q", "--detach", base)
        write(alpha_mac, reader + 'module = Path(__file__).resolve().parents[1]\n'
              f'subdir = "tests"\ncases = {path}\n' + scan)
        prior = commit()
        write(case_file, "VALUE = 1\n")
        commit()
        if local:
            expect(prior, "alpha", "alpha", "", f"isolated scopes (alpha); {TESTS_ONLY}")
        else:
            expect(prior, "", "", "", "no macOS inputs")

    # A helper without a literal "tests" can read a computed sibling path.
    # Retain its consuming Mac suite across modules, without building Packs.
    git("checkout", "-q", "--detach", base)
    write("Modules/alpha/tests/collect_cases.py",
          'from pathlib import Path\nhere = Path(__file__).resolve().parent\n'
          'data = (here / ("test_cases_" + "blue.py")).read_text()\n')
    write(beta_mac, MAC + "from Modules.alpha.tests.collect_cases import data\n")
    write(case_file, "VALUE = 1\n")
    prior = commit()
    write(case_file, "VALUE = 2\n")
    commit()
    expect(prior, "alpha beta", "alpha+beta", "", f"isolated scopes (alpha, beta); {TESTS_ONLY}")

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
    for name in ("test_platform.sh", "test_platform.swift"):
        write(f"Tools/{name}", (REPO / "Tools" / name).read_text())
    discovery = root / "Tools/test_platform.sh"

    def expect(base, scope):
        verification = planned(root, base, "--verify-plan", event="pull_request", discovery=discovery)
        for plan in (verification["portable"], verification["mac"]):
            assert plan["run"] and plan["scopes"] == [scope], plan
            assert plan["macos_scopes"] == [scope], plan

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

    # Use real discovery here. Each top-level owner has independent Mac and
    # portable work and cannot collide with the legal GamePack ID "tool".
    write("Modules/tool/module.json", json.dumps({**pack_declaration("tool"), "appResources": []}))
    write("Modules/tool/tests/test_worker.py", MAC)
    for owner in ("sdk", "native", "tool"):
        write(f"tests/test_{owner}_contract.py", MAC)
    base = commit()
    for path, owner in [
        ("tests/test_sdk_contract.py", "@sdk"),
        ("tests/test_native_contract.py", "@native"),
        ("tests/test_tool_contract.py", "@tool"),
        ("Tools/ci_occupancy.py", "@tool"),
        ("Modules/tool/tests/test_worker.py", "tool"),
        ("tests/test_core_model.py", "core"),
    ]:
        write(path, MAC + "# owner change")
        current = commit()
        plan = planned(root, base, "--verify-plan", discovery=discovery)
        for platform in ("portable", "mac"):
            scope = plan[platform]
            assert scope["scopes"] == [owner] and not scope["packs"] and not scope["app"], plan
        assert [scope for row in plan["macos_jobs"] for scope in row["scopes"]] == [owner], plan
        base = current

    # Checkout inventory is checked during planning. Adding or removing
    # a test or changing its numeric marker still runs its own suite.
    native = "#!/usr/bin/env python3\n# mgt-test: macos model.layout layout_ok\n"
    for path, content in (
        ("tests/fixtures/Layout.swift", "enum Layout {}\n"),
        ("tests/test_core_model.py", native),
        ("tests/test_core_model.py", native + "print('layout_ok')\n"),
        ("tests/test_core_model.py", native.replace("layout_ok", "grid_ok")),
        ("tests/test_extra_model.py", MAC),
        ("tests/test_extra_model.py", None),
        # The planner must retain any Mac entry the compiled tool discovers,
        # including declaration lines separated from a shebang by form feed.
        ("tests/test_extra_model.py", "#!/usr/bin/env python3\f# mgt-test:both\npass\n"),
        ("tests/test_extra_model.py", None),
        ("tests/fixtures/model.pyi", "value: int\n"),
        ("tests/fixtures/model.pyi", "value: float\n"),
        ("tests/fixtures/model.pyi", None),
        ("Modules/tool/tests/test_worker.py", "# mgt-test: both\n"),
        ("Modules/tool/tests/test_worker.py", "# mgt-test: both\nprint('same owner')\n"),
        ("Modules/tool/tests/fixture.py", "value = 1\n"),
        ("Modules/tool/tools/fixture.pyi", "value: int\n"),
    ):
        if content is None:
            (root / path).unlink()
        else:
            write(path, content)
        current = commit()
        plan = planned(root, base, "--verify-plan", discovery=discovery)
        owner = "tool" if path.startswith("Modules/") else "core"
        assert plan["portable"]["scopes"] == [owner], (path, plan)
        assert plan["mac"]["scopes"] == [owner], (path, plan)
        base = current

    # A Linux entry can double as a fixture consumed by a Pack suite on
    # both platforms, even when the consumer never names the file itself.
    write("Modules/product/tests/test_product_model.py",
          '# mgt-test: both\nfrom pathlib import Path\nROOT = Path(__file__).resolve().parents[3]\n'
          'inputs = [p.read_text() for p in ROOT.glob("tests/test_*.py")]\n')
    base = commit()
    data = "tests/test_data.py"
    for content in ("value = 1\n", "value = 2\n", None):
        if content is None:
            (root / data).unlink()
        else:
            write(data, content)
        current = commit()
        plan = planned(root, base, "--verify-plan", discovery=discovery)
        assert plan["portable"]["scopes"] == ["core", "product"], plan
        assert plan["mac"]["macos_scopes"] == ["core", "product"], plan
        assert not plan["mac"]["packs"] and not plan["mac"]["app"], plan
        base = current

    # A shared entrypoint can export helpers too. Follow both direct and
    # transitive imports, including cycles, without building a signed Pack.
    source = "tests/test_tool_contract.py"
    write(source, "# mgt-test: both\nvalue = 1\n")
    write("Modules/product/tests/test_product_model.py", "# mgt-test: both\nfrom test_tool_contract import value\n")
    write("tests/shared.py", "import another\nfrom test_tool_contract import value\n")
    write("tests/another.py", "import shared\n")
    write("Modules/tool/tests/test_worker.py", "from shared import value\n")
    write("tests/stage5_pack_parity.py", 'owners = list((module / "tests" / "pack_parity").glob("*Parity.swift"))\n')
    base = commit()
    write(source, "# mgt-test: both\nvalue = 2\n")
    commit()
    plan = planned(root, base, "--verify-plan", discovery=discovery)
    assert plan["portable"]["scopes"] == ["@tool", "product", "tool"], plan
    assert plan["mac"]["scopes"] == ["@tool", "product"], plan
    assert not plan["mac"]["packs"] and not plan["mac"]["app"], plan

    # Exercise the real driver fixture too. Creating its private archive
    # probe must not turn every change under tests/ into a tooling request.
    driver = "tests/ci_runner_fixture.py"
    write(driver, (REPO / driver).read_text())
    write("tests/test_tool_driver.py", "from ci_runner_fixture import check_runners\n")
    base = commit()
    write("tests/test_private_core.py", "pass\n")
    commit()
    plan = planned(root, base, "--verify-plan", discovery=discovery)
    assert plan["portable"]["scopes"] == ["core"] and not plan["macos_jobs"], plan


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

    # The manifest declares Core's private XCTest target. An explicit reader
    # elsewhere still expands coverage, even inside Package.swift itself.
    swift_test = ("tests/SwiftPM/QueueTests.swift", "struct QueueTests {}")
    package = '.testTarget(name: "ReferenceTests", dependencies: ["TrainerCore"], path: "tests/SwiftPM", resources: [])'
    isolated(swift_test, "core", setup=("Package.swift", package))
    isolated(swift_test, "core beta", setup=("Modules/beta/tests/test_beta.py", MAC + HEADER + 'src = ROOT / "tests/SwiftPM"'))
    for manifest in (package + '\nlet extra = "tests/SwiftPM/QueueTests.swift"',
                     '.executableTarget(name: "Other", path: "tests/SwiftPM")'):
        expect(swift_test, ALL, "", f"full suite because Package.swift refers to {swift_test[0]}; {TESTS_ONLY}",
               setup=("Package.swift", manifest))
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
        ('HELPERS = ROOT.glob("./tests/**/*.py")\n', helper),
        ('HELPERS = ROOT.glob("tests/[a-z]*.py")\n', helper),
        ('HELPERS = (ROOT / "tests/./").glob("*.py")\n', helper),
        ('HELPERS = sorted(Path(__file__).resolve().parents[3].joinpath("tests").iterdir())\n', helper),
        ('subprocess.run(["probe", str(ROOT / "tests")])\n', helper),
    ):
        isolated(change, "core beta", setup=("Modules/beta/tests/test_beta.py", MAC + HEADER + listing))

    # Source facts must distinguish an actual path from formatting and
    # retain a dependency if an expression doesn't prove a sibling directory.
    snippets = (
        ('label = f"{result.testsRun} tests"\n', "core"),
        ('path = f"{ROOT}/tests"\n', "core beta"),
        ('path = ROOT / "tests" / "kit"\n', "core"),
        ('paths = ROOT.glob("tests/kit/*.py")\n', "core"),
        ('path = ROOT / "tests" / selected\n', "core beta"),
        ('path = (ROOT / "tests" / "kit").parent\n', "core beta"),
        ('folder = PREFIX + ROOT / "Modules"\npath = folder / "tests"\n', "core beta"),
        ('folder = ROOT / "Modules" / selected["id"]\npath = folder / "tests"\n', "core"),
    )
    for source, expected in snippets:
        isolated(helper, expected, setup=("Modules/beta/tests/test_beta.py", MAC + HEADER + source))

    # Anything that cannot be traced to test code runs every scope.
    for setup, change, reason in (
        ((".github/workflows/ci.yml", "run: python3 tests/core_helper.py\n"), helper,
         ".github/workflows/ci.yml refers to tests/core_helper.py"),
        ((".github/workflows/build2-macos.yml", "run: swift tests/fixtures/kit/Other.swift\n"), other,
         ".github/workflows/build2-macos.yml refers to tests/fixtures/kit/Other.swift"),
        ((".github/workflows/build2-macos.yml", "if: hashFiles('tests/fixtures/**') != ''\n"), other,
         ".github/workflows/build2-macos.yml refers to tests/fixtures/kit/Other.swift"),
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
    for script in (runner, tools / "verification_slots.sh"):
        script.write_bytes((REPO / "Tools" / script.name).read_bytes())
    (tools / "test_platform.sh").write_text(
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    printf "tests/test_tool_swift_build_cache_macos.py\\tprobe.test\\tprobe_complete\\n" ;;\n'
        '  *) cat "$SLOT_PLAN" ;;\n'
        'esac\n'
    )
    foreground = "tests/probe_foreground"
    plan = [
        foreground + "_first.py",
        "tests/test_backend_request_outcomes.py",
        "tests/test_tool_swift_build_cache_macos.py",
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
    elif name == "test_tool_swift_build_cache_macos.py":
        wait_for("native-first-done")
        if os.environ["SLOT_FAILURE"] != "native":
            print("macos_fixture_watchdog_done journey=probe.test profile=local budget=1s "
                  "elapsed=0.1s returncode=0 native_completion=probe_complete")
        mark("native-numeric-done")
    elif name == "probe_foreground_last.py":
        wait_for("native-numeric-done")
"""
    for test in plan:
        script = root / test
        script.parent.mkdir(parents=True, exist_ok=True)
        script.write_text(fixture)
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
        (".github/actions/macos-python/action.yml", "name: pinned Python", True),
        ("Tools/python_runtime.json", "{}", True),
        ("Tools/ci_prerequisites/python.sh", "#!/bin/bash\ntrue\n", True),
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
        (".github/workflows/build2-macos.yml", "name: Verify", True),
        ("tests/native_speed_preview/HostedSpeedPreview.swift", "struct Preview {}", True),
        ("tests/native_speed_preview/check_deployment.py", "pass", True),
        ("docs/guide.md", "Documentation only", False),
    ]
    for path, source, required in cases:
        write(path, source)
        head = commit()
        verification = plan(base, mode="--verify-plan")
        preview = verification["preview"]
        assert preview["run"] is required and set(preview) == {"run", "reason"}, (path, preview)
        lanes = verification["macos_jobs"]
        assert sum(job["preview"] for job in lanes) == int(required), (path, lanes)
        if path in ("Modules/alpha/data/catalog.json", "Modules/alpha/commands.json"):
            assert len(lanes) == 1 and lanes[0]["packs"] == ["alpha"] and lanes[0]["preview"], (path, lanes)
        if path.startswith("tests/native_speed_preview/"):
            assert len(lanes) == 1 and lanes[0]["preview"] and not lanes[0]["packs"] and not lanes[0]["app"], lanes
            regular = verification["mac"]
            portable = verification["portable"]
            assert portable["scopes"] == (["core"] if path.endswith(".py") else []), portable
            assert not portable["packs"] and not portable["app"], portable
            assert not regular["run"] and not regular["app"] and regular["macos_scopes"] == [], (path, regular)
        if path == "Modules/beta/frontend/Speed.swift":
            assert verification["mac"]["scopes"] == ["beta"]
            assert plan(base) == preview
        base = head

    # A mixed change still gives the normal lane its actual module owner,
    # without forcing an additional Core lane to host the preview.
    write("tests/native_speed_preview/HostedSpeedPreview.swift", "struct ChangedPreview {}")
    write("Modules/beta/frontend/Speed.swift", "class ChangedSpeed {}")
    head = commit()
    verification = plan(base, mode="--verify-plan")
    preview = plan(base)
    assert preview["run"] and preview == verification["preview"]
    regular = verification["mac"]
    assert regular["scopes"] == ["beta"] and regular["packs"] == ["beta"] and not regular["app"], regular
    assert verification["portable"]["scopes"] == ["beta"]
    lanes = verification["macos_jobs"]
    assert len(lanes) == 1 and lanes[0]["preview"] and lanes[0]["scopes"] == lanes[0]["packs"] == ["beta"], lanes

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


def discovered(root: Path, *args: str) -> list[str]:
    return subprocess.check_output(
        ["bash", root / "Tools/test_platform.sh", *args], text=True, env=DISCOVERY_ENV,
    ).splitlines()


def native_scopes(root: Path, *scopes: str) -> list[str]:
    return json.loads("".join(discovered(root, "--macos-scopes", *scopes)))


def check_discovery(root: Path) -> None:
    """Only tracked tests run, in the scope that owns them and on the platforms they declare."""
    git, write, _commit = fixture_repository(root)
    local = "Modules/alpha/tests/test_local.py"
    shared = "tests/test_shared.py"
    for name in ("test_platform.sh", "test_platform.swift"):
        write(f"Tools/{name}", (REPO / "Tools" / name).read_text())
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
    assert native_scopes(root, "core", "alpha") == ["alpha"]
    write(shared, "#!/usr/bin/env python3\n# mgt-test: both\n")
    for platform, alpha in (("linux", []), ("macos", [local])):
        assert discovered(root, platform, "--scope", "core") == [shared]
        assert discovered(root, platform, "--scope", "alpha") == alpha
    assert native_scopes(root, "core", "alpha") == ["core", "alpha"]
    # Swift's driver interprets @native as a response file if the caller
    # has a file called native. Both local and hosted discovery need the
    # literal scope and must inspect the requesting checkout.
    native = "tests/test_native_probe.py"
    write(native, MAC)
    git("add", "--", native)
    write("native", "core\n")
    local_env = {key: value for key, value in DISCOVERY_ENV.items() if key != "MGT_TEST_PLATFORM_TOOL"}
    for env in (local_env, DISCOVERY_ENV):
        scopes = subprocess.check_output(
            ["bash", root / "Tools/test_platform.sh", "--macos-scopes", "core", "@native", "alpha"],
            text=True, cwd=root, env=env,
        )
        assert json.loads(scopes) == ["core", "@native", "alpha"], scopes
        selected = subprocess.check_output(
            ["bash", root / "Tools/test_platform.sh", "macos", "--scope", "all"],
            text=True, cwd=root, env=env,
        )
        assert selected.splitlines() == [local, native, shared], selected


def check_checkout_inventory(root: Path) -> None:
    """Exercise the same independent index check as the Linux planner."""
    git, write, commit = fixture_repository(root)
    for name in ("test_platform.sh", "python_static_checks.py", "build_inputs.py", "module_inventory.py"):
        write(f"Tools/{name}", (REPO / "Tools" / name).read_text())
    gate = "tests/ci_checkout_inventory.py"
    write(gate, (REPO / gate).read_text())
    write("app.json", '{"modules":[]}')
    write("Modules/alpha/module.json", json.dumps(pack_declaration("alpha")))
    write("Modules/alpha/tests/pack_parity/AlphaPackParity.swift", "")
    write("tests/stage5_pack_parity.py", "")
    write("tests/fixtures/swift/pack_parity/MountedPackParity.swift", "")
    write("tests/test_shared.py", "# mgt-test:\tboth core.fixture shared_ok\n")
    write(ALPHA, "# mgt-test:macos\n")
    for owner in ("native", "sdk", "tool"):
        write(f"tests/test_{owner}_probe.py", "pass\n")
    commit()

    def inspect() -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, "-IB", root / gate, ROUTER], text=True, capture_output=True, timeout=20,
            env={**DISCOVERY_ENV, "MGT_CI_CORE_RELEASE": "1", "MGT_CI_SCOPE": "core", "PYTHONOPTIMIZE": "1"},
        )

    valid = inspect()
    assert valid.returncode == 0 and "ci_checkout_inventory_ok" in valid.stderr, valid
    # Tracked but outside any declared Pack: the static inventory must flag it.
    orphan = "Modules/absent/tests/helper.pyi"
    write(orphan, "")
    git("add", "--", orphan)
    missing = inspect()
    assert missing.returncode != 0 and orphan in missing.stderr, missing
    git("rm", "-fq", "--", orphan)
    # A discovery tool may agree on the full list and still skip a single owner.
    script = "Tools/test_platform.sh"
    write(script, 'if [[ "$1" == linux && "$3" == core ]]; then exit 0; fi\n' + (REPO / script).read_text())
    skipped = inspect()
    assert skipped.returncode != 0 and "AssertionError: core" in skipped.stderr, skipped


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
        verification = planned(root, base, "--verify-plan", full=full, event=event)
        mac = verification["mac"]
        assert mac["app"] == app and mac["packs"] == list(packs), mac
        assert mac["scopes"] == list(scopes), mac
        linux = verification["portable"]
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
    commit()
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
    commit()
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
    commit()
    check(changed, packs=("alpha",), scopes=("alpha",))
    write("Modules/gamma/tests/pack_parity/prepare.py", "from test_live_commands import peer")
    cross = commit()
    write(live, "from fixtures.live_fixture import peer")
    last = commit()
    check(cross, packs=("alpha", "gamma"), scopes=("alpha", "gamma"))

    # A Core journey compiled directly by its owner is independent of the
    # directory shared with the mounted Pack harness. Keep actual consumers.
    labels = "Resources/Localization/en.lproj/Host.strings"
    journey = "tests/core_journeys/Launch.swift"
    shared_view = "tests/fixtures/swift/ViewportFixture.swift"
    write("tests/test_core.py", MAC + 'source = ROOT / "tests/core_journeys/Launch.swift"\n')
    write("tests/stage5_pack_parity.py", 'views = (ROOT / "tests/fixtures/swift").glob("*.swift")\n')
    write(journey, "enum Launch {}")
    write(shared_view, "enum Common {}")
    start = commit()
    check(last, packs=all_packs, scopes=("core",))
    write(journey, "enum Launch { case success }")
    write(labels, '"owner" = "App";')
    private = commit()
    check(start, app=True, scopes=("core",))
    write(shared_view, "enum Common { case mounted }")
    write(labels, '"owner" = "Core App";')
    commit()
    check(private, app=True, packs=all_packs, scopes=("core",))
    mixed = planned(root, private, "--artifacts")
    assert "mounted pack parity" in mixed["reason"] and labels not in mixed["reason"], mixed

    # Both plans must find a Unicode capital Kelvin sign in a textual
    # reference, while a NUL anywhere disqualifies a binary namesake.
    source = "Modules/gamma/tests/kelvinprobe.py"
    write(source, "value = 1")
    write("Modules/alpha/tests/pack_parity/prepare.py", 'fixture = "KelvinProbe"')
    write("Modules/beta/tests/pack_parity/data.bin", "kelvinprobe\0")
    prior = commit()
    write(source, "value = 2")
    commit()
    check(prior, packs=("alpha",), scopes=("alpha", "gamma"))


def check_core_independence(root: Path) -> None:
    """Full Core is fixed-cost in owner builds/journeys, even at 100 Packs."""
    git, write, commit = fixture_repository(root)
    write("app.json", json.dumps({"modules": []}))
    write("tests/test_core.py", MAC)
    ui = "Sources/Core/UI/TrainerWorkbenchViewport.swift"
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
        verification = planned(root, base, "--verify-plan")
        for private in (verification["portable"], verification["mac"]):
            assert private["app"] and private["scopes"] == ["core"], private
            assert private["packs"] == private["pack_batches"] == [], private
            assert private["compatibility"] == "representative", private
            assert private["macos_scopes"] == ["core"]
        private_jobs = verification["macos_jobs"]
        assert len(private_jobs) == 1 and private_jobs[0]["scopes"] == ["core"] and private_jobs[0]["packs"] == []
        verification = planned(root, end, "--verify-plan", full=True)
        full = verification["mac"]
        assert full["packs"] == existing and full["scopes"] == ["core", *existing]
        assert full["compatibility"] == "all"
        assert [p for batch in full["pack_batches"] for p in batch["packs"]] == existing
        assert all(len(batch["packs"]) <= 5 for batch in full["pack_batches"])
        all_jobs = [p for lane in verification["macos_jobs"] for p in lane["scopes"]]
        assert sorted(all_jobs) == sorted(full["scopes"]) and len(all_jobs) == len(full["scopes"])
        assert all(len(lane["scopes"]) <= 5 for lane in verification["macos_jobs"])
        assert len(verification["macos_jobs"]) == 1 + count // 5
        for job in verification["macos_jobs"][1:]:
            assert job["scopes"] == job["packs"] and not job["app"] and not job["preview"]
        if count == 10:
            # One product and four test-only owners fit on the same Mac.
            # The shared scope stays independent, even when the producer sorts last.
            producer, *peers = reversed(existing[-5:])
            write("tests/test_core.py", MAC + "# shared change\n")
            write(f"Modules/{producer}/data/editor.json", '{"revision":2}')
            for peer in peers:
                write(f"Modules/{peer}/tests/test_worker.py", MAC + "# test change\n")
            commit()
            plan = planned(root, end, "--verify-plan")
            jobs = plan["macos_jobs"]
            assert len(jobs) == 2 and jobs[0]["scopes"] == ["core"], jobs
            assert jobs[1]["packs"] == [producer] and sorted(jobs[1]["scopes"]) == existing[-5:], jobs

            # A sixth owner must get another slot without becoming a producer.
            write(f"Modules/{existing[1]}/tests/test_worker.py", MAC + "# one more\n")
            mixed = commit()
            jobs = planned(root, end, "--verify-plan")["macos_jobs"]
            assert len(jobs) == 3 and jobs[0]["scopes"] == ["core"], jobs
            assert [job["packs"] for job in jobs] == [[], [producer], []], jobs
            assert jobs[1]["scopes"] == [producer] and len(jobs[2]["scopes"]) == 5, jobs
            assert sorted(scope for job in jobs[1:] for scope in job["scopes"]) == [existing[1], *existing[-5:]]
            assert all(len(job["scopes"]) <= 5 for job in jobs)
            end = mixed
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
        verification = planned(root, base, "--verify-plan")
        for p in (verification["portable"], verification["mac"]):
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
    verification = planned(root, end, "--verify-plan")
    p = verification["mac"]
    assert p["run"] and p["app"] and p["packs"] == p["scopes"] == p["macos_scopes"] == [] and p["compatibility"] == "none", p
    linux = verification["portable"]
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
    workflow = (REPO / ".github/workflows/build2-macos.yml").read_text()

    def condition(source: str, job: str) -> str:
        section = re.split(r"\n  [A-Za-z0-9_-]+:\n", source.split(f"\n  {job}:\n", 1)[1], maxsplit=1)[0]
        return next(line.strip().removeprefix("if: ") for line in section.splitlines()
                    if line.strip().startswith("if: "))

    # Drafts intentionally defer both the planner and aggregate, just like Mac.
    # Ready-for-review reuses the same head but starts a fresh required check.
    assert "github.event.pull_request.draft" in condition(workflow, "scope")
    assert condition(workflow, "backend-contracts") == condition(workflow, "build")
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
    wrapper = '[[ "$1" == --check-inventory ]] || exit 5\nshift\n'
    wrapper += "exec " + shlex.quote(str(ROUTER)) + ' "$@" "$PWD" ' + shlex.quote(str(DISCOVERY)) + "\n"
    write("Tools/ci_scope.sh", wrapper)
    initial = commit()

    def run(before: str, expected: list[str], *, event: str = "push", full: bool = False,
            sha: str | None = None, failure: str | None = None, checkout: Path | None = None) -> None:
        checkout = checkout or root
        # A failed planner can still log its checkout identity. Keep both
        # Actions files outside the source that the next fixture commits.
        output, summary = checkout / ".git/output", checkout / ".git/summary"
        output.write_text("")
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
            cwd=checkout, env={**os.environ, "GITHUB_EVENT_NAME": event, "PUSH_BEFORE": before, "MACOS_TRUSTED_HEAD": "true",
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
        assert plan["portable"] == str(bool(expected)).lower(), plan
        assert plan["preview"] == "false" and plan["run"] == str(bool(expected)).lower(), plan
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



def isolated(check: Callable[[Path], None]) -> None:
    with tempfile.TemporaryDirectory(prefix=f"mgt-ci-{check.__name__}-") as temporary:
        check(Path(temporary))


# Each scenario owns its checkout and subprocesses. Limit concurrency to
# two directories, keeping the mutations within each history sequential.
with ThreadPoolExecutor(max_workers=2) as pool:
    shared = pool.submit(isolated, check_shared_inputs)
    scenarios = [pool.submit(isolated, check) for check in (
        check_scenarios, check_independent_pack_routes, check_core_independence,
        check_test_cache, check_native_speed_preview_routing, check_linux_event_policy,
        check_linux_only_test_scoping, check_declared_module_scopes, check_runners,
        check_macos_offline_slot, check_discovery, check_checkout_inventory,
    )]
    # Keep both failures visible if a shared input and another group fail.
    shared_inputs_failed = False
    try:
        shared.result()
    except Exception:
        shared_inputs_failed = True
        traceback.print_exc()
    else:
        print("ci_scope_shared_inputs_ok")
    for scenario in scenarios:
        scenario.result()

check_required_gates()
with tempfile.TemporaryDirectory() as temporary:
    check_product_inputs(Path(temporary), planned, fixture_repository)
check_repository(REPO, ROUTER, DISCOVERY_ENV)
if shared_inputs_failed:
    raise SystemExit("CI shared input scenarios failed")
print("ci_scope_ok")
