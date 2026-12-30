"""Exercise the actual check runners without a native toolchain or game data."""

import json
import os
import re
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import textwrap
import time

ROOT = Path(__file__).resolve().parents[1]


def check_runners(work: Path) -> None:
    tools = work / "Tools"
    tools.mkdir(parents=True)
    probe = work / "tests/test_probe.py"
    probe.parent.mkdir()
    shutil.copy2(ROOT / "Tools/verification_slots.sh", tools)
    for platform in ("linux", "macos"):
        shutil.copy2(ROOT / "Tools" / f"run_{platform}_checks.sh", tools)
    (tools / "test_platform.sh").write_text(
        '[ "${RUNNER_CASE:-}" != discovery-failed ] || exit 3\n'
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    printf "tests/test_probe.py\\tprobe.test\\tprobe_complete\\n" ;;\n'
        '  *) [ "${RUNNER_CASE:-}" = empty ] || echo tests/test_probe.py ;;\n'
        'esac\n'
    )
    (tools / "python_static_checks.py").write_text('print(\'{"sources": []}\')\n')
    (tools / "generate_module_commands.sh").write_text("exit 0\n")
    probe.write_text(
        'import os\n'
        'from pathlib import Path\n'
        'assert Path(os.environ["HOME"]) == Path(os.environ["TMPDIR"]) / "home"\n'
        'if os.getenv("RUNNER_CASE") == "failed": raise SystemExit(7)\n'
        'if os.getenv("RUNNER_CASE") != "missing-marker":\n'
        '    print("macos_fixture_watchdog_done journey=probe.test profile=test budget=1s "\n'
        '          "elapsed=0.1s returncode=0 native_completion=probe_complete")\n'
    )
    for platform in ("linux", "macos"):
        for case in ("passed", "failed", "empty", "missing-marker", "discovery-failed"):
            result = subprocess.run(
                ["bash", str(tools / f"run_{platform}_checks.sh"), "--scope", "core"],
                capture_output=True, text=True, timeout=15,
                env={**os.environ, "RUNNER_CASE": case, "GITHUB_STEP_SUMMARY": str(work / "summary")},
            )
            expected = 2 if case == "discovery-failed" else int(
                case == "failed" or (platform == "macos" and case == "missing-marker"))
            assert result.returncode == expected, (platform, case, result.stdout, result.stderr)
            if expected == 0:
                assert f"{platform}_checks_ok" in result.stdout
                count = 0 if case == "empty" else 1
                assert f"executed {count} of {count} scheduled" in result.stdout
    for platform in ("linux", "macos"):
        _check_slots(work, platform)
    _check_portable_driver(work)
    _check_native_driver(work)


def _check_slots(work: Path, platform: str) -> None:
    tools = work / "Tools"
    names = ("ordinary", "isolated", "last")
    plan = work / "plan"
    files = {name: f"{name}.py" for name in names}
    if platform == "macos":
        files["isolated"] = "tests/test_tool_swift_build_cache_macos.py"
    plan.write_text("".join(f"{file}\n" for file in files.values()))
    (tools / "test_platform.sh").write_text('[[ "$*" == *--native-numeric-coverage* ]] || cat "$PLAN"\n')
    (tools / "generate_module_commands.sh").write_text('cmp "$PLAN" "${!#}"\n')
    for name in names:
        header = "# mgt-portable: isolated\n" if name == "isolated" else ""
        (work / files[name]).write_text(header + f"name = {name!r}\n" + """
import os, signal, sys, time
from pathlib import Path
case = os.environ["RUNNER_CASE"]
state = Path(os.environ["STATE"])
def stop(*args):
    if case == "cancel":
        time.sleep(0.1)
        assert Path(os.environ["HOME"]).is_dir()
    (state / (name + ".stopped")).touch()
    sys.exit(0)
signal.signal(signal.SIGTERM, signal.SIG_IGN if case == "serial-stop" else stop)
with (state / name).open("x") as receipt:
    receipt.write(os.environ["HOME"])
if case == "cancel":
    signal.alarm(8)
    signal.pause()
if case == "serial-stop":
    time.sleep(3)
    (state / "survived").touch()
if case.startswith("lost-"):
    signal.alarm(8)
    while not all((state / slot).exists() for slot in ("ordinary", "isolated")):
        time.sleep(0.01)
    if case == "lost-" + name:
        leader = os.getppid()
        assert leader == os.getpgrp() and leader > 1
        os.kill(leader, signal.SIGKILL if name == "isolated" else signal.SIGTERM)
        while os.getppid() == leader:
            time.sleep(0.01)
        (state / "orphan").touch()
        signal.pause()
    while not (state / "orphan").exists():
        time.sleep(0.01)
if name == "ordinary" and case != "serial":
    deadline = time.monotonic() + 5
    while not (state / "isolated").exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert (state / "isolated").exists()
if name == case:
    raise SystemExit(255)
""")
    for case in ("serial", "overlap", "isolated", "ordinary", "cancel", "serial-stop", "lost-isolated", "lost-ordinary"):
        state = work / f"slot-{platform}-{case}"
        state.mkdir()
        command = ["bash", str(tools / f"run_{platform}_checks.sh"), "--scope", "core"]
        if case not in ("serial", "serial-stop"):
            command.append("--overlap-offline")
        env = dict(os.environ, PLAN=str(plan), RUNNER_CASE=case, STATE=str(state), GITHUB_STEP_SUMMARY=str(state / "summary"))
        with subprocess.Popen(command, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as proc:
            if case in ("cancel", "serial-stop"):
                started = names[:2] if case == "cancel" else names[:1]
                deadline = time.monotonic() + 5
                while not all((state / name).exists() for name in started) and time.monotonic() < deadline:
                    time.sleep(0.01)
                proc.terminate()
            output, _ = proc.communicate(timeout=10)
        if case == "serial-stop":
            assert proc.returncode == 143 and (state / "ordinary").exists(), output
            assert not (state / "survived").exists() and not (state / "isolated").exists(), output
            continue
        if case == "cancel" or case.startswith("lost-"):
            stopped = names[:2] if case == "cancel" else (case.removeprefix("lost-"),)
            deadline = time.monotonic() + 2
            while not all((state / f"{name}.stopped").exists() for name in stopped) and time.monotonic() < deadline:
                time.sleep(0.01)
            assert proc.returncode == (143 if case == "cancel" else 2) and f"{platform}_checks_ok" not in output, output
            assert all((state / f"{name}.stopped").exists() for name in stopped), output
            assert not (state / "last").exists()
            continue
        homes = [(state / name).read_text() for name in names]
        assert len(set(homes)) == (1 if case == "serial" else 2) and homes[0] == homes[2], homes
        assert all(not Path(home).exists() for home in homes)
        assert proc.returncode == int(case in names) and "executed 3 of 3 scheduled" in output, output
        if case in names:
            assert f"FAILED: {files[case]}" in output, output


def _check_portable_driver(work: Path) -> None:
    workflow = (ROOT / ".github/workflows/build2-macos.yml").read_text()
    step = workflow.split("      - name: Run portable tests\n", 1)[1].split("\n  backend-contracts:", 1)[0]
    script = textwrap.dedent(step.split("        run: |\n", 1)[1])
    tools = work / "Tools"
    (tools / "BuildSupport").mkdir()
    (tools / "BuildSupport/run.sh").write_text('[[ "$1" == --tool-path ]]\n')
    (tools / "compile_binding_tool.sh").write_text('echo ready > "$2"\n')
    # Hold the first worker until the third scope runs. The other worker must
    # be able to take it after the second finishes, even on a failed check.
    (tools / "run_linux_checks.sh").write_text(r"""
set -eu
[[ "$1" == --scope && "$(cat "$MGT_BINDING_TOOL")" == ready ]]
if [[ "$2" == single ]]; then [[ "$3" == --overlap-offline ]]; else [[ "$#" == 2 ]]; fi
cd "$RUNNER_TEMP"
wait_for() {
  for ((tick=0; tick<300; tick++)); do
    [[ ! -e "seen-$1" ]] || return 0
    sleep 0.01
  done
  return 2
}
printf 'start %s\n' "$2" >> events
: > "seen-$2"
case "$2" in
  slow) wait_for next ;;
  early) wait_for slow ;;
esac
printf 'finish %s\n' "$2" >> events
[[ "$2" != "$FAIL_SCOPE" ]] || exit 255
""")
    for case in ("passed", "single", "early", "lint", "truncated", "swapped"):
        scopes = ["single"] if case == "single" else ["slow", "early", "next", "last"]
        job = work / ("portable " + case)
        job.mkdir()
        lint = ["failure" if case == "lint" and s == "early" else "success" for s in scopes]
        rows = [f"{s}\t{value}\n" for s, value in zip(scopes, lint)]
        if case == "truncated":
            rows.pop()
        elif case == "swapped":
            rows[1], rows[2] = rows[2], rows[1]
        (job / "linux-scope-lint.tsv").write_text("".join(rows))
        summary = job / "summary"
        result = subprocess.run(["bash", "-euo", "pipefail", "-c", script], cwd=work, text=True,
                                env=dict(os.environ, RUNNER_TEMP=str(job), GITHUB_STEP_SUMMARY=str(summary),
                                         LANE_SCOPES=json.dumps(scopes), FAIL_SCOPE="early" if case == "early" else ""),
                                capture_output=True, timeout=15)
        assert result.returncode == int(case not in {"passed", "single"}), (case, result)
        ran = {p.name[5:] for p in job.glob("seen-*")}
        if case in ("truncated", "swapped"):
            assert not ran and not summary.exists()
            continue
        assert ran == {s for s, value in zip(scopes, lint) if value == "success"}
        # Append one event per transition. No worker needs to claim or
        # remove a slot directory while another is starting.
        events = (job / "events").read_text().splitlines()
        active: set[str] = set()
        for event in events:
            phase, scope = event.split()
            if phase == "start":
                assert scope not in active and len(active) < 2, events
                active.add(scope)
            else:
                assert phase == "finish" and scope in active, events
                active.remove(scope)
        assert not active and len(events) == 2 * len(ran), events
        records = summary.read_text().splitlines()
        assert len(records) == len(scopes)
        for s in scopes:
            line, = [r for r in records if r.startswith(f"Portable lane ({s})")]
            assert line.endswith("(failure).") == (s == "early" and case != "passed"), line


def _check_native_driver(work: Path) -> None:
    source = work / "native-driver"
    tools = source / "Tools"
    support = tools / "BuildSupport"
    support.mkdir(parents=True)
    driver = tools / "verify_native_products.sh"
    shutil.copy2(ROOT / "Tools" / driver.name, driver)
    (support / "run.sh").write_text('echo "$PWD/verify-app"\n')
    verifier = source / "verify-app"
    verifier.write_text(
        '#!/bin/bash\nset -eu\n'
        '[[ "$1" == verify-module-build && "$2" == core-only && "$3" == --archive ]] || exit 4\n'
        '[[ "$DRIVER_CASE" != failed-app ]] || exit 5\n'
        'cp dist/product "$4"\n'
    )
    verifier.chmod(0o755)
    probe = source / "tests/test_delivered_archive_macos.py"
    probe.parent.mkdir()
    probe.write_text(
        'import sys\nfrom pathlib import Path\nassert Path(sys.argv[2]).read_text() == "candidate\\n"\n'
    )
    block = 'echo "$$" > "$RUNNER_TEMP/$role.pid"\nexec sleep 20\n'
    (tools / "run_macos_checks.sh").write_text(
        'echo "$2" >> "$RUNNER_TEMP/scopes"\n'
        'echo "${MGT_PACK_FIXTURE_CORE:-}" >> "$RUNNER_TEMP/fixture-core"\n'
        'case "$DRIVER_CASE" in\n'
        '  scopes-failed) exit 3 ;;\n'
        '  interrupted) exit 130 ;;\n'
        '  cancel-*) role=runner ;;\n'
        '  *) exit 0 ;;\n'
        'esac\n' + block
    )
    (tools / "prepare_release_artifact.sh").write_text(
        'case "$DRIVER_CASE" in\n'
        '  pack-failed) exit 5 ;;\n'
        '  cancel-pack) role=producer ;;\n'
        '  *) echo "MGT_ARTIFACT_RESULT simulated"; exit 0 ;;\n'
        'esac\n' + block
    )
    build = source / "build.sh"
    build.write_text(
        '#!/bin/bash\nset -eu\n'
        'if [[ "$DRIVER_CASE" == cancel-app ]]; then\nrole=producer\n' + block + 'fi\n'
        'pwd > "$RUNNER_TEMP/checkout"\n'
        'mkdir -p "${MGT_BUILD_OUTPUT_DIR:-dist}"\n'
        'echo candidate > "${MGT_BUILD_OUTPUT_DIR:-dist}/product"\n'
        'echo "MGT_BUILD_TIMING mode=release selection=:core phase=swift-optimized-frontend seconds=1"\n'
    )
    build.chmod(0o755)
    # Stop just after real registration, before the driver's git command returns.
    real_git = shutil.which("git")
    assert real_git
    wrapper = work / "git"
    wrapper.write_text(
        '#!/bin/bash\nset -e\n"$REAL_GIT" "$@"\n'
        '[[ "$DRIVER_CASE" == cancel-register-app && "$1" == worktree && "$2" == add ]] || exit 0\n'
        'role=producer\n' + block
    )
    wrapper.chmod(0o755)
    env = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
    for args in (
        ["init", "-q"], ["add", "."],
        ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
         "commit", "--no-gpg-sign", "-qm", "fixture"],
    ):
        subprocess.run(["git", *args], cwd=source, env=env, check=True, timeout=10)

    scratch = work / "temporary storage"
    scratch.mkdir()

    def environment(job: Path) -> dict[str, str]:
        job.mkdir()
        app = job.name.endswith("-app")
        return dict(env, HOME=str(job), TMPDIR=str(scratch), RUNNER_TEMP=str(job), DRIVER_CASE=job.name,
                    MGT_PACK_FIXTURE_CORE=str(work / "other-job"),
                    MGT_BUILD_OUTPUT_DIR=str(job / "redirect"), MGT_PACKAGING_SDK="fixture",
                    GITHUB_ENV=str(job / "env"), REAL_GIT=real_git, PATH=str(work) + os.pathsep + os.environ["PATH"],
                    GITHUB_STEP_SUMMARY=str(job / "summary"), MAC_JOB=json.dumps({"app": app}),
                    PACKS_JSON='[]' if app else '["toy"]', LANE_SCOPES='["alpha","beta"]')

    for case, expected in (("passed", 0), ("scopes-failed", 1), ("pack-failed", 1), ("interrupted", 130)):
        job = work / case
        result = subprocess.run(["bash", driver], env=environment(job), capture_output=True, text=True, timeout=10)
        assert result.returncode == expected, (case, result)
        scopes = ["alpha"] if case == "interrupted" else ["alpha", "beta"]
        assert (job / "scopes").read_text().splitlines() == scopes
        # Both driver slots and the later mount receive the same private path.
        entries = (job / "env").read_text().splitlines()
        location, = [line.split("=", 1)[1] for line in entries if line.startswith("MGT_PACK_FIXTURE_CORE=")]
        assert Path(location).is_dir() and Path(location).parent == job
        assert (job / "fixture-core").read_text().splitlines() == [location] * len(scopes)
        if case in ("passed", "scopes-failed"):
            assert (job / "pack-candidates.receipts").read_text() == "MGT_ARTIFACT_RESULT simulated\n"
        if case == "scopes-failed":
            assert (job / "summary").read_text().count("(failure)") == 2

    # Portable lanes may run as background shell jobs with SIGINT ignored.
    # setsid isolates a process group but preserves ignored dispositions, and
    # Bash cannot trap a signal ignored at startup. Restore the foreground
    # driver's defaults in the child only, without changing the test pool.
    launch = (
        "import os, signal, sys\n"
        "signal.signal(signal.SIGINT, signal.SIG_DFL)\n"
        "signal.signal(signal.SIGTERM, signal.SIG_DFL)\n"
        "os.execvp('bash', ['bash', sys.argv[1]])\n"
    )
    for case, sig in (("cancel-pack", signal.SIGINT), ("cancel-app", signal.SIGTERM),
                      ("cancel-register-app", signal.SIGINT)):
        job = work / case
        markers = [job / "producer.pid", job / "runner.pid"]
        proc = subprocess.Popen([sys.executable, "-I", "-S", "-c", launch, driver],
                                env=environment(job), start_new_session=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            deadline = time.monotonic() + 8
            while not all(path.exists() and path.stat().st_size for path in markers):
                assert proc.poll() is None and time.monotonic() < deadline, case
                time.sleep(0.01)
            if sig == signal.SIGINT:
                os.killpg(proc.pid, sig)
            else:
                proc.send_signal(sig)
            # Both blockers inherit the pipe. EOF proves neither was abandoned.
            try:
                output, _ = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired as error:
                raise AssertionError(f"{case} did not retire both jobs, driver status {proc.poll()}") from error
            assert proc.returncode == 128 + sig, (case, proc.returncode, output)
            assert (job / "scopes").read_text().splitlines() == ["alpha"]
            assert not (job / "core-only").exists()
            assert not list(scratch.iterdir())
        finally:
            for path in markers:
                if path.exists() and path.stat().st_size:
                    pid = int(path.read_text())
                    try:
                        if os.getsid(pid) == proc.pid:
                            os.killpg(os.getpgid(pid), signal.SIGKILL)
                    except ProcessLookupError:
                        pass
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)
    def worktrees():
        return subprocess.check_output(["git", "worktree", "list", "--porcelain"],
                                       cwd=source, env=env, text=True, timeout=10)

    listing = worktrees()
    assert sum(line.startswith("worktree ") for line in listing.splitlines()) == 1, listing

    for case, expected in (("occupied-app", 0), ("failed-app", 1)):
        job = work / case
        config = environment(job)
        existing = job / "core-only"
        subprocess.run(["git", "worktree", "add", "-q", "--detach", existing, "HEAD"],
                       cwd=source, env=env, check=True, timeout=10)
        before = worktrees()
        original = (existing / ".git").read_bytes()
        result = subprocess.run(["bash", driver], env=config, capture_output=True, text=True, timeout=10)
        assert result.returncode == expected, result
        assert (existing / ".git").read_bytes() == original and not (job / "redirect").exists()
        assert Path((job / "checkout").read_text().strip()).parent.resolve() == scratch.resolve()
        assert not list(scratch.iterdir()) and worktrees() == before
        assert (job / "MacGamingTrainer.zip").exists() == (expected == 0)
        assert "MGT_PACK_FIXTURE_CORE=" not in (job / "env").read_text()
        assert not (job / "fixture-core").read_text().strip()


def check_required_gates() -> None:
    # Each scoped main push owns its own Git range; GitHub's concurrency queue
    # cancels a waiting run sharing the same group even without cancel-in-progress.
    filename = "build2-macos.yml"
    source = (ROOT / ".github/workflows" / filename).read_text()
    assert "\n  schedule:" not in source, filename
    assert "github.event.pull_request.number || format('{0}-{1}', github.event_name, github.run_id)" in source, filename
    assert "cancel-in-progress: ${{ github.event_name == 'pull_request' }}" in source, filename
    full_policy = next(line for line in source.splitlines() if "MGT_CI_FULL:" in line)
    assert "'workflow_dispatch'" in full_policy and "'full-ci'" in full_policy, filename
    assert "options: [full, core-release]" in source and "default: full" in source
    assert "inputs.verification != 'core-release'" in full_policy
    assert "MGT_CI_CORE_RELEASE: ${{ (github.event_name == 'workflow_dispatch' && inputs.verification == 'core-release')" in source
    assert "matrix.job.app && (github.event_name == 'push' || env.MGT_CI_FULL == '1' || env.MGT_CI_CORE_RELEASE == '1')" in source
    assert "name: ${{ matrix.job.name }}" in source

    def run(name, environment):
        step = source.split(f"      - name: {name}\n", 1)[1]
        script = textwrap.dedent(re.split(r"\n(?:  [a-z_-]+:|      - )", step.split("        run: |\n", 1)[1], maxsplit=1)[0])
        return subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
                              env={**os.environ, **environment}, capture_output=True, timeout=10).returncode

    def require(name, baseline, keys):
        assert run(name, baseline) == 0, (name, baseline)
        for key in keys:
            for state in ("", "failure", "cancelled", "pending", "skipped"):
                assert run(name, baseline | {key: state}) != 0, (name, key, state)

    linux = "Require planned checks"
    plan = dict(SCOPE="success", RUN="true", CHECKS="success", SCOPES='["core","alpha"]',
                JOBS='[{"scopes":["core","alpha"]}]')
    require(linux, plan, ("SCOPE", "CHECKS"))
    for invalid in ("", "[]", '[{"scopes":["core"]}]', '[{"scopes":["core","core"]}]'):
        assert run(linux, plan | {"JOBS": invalid}) != 0, invalid
    assert run(linux, plan | dict(RUN="false", SCOPES="[]", JOBS="[]", CHECKS="skipped")) == 0

    mac = "Require every macOS job"
    no_work = dict(SCOPE="success", RUN="false", PREVIEW_PLANNED="false", APP_PLANNED="false",
                   MACOS_SCOPES="[]", PACKS_PLANNED="[]", PACK_BATCHES_PLANNED="[]",
                   COMPATIBILITY_PLANNED="none", MACOS_JOBS_PLANNED="[]", MACOS="skipped")
    assert run(mac, no_work) == 0
    assert run(mac, no_work | {"MACOS": "success"}) != 0
    steps = "Require each selected native step"
    native = dict(PRODUCTS="success", MOUNTS="skipped", COMPATIBILITY_RESULT="skipped", PREVIEW="skipped")
    for selection in ("none", "representative", "all"):
        job = dict(app=True, preview=True, packs=[], scopes=["core"], compatibility=selection,
                   name="Core and shared contracts" if selection == "none" else f"compatibility ({selection})")
        core = no_work | dict(RUN="true", MACOS="success", COMPATIBILITY_PLANNED=selection,
                              APP_PLANNED="true", MACOS_SCOPES='["core"]', PREVIEW_PLANNED="true",
                              MACOS_JOBS_PLANNED=json.dumps([job]))
        require(mac, core, ("SCOPE", "MACOS"))
        for key in core:
            assert run(mac, core | {key: ""}) != 0, key
        for change in (dict(app=False), dict(scopes=[]), dict(scopes=["core", "core"]),
                       dict(preview=False), dict(compatibility="unknown")):
            assert run(mac, core | {"MACOS_JOBS_PLANNED": json.dumps([job | change])}) != 0, change
        outcomes = native | dict(MAC_JOB=json.dumps(job), PREVIEW="success")
        required = ["PRODUCTS", "PREVIEW"]
        if selection != "none":
            required.append("COMPATIBILITY_RESULT")
            outcomes["COMPATIBILITY_RESULT"] = "success"
            assert run(mac, core | {"MACOS_JOBS_PLANNED": json.dumps([job | dict(name="wrong")])}) != 0
        require(steps, outcomes, required)
        assert run(steps, outcomes | {"MOUNTS": "success"}) != 0
    preview = dict(name="Core and shared contracts", scopes=[], packs=[], app=False, preview=True, compatibility="none")
    assert run(mac, no_work | dict(PREVIEW_PLANNED="true", MACOS="success", MACOS_JOBS_PLANNED=json.dumps([preview]))) == 0

    ids = [f"pack{i}" for i in range(100)]
    batches = [{"name": "+".join(ids[i:i+5]), "packs": ids[i:i+5]} for i in range(0, len(ids), 5)]
    jobs = [dict(name="packs (" + b["name"] + ")", packs=b["packs"], scopes=b["packs"],
                 app=False, preview=False, compatibility="none") for b in batches]
    packs = no_work | dict(RUN="true", MACOS="success", PACKS_PLANNED=json.dumps(ids),
                           PACK_BATCHES_PLANNED=json.dumps(batches), MACOS_SCOPES=json.dumps(ids),
                           MACOS_JOBS_PLANNED=json.dumps(jobs))
    require(mac, packs, ("SCOPE", "MACOS"))
    require(steps, native | dict(MAC_JOB=json.dumps(jobs[0]), MOUNTS="success"), ("PRODUCTS", "MOUNTS"))
    assert run(mac, packs | {"RUN": "false"}) != 0
    assert run(mac, packs | {"MACOS_JOBS_PLANNED": json.dumps(jobs[:-1])}) != 0
    for invalid in ([], batches[:-1], batches + [batches[0]], [batches[0] | dict(name="wrong"), *batches[1:]],
                    [dict(name="+".join(ids), packs=ids)]):
        assert run(mac, packs | {"PACK_BATCHES_PLANNED": json.dumps(invalid)}) != 0, invalid
