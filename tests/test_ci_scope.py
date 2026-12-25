"""CI plans follow folders: a module stays in its scope, anything shared runs everything."""

import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

REPO = Path(__file__).resolve().parents[1]
MAC = "# mgt-test: macos\n"
ALL = "core alpha beta gamma"
ONE_LANE = "core+alpha+beta+gamma"
EVERY_APP = "all alpha beta"

ALPHA_MANIFEST = {
    "id": "alpha",
    "frontend": {"sourceDirectory": "frontend"},
    "supportedBuild": {"referenceDirectory": "evidence/build1"},
    "appResources": [
        {"source": "@supportedBuild/packaged.md", "destination": "packaged.md"},
        {"source": "./tests/fixtures/packaged.json", "destination": "packaged.json"},
        {"source": "tests/test_packaged.py", "destination": "test_packaged.py"},
        {"source": "evidence/link.md", "destination": "link.md"},
    ],
}
FIXTURE = {
    "app.json": json.dumps({"modules": ["alpha", "beta"]}),
    "Modules/alpha/module.json": json.dumps(ALPHA_MANIFEST),
    "Modules/alpha/evidence/build1/packaged.md": "packaged",
    "Modules/alpha/evidence/target.md": "packaged through link.md",
    "Modules/alpha/evidence/link.md": Path("target.md"),
    "Modules/alpha/tests/fixtures/packaged.json": "{}",
    "Modules/alpha/tests/test_packaged.py": "pass\n",
    "Modules/alpha/tests/test_peer.py": "pass\n",
    "Modules/alpha/tests/test_linux.py": "pass\n",
    "Modules/beta/module.json": '{"id": "beta"}',
    "Modules/gamma/module.json": '{"id": "gamma"}',  # discovered, but not in the product
    "tests/test_linux.py": "pass\n",
    "tests/test_mac.py": "#!/usr/bin/env python3\n" + MAC,
    "tests/native_speed_preview/fixture_scenarios.json": '[{"module": "alpha", "worker": "test_peer.py"}]',
}

# case: (changed files, scopes, Apps, macOS lanes, preview). A bare path means "write something new".
CASES = {
    "one module": (["Modules/alpha/worker/A.swift"], "alpha", "alpha", "alpha", False),
    "module frontend in the preview": (["Modules/alpha/frontend/A.swift"], "alpha", "alpha", "alpha", True),
    "module frontend outside the preview": (["Modules/beta/frontend/B.swift"], "beta", "beta", "beta", False),
    "module outside the product": (["Modules/gamma/worker/C.swift"], "gamma", EVERY_APP, "gamma", False),
    "two modules": (["Modules/alpha/worker/A.swift", "Modules/beta/worker/B.swift"],
                    "alpha beta", EVERY_APP, "alpha+beta", False),
    "tests of one module, code of another": (["Modules/alpha/tests/helper.py", "Modules/beta/worker/B.swift"],
                                             "alpha beta", "beta", "alpha+beta", False),
    "shared code": (["Sources/Core/A.swift"], ALL, EVERY_APP, ONE_LANE, True),
    "shared code and a module": (["Tools/tool.sh", "Modules/alpha/worker/A.swift"], ALL, EVERY_APP, ONE_LANE, False),
    "folder without a manifest": (["Modules/future/tests/test_future.py"], ALL, EVERY_APP, ONE_LANE, False),
    "module test helper": (["Modules/beta/tests/fixtures/data.json"], "beta", "", "beta", False),
    "shared test helper": (["tests/helper.py"], ALL, "", ONE_LANE, False),
    "documentation": (["README.md", "AGENTS.md", "docs/guide.md", "docs/reference/core/a.md",
                       "Modules/alpha/evidence/notes.md"], "", "", "", False),
    "documentation and a module": (["README.md", "Modules/beta/worker/B.swift"], "beta", "beta", "beta", False),
    "module Markdown outside evidence": (["Modules/beta/data/NOTICE.md"], "beta", "beta", "beta", False),
    "documentation image": (["docs/image.svg"], ALL, "", "", False),
    "Linux-only CI files": ([".github/workflows/linux-contracts.yml", "Tools/run_linux_checks.sh",
                             "Tools/python_static_checks.py", "Tools/python_static_requirements.txt"],
                            ALL, "", "", False),
    "packaged evidence": (["Modules/alpha/evidence/build1/packaged.md"], "alpha", "alpha", "alpha", True),
    "packaged evidence behind a link": (["Modules/alpha/evidence/target.md"], "alpha", "alpha", "alpha", True),
    "deleted packaged evidence": ({"Modules/alpha/evidence/build1/packaged.md": None}, "alpha", "alpha", "alpha", True),
    "packaged test fixture": (["Modules/alpha/tests/fixtures/packaged.json"], "alpha", "alpha", "alpha", True),
    "packaged Linux-only test": (["Modules/alpha/tests/test_packaged.py"], "alpha", "alpha", "alpha", True),
    "changed symbolic link": ({"Modules/alpha/evidence/link.md": Path("build1/packaged.md")},
                              ALL, EVERY_APP, ONE_LANE, True),
    "Linux-only tests": ({"tests/test_linux.py": "1\n", "tests/test_added.py": "1\n",
                          "Modules/alpha/tests/test_linux.py": None}, "core alpha", "", "", False),
    "Linux-only test and another module": (["tests/test_linux.py", "Modules/beta/worker/B.swift"],
                                           "core beta", "beta", "beta", False),
    "macOS test": ({"tests/test_mac.py": MAC + "1\n"}, "core", "", "core", False),
    "deleted macOS test": ({"tests/test_mac.py": None}, "core", "", "core", False),
    "test moved to macOS": ({"Modules/alpha/tests/test_linux.py": "# mgt-test: both\n"}, "alpha", "", "alpha", False),
    "test moved to Linux": ({"tests/test_mac.py": "pass\n" + MAC}, "core", "", "core", False),
    "preview only": (["tests/native_speed_preview/run.sh"], ALL, "", "", True),
    "Linux-only preview peer": (["Modules/alpha/tests/test_peer.py"], "alpha", "", "", True),
    "macOS workflow": ([".github/workflows/build2-macos.yml"], ALL, EVERY_APP, ONE_LANE, True),
    "empty diff": ({}, ALL, EVERY_APP, ONE_LANE, True),
}
PREVIEW_INPUTS = [
    "Info.plist", "Resources/Localization/a.json", "Tools/BindingGenerator/A.swift", "Tools/BuildSupport/BuildIO.swift",
    "Tools/CIRouting/A.swift", "Tools/ci_scope.sh", "Tools/python_runtime.json", "Tools/ci_prerequisites/python.sh",
    ".github/actions/macos-python/action.yml", "tests/fixtures/swift/NativeAccessibility.swift",
    "Modules/alpha/symbols.json", "Modules/alpha/evidence/build1/ui_terminology.json",
]


def check_plans(work: Path) -> None:
    root, router, weights = work / "repo", work / "router", work / "weights.sh"
    root.mkdir()
    subprocess.run([
        "swiftc", "-module-name", "MGTCIRouter", *sorted((REPO / "Tools/CIRouting").glob("*.swift")),
        *(REPO / "Tools/BuildSupport" / f"{name}.swift"
          for name in ("Manifest", "ModuleManifestContract", "MetadataJSON", "SupportedBuild")),
        "-o", router,
    ], check=True, timeout=120)
    # Stands in for `Tools/test_platform.sh --macos-weights SCOPE...`.
    weights.write_text("""
shift
for scope; do for row in $WEIGHTS; do
  if [ "${row%=*}" = "$scope" ]; then body+="${body:+,}\\"$scope\\":${row#*=}"; fi
done; done
echo "{$body}"
""")

    def git(*args: str) -> str:
        return subprocess.check_output(
            ["git", "-C", root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", *args], text=True,
        ).strip()

    def commit(files: dict[str, str | Path | None]) -> str:
        for name, content in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.unlink(missing_ok=True)
            if isinstance(content, Path):
                path.symlink_to(content)
            elif content is not None:
                path.write_text(content)
        git("add", "-A")
        git("commit", "-qm", "fixture", "--allow-empty")
        return git("rev-parse", "HEAD")

    def route(commit_base: str, *, full: bool = False, event: str = "push",
              load: str = "core=100 alpha=100 beta=100 gamma=100") -> subprocess.CompletedProcess[str]:
        env = {**os.environ, "MGT_CI_FULL": str(int(full)), "GITHUB_EVENT_NAME": event, "WEIGHTS": load}
        return subprocess.run([router, "--base", commit_base, root, weights],
                              env=env, capture_output=True, text=True, timeout=30)

    def plan(commit_base: str, **options) -> tuple[str, str, str, bool]:
        result = route(commit_base, **options)
        assert result.returncode == 0, result
        value = json.loads(result.stdout)
        assert set(value) == {"scopes", "apps", "lanes", "preview", "reason"} and value["reason"], value
        assert all(lane == {"name": "+".join(lane["scopes"]), "scopes": lane["scopes"]} for lane in value["lanes"]), value
        lanes = " ".join(lane["name"] for lane in value["lanes"])
        return " ".join(value["scopes"]), " ".join(value["apps"]), lanes, value["preview"]

    git("init", "-q")
    base = commit(FIXTURE)

    def change(files) -> None:
        git("checkout", "-q", "--detach", base)
        commit(files if isinstance(files, dict) else dict.fromkeys(files, "changed\n"))

    for case, (files, *expected) in CASES.items():
        change(files)
        assert plan(base) == tuple(expected), (case, route(base).stdout)
    for path in PREVIEW_INPUTS:
        change([path])
        assert plan(base)[3], path

    everything = (ALL, EVERY_APP, ONE_LANE, True)
    change(["README.md"])
    assert plan("missing-base") == everything
    assert plan("missing-base", event="pull_request") == (ALL, "all", ONE_LANE, True)
    for event in ("schedule", "pull_request"):
        assert plan(base, full=True, event=event) == everything

    # A pull request builds the diagnostic Apps next to the unified one only for a build script change.
    change(["Tools/tool.sh"])
    assert plan(base, event="pull_request")[1] == "all"
    # The lightest scope joins the shorter lane once the total passes 600 seconds.
    assert plan(base, load="core=100 alpha=300 beta=200")[2] == "core+alpha+beta"
    assert plan(base, load="core=101 alpha=300 beta=200")[2] == "core+beta alpha"
    assert plan(base, load="core=10 alpha=300 beta=200 gamma=200")[2] == "core+alpha beta+gamma"
    assert plan(base, load="alpha=700")[2] == "alpha"
    assert plan(base, load="")[2] == ""
    change(["build.sh"])
    assert plan(base, event="pull_request")[1] == EVERY_APP
    change(["Modules/beta/worker/B.swift"])
    assert plan(base, event="pull_request")[1] == "beta"

    # Broken inputs fail the plan instead of skipping a check.
    scenarios = "tests/native_speed_preview/fixture_scenarios.json"
    for files in ({scenarios: "not-json"}, {scenarios: "[]"}, {scenarios: None}, {"app.json": '{"modules": ["missing"]}'},
                  {"docs/reference/alpha/guide.md": "belongs to the module"}):
        change(files)
        result = route(base)
        assert result.returncode != 0 and not result.stdout, (files, result)


def check_repository() -> None:
    env = {**os.environ, "MGT_CI_FULL": "1"}
    plan = json.loads(subprocess.check_output(["bash", REPO / "Tools/ci_scope.sh", "--base", "HEAD"], env=env, text=True))
    modules = sorted(path.parent.name for path in (REPO / "Modules").glob("*/module.json"))
    assert plan["scopes"] == ["core", *modules], plan
    assert plan["apps"] == ["all", *json.loads((REPO / "app.json").read_text())["modules"]], plan
    assert len(plan["lanes"]) <= 2 and plan["preview"], plan
    assert sorted(scope for lane in plan["lanes"] for scope in lane["scopes"]) == sorted(plan["scopes"]), plan

    def lines(*command) -> list[str]:
        return subprocess.check_output(command, cwd=REPO, text=True).splitlines()

    tracked = lines("git", "ls-files", ":(glob)tests/test_*.py", ":(glob)Modules/*/tests/test_*.py")
    linux, macos = (lines("bash", "Tools/test_platform.sh", platform, "--scope", "all") for platform in ("linux", "macos"))
    assert linux and macos and sorted({*linux, *macos}) == sorted(tracked)
    assert len(set(linux)) == len(linux) and len(set(macos)) == len(macos)


def check_macos_offline_slot(root: Path) -> None:
    tools = root / "Tools"
    tools.mkdir()
    runner = tools / "run_macos_checks.sh"
    runner.write_bytes((REPO / "Tools" / runner.name).read_bytes())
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
            assert "macOS offline slot (core): 2 isolated test(s)." in output, output
        assert f"executed {len(entries)} of {len(entries)} scheduled" in output, output
        if failure:
            assert f"FAILED: {plan[1 if failure == 'offline' else 2]}" in output, output
        else:
            assert "macos_checks_ok" in output, output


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


with tempfile.TemporaryDirectory(prefix="mgt-ci-plans-") as temporary:
    check_plans(Path(temporary))
check_repository()
with tempfile.TemporaryDirectory(prefix="mgt-native-preview-deployment-") as temporary:
    check_native_preview_deployment(Path(temporary))
with tempfile.TemporaryDirectory(prefix="mgt-ci-offline-slot-") as temporary:
    check_macos_offline_slot(Path(temporary))
print("ci_scope_ok")
