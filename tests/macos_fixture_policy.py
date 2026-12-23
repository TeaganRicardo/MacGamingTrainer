"""Authoritative macOS native-fixture watchdog policy.

Three contracts are deliberately kept apart:

* **Semantic readiness** belongs to each fixture: a condition, a narrow deadline
  and a failure that names the unmet predicate.
* **Outer watchdog** belongs here: last-resort hang containment for one named
  journey on one verified execution profile. It is never a latency target.
* **Performance observation** is reported, never asserted.

A budget is resolved once per launch from the verified profile, printed before
the launch, and enforced against the fixture's retained worker groups so an owned
worker cannot outlive the watchdog. Expiry raises `FixtureWatchdogExpired`,
which is a different outcome from a failed semantic assertion.
"""
from __future__ import annotations

import io
import json
import os
import platform
import select
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import contextmanager, nullcontext
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from typing import Iterable, Iterator, Mapping, Sequence

# The hosted macOS runner that .github/workflows/build2-macos.yml uses.
HOSTED_PROFILE = "xcode-27"
BITRISE_PROFILE = "mgt-bitrise-mac"
HOSTED_ARCH = "ARM64"
LINUX_PROFILE = "ubuntu-latest"
LOCAL_PROFILE = "local"

# GitHub Actions exports this label from the owning workflow. A hosted run that
# cannot state its profile has no verified budget and must fail closed.
PROFILE_VARIABLE = "MGT_MACOS_RUNNER_LABEL"
SOURCE_VARIABLE = "HEAD_SHA"
TIMINGS_VARIABLE = "MGT_FIXTURE_TIMINGS"

MAXIMUM_BUDGET_SECONDS = 300.0
# On Linux and local runs, the domain budgets have not been calibrated.
# Use a bounded floor rather than applying macOS-specific timings.
LOCAL_MINIMUM_SECONDS = 90.0
# New native journeys may launch with `provisional=True` at this documented floor
# before hosted timings are measured, then record a verified per-journey budget.
PROVISIONAL_BUDGET_SECONDS = LOCAL_MINIMUM_SECONDS
GROUP_TERMINATION_GRACE_SECONDS = 2.0
DIAGNOSTIC_TAIL_CHARACTERS = 4096
DIAGNOSTIC_LINE_COUNT = 12


def native_numeric_contract(source: str | os.PathLike[str]) -> tuple[str, str]:
    """Read the same journey and completion marker the CI discovery schedules."""
    with Path(source).open(encoding="utf-8") as stream:
        header = stream.readline()
        if header.startswith("#!"):
            header = stream.readline()
    prefix = "# mgt-test:"
    fields = header[len(prefix):].split() if header.startswith(prefix) else []
    if (len(fields) != 3 or fields[0] not in ("macos", "both")
            or not all(field.isascii() and all(char.isalnum() or char in "_.-" for char in field)
                       for field in fields[1:])):
        raise ValueError(f"{source}: expected # mgt-test: macos|both journey completion_marker")
    return fields[1], fields[2]


def read_fixture_line(stream, *, deadline: float, description: str) -> str:
    """Read an unbuffered line from a fixture pipe within its semantic deadline."""
    line = bytearray()
    fd = stream.fileno()
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
            raise AssertionError(f"{description} timed out. Partial output: {bytes(line)!r}")
        byte = os.read(fd, 1)
        if byte == b"\n":
            return line.decode("utf-8")
        if not byte:
            raise AssertionError(f"{description} reached EOF. Partial output: {bytes(line)!r}")
        line.extend(byte)


class FixturePolicyError(RuntimeError):
    """The requested journey or execution profile has no verified watchdog."""


@dataclass(frozen=True)
class FixtureWorker:
    """An executable argument supplied to a fixture for its owned workers."""

    executable: str


class _WorkerGroup:
    def __init__(self, group: int, request: Path, bootstrap: Path) -> None:
        self.group = group
        self.request = request
        self.retained = False
        self._kill_attempted = False
        # Foundation signals its child's original group. Keep that group and
        # let only its worker receive SIGTERM; this retained child holds the
        # group identity until the watchdog's final signal and reap.
        self.anchor = subprocess.Popen(
            [str(bootstrap), "--anchor", str(group), str(request)],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )

    def kill_workers(self) -> None:
        if not self.retained or self._kill_attempted:
            return
        # Darwin rejects another killpg once only zombies remain. An actual
        # first-signal failure still propagates, without a repeated group kill.
        self._kill_attempted = True
        _signal_group(self.group, signal.SIGKILL)

    def close(self) -> None:
        try:
            self.kill_workers()
        finally:
            try:
                # No further group signal can follow this exact-child reap.
                self.anchor.kill()
            finally:
                try:
                    self.anchor.wait(timeout=GROUP_TERMINATION_GRACE_SECONDS)
                finally:
                    self.anchor.stdin.close()


class _WorkerOwner:
    def __init__(self, directory: Path, bootstrap: Path) -> None:
        self.directory = directory
        self.bootstrap = bootstrap
        self._lock = threading.Lock()
        self._stopping = threading.Event()
        self._groups: dict[Path, _WorkerGroup] = {}
        (directory / "open").touch()

    def register_workers(self) -> None:
        while not self._stopping.is_set():
            for request in self.directory.glob("*.request"):
                with self._lock:
                    if self._stopping.is_set():
                        return
                    if request in self._groups or request.with_suffix(".failed").exists():
                        continue
                    try:
                        group = int(request.read_text(encoding="ascii"))
                        if group <= 0:
                            raise ValueError("worker group must be its positive PID")
                        self._groups[request] = _WorkerGroup(group, request, self.bootstrap)
                    except (OSError, ValueError) as error:
                        request.with_suffix(".failed").write_text(str(error), encoding="utf-8")
            with self._lock:
                if self._stopping.is_set():
                    return
                for group in self._groups.values():
                    if not group.retained and group.request.with_suffix(".anchored").exists():
                        # The pin and anchor serialize handoff under the same
                        # lock. The original group stayed occupied throughout.
                        group.retained = True
                        group.request.with_suffix(".run").touch(exist_ok=False)
            self._stopping.wait(0.01)

    def stop_launches(self) -> None:
        with self._lock:
            self._stopping.set()
            (self.directory / "open").unlink(missing_ok=True)

    def kill_workers(self) -> None:
        failure = None
        for group in self._groups.values():
            try:
                group.kill_workers()
            except BaseException as error:
                if failure is None:
                    failure = error
        if failure is not None:
            raise failure

    def close(self) -> None:
        failure = None
        for group in self._groups.values():
            try:
                group.close()
            except BaseException as error:
                if failure is None:
                    failure = error
        if failure is not None:
            raise failure

    def arguments(self, argv: Sequence[str | FixtureWorker]) -> list[str]:
        command: list[str] = []
        for index, argument in enumerate(argv):
            if not isinstance(argument, FixtureWorker):
                command.append(argument)
                continue
            launcher = self.directory / f"worker-{index}"
            arguments = [str(self.bootstrap), str(self.directory), argument.executable]
            launcher.write_text("#!/bin/sh\nexec " + shlex.join(arguments) + ' "$@"\n', encoding="utf-8")
            launcher.chmod(0o700)
            command.append(str(launcher))
        return command


@dataclass(frozen=True)
class FixtureBudget:
    """One resolved outer watchdog, valid for exactly one process launch."""

    journey: str
    profile: str
    seconds: float
    provisional: bool = False

    def describe(self) -> str:
        base = f"journey={self.journey} profile={self.profile} budget={self.seconds:g}s"
        return f"{base} provisional=true" if self.provisional else base


class FixtureWatchdogExpired(RuntimeError):
    """The outer watchdog expired; this is not a semantic assertion failure."""

    def __init__(self, budget: FixtureBudget, elapsed: float, phase: str,
                 stdout: str | bytes | None, stderr: str | bytes | None) -> None:
        super().__init__(
            f"{budget.describe()} elapsed={elapsed:.1f}s "
            f"last_phase={phase or '<none>'}"
        )
        self.budget = budget
        self.elapsed = elapsed
        self.phase = phase
        self.stdout = stdout
        self.stderr = stderr


def validate_journey_budgets(budgets: Mapping[str, float]) -> None:
    """Ensure a domain journey-budget table is non-empty and within policy bounds."""
    if not isinstance(budgets, Mapping) or not budgets:
        raise FixturePolicyError("domain journey budgets must be a non-empty mapping")
    for journey, seconds in budgets.items():
        if not isinstance(journey, str) or not journey or journey != journey.strip():
            raise FixturePolicyError(f"invalid macOS fixture journey name: {journey!r}")
        if isinstance(seconds, bool) or not isinstance(seconds, (int, float)):
            raise FixturePolicyError(f"{journey}: budget must be numeric")
        if not 0 < seconds <= MAXIMUM_BUDGET_SECONDS:
            raise FixturePolicyError(
                f"{journey}: budget {seconds!r} must be within (0, {MAXIMUM_BUDGET_SECONDS:g}]"
            )


def resolve_profile(environ: Mapping[str, str] | None = None) -> str:
    """Return the actual CI profile, or fail closed for an unknown runner."""
    env = os.environ if environ is None else environ
    in_actions = env.get("GITHUB_ACTIONS", "").strip().lower() == "true"
    if not in_actions:
        return LOCAL_PROFILE
    label = env.get(PROFILE_VARIABLE, "").strip()
    architecture = env.get("RUNNER_ARCH", "").strip()
    if env.get("RUNNER_OS") == "Linux" and architecture == "X64" and not label:
        return LINUX_PROFILE
    if label == BITRISE_PROFILE:
        if (env.get("RUNNER_ENVIRONMENT"), env.get("RUNNER_OS"), architecture) != ("self-hosted", "macOS", HOSTED_ARCH):
            raise FixturePolicyError(f"{BITRISE_PROFILE} requires a self-hosted arm64 macOS runner")
        return BITRISE_PROFILE
    if label != HOSTED_PROFILE or env.get("RUNNER_ENVIRONMENT") == "self-hosted":
        raise FixturePolicyError(
            f"unknown hosted macOS runner profile {label or '<unset>'!r}; declare "
            f"{PROFILE_VARIABLE}={HOSTED_PROFILE} and add verified budgets before "
            "running native fixtures"
        )
    if architecture and architecture != HOSTED_ARCH:
        raise FixturePolicyError(
            f"hosted profile {HOSTED_PROFILE} requires {HOSTED_ARCH}, got {architecture!r}; "
            "the product declares arm64 only"
        )
    return HOSTED_PROFILE


def resolve_budget(journey: str, environ: Mapping[str, str] | None = None, *,
                   budgets: Mapping[str, float] | None = None,
                   provisional: bool = False) -> FixtureBudget:
    """Resolve one journey's watchdog for the active profile."""
    if not isinstance(journey, str) or not journey or journey != journey.strip():
        raise FixturePolicyError(f"invalid macOS fixture journey name: {journey!r}")
    is_provisional = False
    if budgets is None:
        if not provisional:
            raise FixturePolicyError("domain journey budgets must be a non-empty mapping")
        hosted = PROVISIONAL_BUDGET_SECONDS
        is_provisional = True
    else:
        if not isinstance(budgets, Mapping):
            raise FixturePolicyError("domain journey budgets must be a non-empty mapping")
        if budgets:
            validate_journey_budgets(budgets)
        elif not provisional:
            raise FixturePolicyError("domain journey budgets must be a non-empty mapping")
        if journey in budgets:
            hosted = budgets[journey]
        elif provisional:
            hosted = PROVISIONAL_BUDGET_SECONDS
            is_provisional = True
        else:
            raise FixturePolicyError(f"undeclared macOS fixture journey: {journey!r}")
    profile = resolve_profile(environ)
    if profile in (HOSTED_PROFILE, BITRISE_PROFILE):
        seconds = hosted
    else:
        seconds = min(MAXIMUM_BUDGET_SECONDS, max(hosted, LOCAL_MINIMUM_SECONDS))
    return FixtureBudget(journey, profile, float(seconds), provisional=is_provisional)


def _source_identity(environ: Mapping[str, str]) -> str:
    sha = environ.get(SOURCE_VARIABLE) or environ.get("GITHUB_SHA") or ""
    sha = sha.strip()
    return sha[:12] if sha else "local"


def _record_timing(budget: FixtureBudget, elapsed: float, outcome: str,
                   environ: Mapping[str, str]) -> None:
    """Append one bounded observation. Timing never changes a fixture's verdict."""
    path = environ.get(TIMINGS_VARIABLE, "").strip()
    if not path:
        return
    record = {
        "journey": budget.journey,
        "profile": budget.profile,
        "budget_seconds": budget.seconds,
        "elapsed_seconds": round(elapsed, 3),
        "outcome": outcome,
        "source": _source_identity(environ),
        "architecture": environ.get("RUNNER_ARCH", "").strip() or platform.machine(),
        "image": environ.get("ImageOS", "").strip(),
        "image_version": environ.get("ImageVersion", "").strip(),
    }
    try:
        with open(path, "a", encoding="utf-8") as stream:
            stream.write(json.dumps(record, sort_keys=True) + "\n")
    except OSError as error:
        # Observation must not turn a passing fixture into a failing one.
        print(f"macos_fixture_timing_unwritten {budget.journey}: {error}",
              file=sys.stderr, flush=True)


def _tail(text: str | bytes | None, limit: int = DIAGNOSTIC_TAIL_CHARACTERS) -> str:
    if not text:
        return ""
    ending = text[-limit:]
    # TimeoutExpired carries raw bytes even for text-mode Popen. The last
    # write may have stopped partway through a character.
    if isinstance(ending, bytes):
        ending = ending.decode("utf-8", errors="replace")
    return ("...[truncated]\n" if len(text) > limit else "") + ending


def _redact(text: str) -> str:
    home = os.environ.get("HOME", "")
    if len(home) > 1:
        return text.replace(home, "$HOME")
    return text


def _read_phase(phase_file: Path | None) -> str:
    if phase_file is None:
        return ""
    try:
        return phase_file.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""


def _report_tail(label: str, text: str | bytes | None) -> None:
    body = _redact(_tail(text))
    if not body.strip():
        return
    print(f"{label}:\n{body}", file=sys.stderr, flush=True)


def _report_expiry(budget: FixtureBudget, elapsed: float, phase: str,
                   phase_file: Path | None, stdout: str | bytes | None, stderr: str | bytes | None,
                   diagnostics: Sequence[Path], environ: Mapping[str, str], wrapper_step: str | None) -> None:
    context = ''.join(f" {key}={environ[var]}" for key, var in (
        ("job", "GITHUB_JOB"), ("scope", "MGT_MACOS_TEST_SCOPE"),
        ("shard", "MGT_MACOS_TEST_SHARD"), ("test", "MGT_MACOS_TEST_PATH"),
    ) if environ.get(var))
    if wrapper_step is not None:
        context += f" wrapper_step={wrapper_step}"
    print(
        "macos_fixture_watchdog_expired "
        f"{budget.describe()} elapsed={elapsed:.1f}s source={_source_identity(environ)}{context}",
        file=sys.stderr, flush=True,
    )
    marker = "not_configured" if phase_file is None else ("recorded" if phase else "not_reported")
    print(f"macos_fixture_watchdog_last_phase={phase or '<none>'} phase_marker={marker}",
          file=sys.stderr, flush=True)
    if not stdout and not stderr:
        print("macos_fixture_watchdog_output=none_captured", file=sys.stderr, flush=True)
    _report_tail("macos_fixture_watchdog_stdout_tail", stdout)
    _report_tail("macos_fixture_watchdog_stderr_tail", stderr)
    for path in diagnostics:
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        if not lines:
            continue
        body = "\n".join(lines[-DIAGNOSTIC_LINE_COUNT:])
        print(f"macos_fixture_watchdog_diagnostic {path.name}:\n{_redact(body)}",
              file=sys.stderr, flush=True)


def _signal_group(group: int, number: int) -> None:
    try:
        os.killpg(group, number)
    except ProcessLookupError:
        pass


def _build_worker_launcher(contents: bytes, _toolchain: tuple[str, ...]) -> tuple[tempfile.TemporaryDirectory, Path]:
    from swiftpm_offline_fixture import OfflineExecutable, build_offline_executables

    scratch = tempfile.TemporaryDirectory(prefix="mgt-worker-launcher-")
    try:
        root = Path(scratch.name)
        source, binary = root / "WorkerLauncher.swift", root / "worker-launcher"
        source.write_bytes(contents)
        build_offline_executables(
            "watchdog_worker_launcher", [OfflineExecutable(binary, [source], flags=())], timeout=60.0,
        )
        return scratch, binary
    except BaseException:
        scratch.cleanup()
        raise


_cached_worker_launcher = lru_cache(maxsize=4)(_build_worker_launcher)
_worker_launcher_lock = threading.Lock()


def _install_worker_launcher(destination: Path) -> None:
    """Use the native fixture cache once per process, then copy privately."""
    # Only the watchdogs that own a Worker group need this executable.
    from swiftpm_offline_fixture import fixture_cache_enabled

    source = Path(__file__).with_name("fixtures") / "watchdog" / "WorkerLauncher.swift"
    contents = source.read_bytes()
    compiler = shutil.which("swiftc")
    toolchain = (str(Path(compiler).resolve()) if compiler else "",) + tuple(
        os.environ.get(name, "") for name in ("PATH", "DEVELOPER_DIR", "SDKROOT")
    )
    cache = fixture_cache_enabled(os.environ)
    with _worker_launcher_lock:
        build = _cached_worker_launcher if cache else _build_worker_launcher
        scratch, binary = build(contents, toolchain)
        try:
            shutil.copyfile(binary, destination)
        finally:
            if not cache:
                scratch.cleanup()
    destination.chmod(0o700)


@contextmanager
def _fixture_worker_owner() -> Iterator[_WorkerOwner]:
    """Retain each worker's original group without changing native semantics.

    The supplied executable pins its existing group before publishing a
    request. That pin serializes exit with our anchor's join, preserving group
    identity until handoff. An incomplete handoff owns only our exact anchor.
    """
    pending_error: BaseException | None = None
    try:
        with tempfile.TemporaryDirectory(prefix="mgt-worker-") as temporary:
            directory = Path(temporary) / "owner"
            directory.mkdir()
            bootstrap = directory / "worker-launcher"
            _install_worker_launcher(bootstrap)
            owner = _WorkerOwner(directory, bootstrap)
            registrar = threading.Thread(target=owner.register_workers, daemon=True)
            registrar.start()
            try:
                yield owner
            except BaseException as error:
                pending_error = error
                raise
            finally:
                try:
                    owner.stop_launches()
                    owner.close()
                finally:
                    registrar.join(timeout=GROUP_TERMINATION_GRACE_SECONDS)
                    # A pin whose handoff is still pending is not our child to
                    # wait for. Withdraw its path so it cannot add a file while
                    # the directory is being removed.
                    directory.rename(directory.with_name("closed"))
    except BaseException:
        if pending_error is not None:
            raise pending_error
        raise


def _terminate(process: subprocess.Popen, owner: _WorkerOwner | None) -> None:
    """Stop the fixture and workers while their group anchors remain owned."""
    if owner is not None:
        owner.stop_launches()
    # Keep the group anchors alive until their single final SIGKILL. The main
    # fixture gets the graceful termination window before workers are stopped.
    try:
        process.terminate()
    except ProcessLookupError:
        pass
    try:
        process.wait(timeout=GROUP_TERMINATION_GRACE_SECONDS)
    except subprocess.TimeoutExpired:
        pass
    try:
        if owner is not None:
            owner.kill_workers()
    finally:
        try:
            if process.poll() is None:
                process.kill()
        finally:
            process.wait(timeout=GROUP_TERMINATION_GRACE_SECONDS)


def _raw_text_capture(options: dict) -> tuple[str, str] | None:
    """Use binary pipes without changing the caller's requested text format."""
    text, universal = options.get("text"), options.get("universal_newlines")
    if text is not None and universal is not None and bool(text) != bool(universal):
        return None  # Popen diagnoses conflicting options.
    if subprocess.PIPE not in (options.get("stdout"), options.get("stderr")):
        return None
    encoding, errors = options.get("encoding"), options.get("errors")
    if not (text or universal or encoding or errors):
        return None
    with io.TextIOWrapper(io.BytesIO(), encoding=encoding, errors=errors) as stream:
        mode = stream.encoding, stream.errors
    for name in ("text", "universal_newlines", "encoding", "errors"):
        options.pop(name, None)
    if options.get("bufsize") == 1:
        options["bufsize"] = -1  # Popen likewise uses default binary buffering for line-buffered text.
    return mode


def _capture_output(output: str | bytes | None, mode: tuple[str, str] | None, *,
                    expired: bool = False) -> str | bytes | None:
    if mode is None or not isinstance(output, bytes):
        return output
    encoding, errors = mode
    return output.decode(encoding, "replace" if expired else errors).replace("\r\n", "\n").replace("\r", "\n")


def _drain(process: subprocess.Popen,
           timeout: float) -> tuple[str | bytes | None, str | bytes | None]:
    """Collect the fixture's output without outliving its own watchdog.

    A worker that outlived its parent still holds the write end of the pipe, so
    reading to EOF would make the watchdog the hang it exists to report. When
    the grace window expires, stop reading but retain the partial output
    already captured by communicate().
    """
    try:
        return process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired as expired:
        for stream in (process.stdout, process.stderr):
            try:
                if stream is not None:
                    stream.close()
            except OSError:
                pass
        try:
            process.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            try:
                process.kill()
            except (ProcessLookupError, PermissionError):
                pass
        return expired.stdout, expired.stderr


def run_watchdog(argv: Sequence[str | FixtureWorker], *, budget: FixtureBudget,
                 environ: Mapping[str, str] | None = None,
                 phase_file: Path | None = None, wrapper_step: str | None = None,
                 diagnostics: Iterable[Path] = (), check: bool = False,
                 native_completion: str | None = None, **kwargs) -> subprocess.CompletedProcess:
    """Run one fixture under an explicit budget and classify the outcome.

    The fixture inherits the harness's group and session. Declared worker
    executables register before running, preserving Foundation's child groups
    and termination semantics. Their anchors outlive communication and cleanup.
    """
    if not 0 < budget.seconds <= MAXIMUM_BUDGET_SECONDS:
        raise FixturePolicyError(f"invalid watchdog budget: {budget.describe()}")
    env = os.environ if environ is None else environ
    capture = kwargs.pop("capture_output", False)
    if capture:
        kwargs.setdefault("stdout", subprocess.PIPE)
        kwargs.setdefault("stderr", subprocess.PIPE)
    text_capture = _raw_text_capture(kwargs)
    ownership = _fixture_worker_owner() if any(isinstance(argument, FixtureWorker) for argument in argv) else nullcontext()
    with ownership as owner:
        # Bootstrapping an owned test helper is build time, not child runtime.
        started = time.monotonic()
        deadline = started + budget.seconds
        command = owner.arguments(argv) if owner is not None else list(argv)
        process = subprocess.Popen(command, **kwargs)
        try:
            while True:
                try:
                    stdout, stderr = process.communicate(timeout=max(0.0, deadline - time.monotonic()))
                    break
                except subprocess.TimeoutExpired as expired:
                    observed = time.monotonic()
                    if observed < deadline:
                        # Python 3.15's kqueue fallback can report an early timeout.
                        # Resume this child's buffered communication using only the
                        # original deadline's remainder; no new budget or launch.
                        continue
                    elapsed = observed - started
                    phase = _read_phase(phase_file)
                    stdout, stderr = expired.stdout, expired.stderr
                    try:
                        _terminate(process, owner)
                        out, err = _drain(process, GROUP_TERMINATION_GRACE_SECONDS)
                        stdout = out if out is not None else stdout
                        stderr = err if err is not None else stderr
                    finally:
                        stdout = _capture_output(stdout, text_capture, expired=True)
                        stderr = _capture_output(stderr, text_capture, expired=True)
                        _report_expiry(budget, elapsed, phase, phase_file, stdout, stderr,
                                       tuple(diagnostics), env, wrapper_step)
                        _record_timing(budget, elapsed, "watchdog_expired", env)
                    raise FixtureWatchdogExpired(budget, elapsed, phase, stdout, stderr) from None
        except BaseException as error:
            try:
                if process.poll() is None:
                    _terminate(process, owner)
                    _drain(process, GROUP_TERMINATION_GRACE_SECONDS)
            finally:
                # Cancellation or a communication failure remains the outcome,
                # including when cleanup cannot decode the same buffered output.
                raise error
    stdout = _capture_output(stdout, text_capture)
    stderr = _capture_output(stderr, text_capture)
    elapsed = time.monotonic() - started
    step = f" wrapper_step={wrapper_step}" if wrapper_step is not None else ""
    marker = native_completion.encode("utf-8") if native_completion and isinstance(stdout, bytes) else native_completion
    completion = (
        f" native_completion={native_completion}"
        if process.returncode == 0 and marker and stdout and marker in stdout.splitlines() else ""
    )
    _watchdog_record(f"macos_fixture_watchdog_done {budget.describe()} elapsed={elapsed:.1f}s "
                     f"returncode={process.returncode}{step}{completion}")
    _record_timing(budget, elapsed, "completed", env)
    result = subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
    if check:
        result.check_returncode()
    return result


def _watchdog_record(line: str) -> None:
    print(line, flush=True)
    path = os.environ.get("MGT_TEST_WATCHDOG_RECEIPT")
    if not path or sys.stdout is not sys.__stdout__:
        return
    try:
        # Ignore Python-level redirected watchdog unit-test transcripts. A
        # parent process may still capture this subprocess's standard output.
        # No test inputs or child output enter the receipt. An absent capture
        # never changes the watchdog or test outcome.
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_APPEND), "a", encoding="utf-8") as witness:
            if os.fstat(witness.fileno()).st_size + len(line.encode("utf-8")) + 1 > 256 * 1024:
                raise OSError("watchdog evidence exceeds its bound")
            witness.write(line + "\n")
    except OSError:
        try:
            Path(path).unlink(missing_ok=True)
        except OSError:
            pass


def launch_fixture(argv: Sequence[str | FixtureWorker], *, journey: str,
                   budgets: Mapping[str, float] | None = None,
                   provisional: bool = False,
                   environ: Mapping[str, str] | None = None,
                   phase_file: Path | None = None, wrapper_step: str | None = None,
                   diagnostics: Iterable[Path] = (), **kwargs) -> subprocess.CompletedProcess:
    """Resolve, announce and enforce one journey's watchdog."""
    budget = resolve_budget(journey, environ, budgets=budgets, provisional=provisional)
    # A caller may name an existing wrapper boundary, independent of the
    # driver's own progress marker. It does not establish what ran inside the child.
    step = f" wrapper_step={wrapper_step}" if wrapper_step is not None else ""
    _watchdog_record(f"macos_fixture_watchdog_start {budget.describe()}{step}")
    return run_watchdog(argv, budget=budget, environ=environ, phase_file=phase_file,
                        wrapper_step=wrapper_step, diagnostics=diagnostics, **kwargs)
