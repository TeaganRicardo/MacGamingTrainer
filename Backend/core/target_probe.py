"""macOS target process discovery via `proc_pidpath` and bounded subprocesses."""

from __future__ import annotations

import ctypes
import math
import os
import plistlib
import struct
import subprocess
import sys
import xml.parsers.expat
from pathlib import Path
from typing import Any, Callable, Collection, Iterator, Mapping, NamedTuple, Optional, Sequence

from core.save_restore import SaveBusyError

TARGET_QUERY_TIMEOUT_SECONDS = 2.0
_ORIGINAL_SUBPROCESS_RUN = subprocess.run
_PROC_PIDTBSDINFO = 3
_PROC_BSDINFO_SIZE = 136
_PROC_BSDINFO_TVSEC_OFFSET = 120
_LIBPROC_LOADED = False
_LIBPROC_FUNCTIONS: Any = None


def _libproc():
    global _LIBPROC_LOADED, _LIBPROC_FUNCTIONS
    if _LIBPROC_LOADED:
        return _LIBPROC_FUNCTIONS
    _LIBPROC_LOADED = True
    if sys.platform != 'darwin':
        return None
    try:
        libproc = ctypes.CDLL('/usr/lib/libproc.dylib')
        proc_pidpath = libproc.proc_pidpath
        proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        proc_pidpath.restype = ctypes.c_int

        proc_listallpids = libproc.proc_listallpids
        proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
        proc_listallpids.restype = ctypes.c_int

        proc_pidinfo = libproc.proc_pidinfo
        proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
        proc_pidinfo.restype = ctypes.c_int
        _LIBPROC_FUNCTIONS = (proc_pidpath, proc_listallpids, proc_pidinfo)
    except (OSError, AttributeError):
        _LIBPROC_FUNCTIONS = None
    return _LIBPROC_FUNCTIONS


class BoundedCommandTimeoutError(RuntimeError):
    """Subprocess exceeded its configured runtime budget."""

    def __init__(self, argv: Sequence[str], budget: float) -> None:
        self.argv = tuple(argv)
        self.budget = float(budget)
        program = self.argv[0] if self.argv else 'subprocess'
        super().__init__(f'{program} 超时（{self.budget:g} 秒）；操作结果需重新检查。')


class AmbiguousTargetError(RuntimeError):
    """Multiple running processes matched a single target identity."""


class LocatedTarget(NamedTuple):
    pid: int
    executable_path: Path
    bundle_path: Optional[Path]


def bounded_run(
    argv: Sequence[str],
    budget: float,
    *,
    text: bool = False,
    capture_output: bool = True,
    stdout: Optional[int] = None,
    stderr: Optional[int] = None,
    check: bool = False,
    allowed: Optional[Collection[int]] = None,
    env: Optional[Mapping[str, str]] = None,
) -> subprocess.CompletedProcess[Any]:
    """Run `argv` without shell expansion under a hard timeout budget."""
    if isinstance(budget, bool) or not isinstance(budget, (int, float)) or not math.isfinite(budget) or budget <= 0:
        raise ValueError('bounded_run requires a positive finite numeric budget.')
    command = [str(part) for part in argv]
    run_env = None if env is None else dict(env)
    timeout = float(budget)
    try:
        if stdout is not None or stderr is not None:
            result: subprocess.CompletedProcess[Any] = subprocess.run(
                command,
                timeout=timeout,
                shell=False,
                text=text,
                check=False,
                stdout=stdout,
                stderr=stderr,
                env=run_env,
            )
        else:
            result = subprocess.run(
                command,
                timeout=timeout,
                shell=False,
                text=text,
                check=False,
                capture_output=capture_output,
                env=run_env,
            )
    except subprocess.TimeoutExpired as error:
        raise BoundedCommandTimeoutError(command, timeout) from error
    if allowed is not None:
        if result.returncode not in allowed:
            raise subprocess.CalledProcessError(
                result.returncode,
                command,
                output=getattr(result, 'stdout', None),
                stderr=getattr(result, 'stderr', None),
            )
    elif check and result.returncode != 0:
        raise subprocess.CalledProcessError(
            result.returncode,
            command,
            output=getattr(result, 'stdout', None),
            stderr=getattr(result, 'stderr', None),
        )
    return result


def process_executable_path(pid: int) -> Optional[str]:
    """Return the kernel-reported executable path for a PID on macOS."""
    funcs = _libproc()
    if funcs is None:
        return None
    proc_pidpath, _, _ = funcs
    buffer = ctypes.create_string_buffer(4096)
    length = proc_pidpath(pid, buffer, len(buffer))
    if length <= 0:
        return None
    return str(Path(os.fsdecode(buffer.value)).resolve())


def process_start_unix_seconds(pid: int) -> Optional[int]:
    """Return process start timestamp (UTC Unix seconds) via libproc on macOS."""
    funcs = _libproc()
    if funcs is None:
        return None
    _, _, proc_pidinfo = funcs
    buffer = ctypes.create_string_buffer(_PROC_BSDINFO_SIZE)
    length = proc_pidinfo(pid, _PROC_PIDTBSDINFO, 0, buffer, _PROC_BSDINFO_SIZE)
    if length != _PROC_BSDINFO_SIZE:
        return None
    tv_sec = int(struct.unpack_from('<Q', buffer.raw, _PROC_BSDINFO_TVSEC_OFFSET)[0])
    return tv_sec if tv_sec > 0 else None


def enclosing_app_bundle(executable_path: Path) -> Optional[Path]:
    """Return the enclosing `<Name>.app` bundle directory for an executable, if any."""
    resolved = executable_path.resolve()
    if (
        resolved.parent.name == 'MacOS'
        and resolved.parent.parent.name == 'Contents'
        and resolved.parent.parent.parent.name.endswith('.app')
    ):
        return resolved.parent.parent.parent
    return None


def _bundle_info_string(bundle_path: Optional[Path], field: str) -> Optional[str]:
    if bundle_path is None:
        return None
    info_path = bundle_path / 'Contents' / 'Info.plist'
    try:
        info = plistlib.loads(info_path.read_bytes())
    except (
        OSError,
        ValueError,
        TypeError,
        AttributeError,
        plistlib.InvalidFileException,
        xml.parsers.expat.ExpatError,
    ):
        return None
    value = info.get(field) if isinstance(info, dict) else None
    return value.strip() if isinstance(value, str) and value.strip() else None


def _bundle_identifier(bundle_path: Optional[Path]) -> Optional[str]:
    return _bundle_info_string(bundle_path, 'CFBundleIdentifier')


def _bundle_executable_name(bundle_path: Optional[Path]) -> Optional[str]:
    return _bundle_info_string(bundle_path, 'CFBundleExecutable')


def _match_located_target(
    pid: int,
    resolved: str,
    *,
    process_name: str,
    bundle_identifier: str,
    executable_path_suffix: str,
) -> Optional[LocatedTarget]:
    executable_path = Path(resolved).resolve()
    executable_text = str(executable_path)
    if executable_path_suffix and not executable_text.endswith('/' + executable_path_suffix):
        return None

    bundle_path = enclosing_app_bundle(executable_path)
    actual_bundle_id = _bundle_identifier(bundle_path)
    if bundle_identifier:
        if actual_bundle_id is not None and actual_bundle_id != bundle_identifier:
            return None
        if not executable_path_suffix:
            if actual_bundle_id != bundle_identifier:
                return None
            if process_name and executable_path.name != process_name:
                if _bundle_executable_name(bundle_path) != process_name:
                    return None
    return LocatedTarget(pid=pid, executable_path=executable_path, bundle_path=bundle_path)


def _locate_target_libproc(
    process_name: str,
    bundle_identifier: str,
    executable_path_suffix: str,
) -> Optional[list[LocatedTarget]]:
    funcs = _libproc()
    if funcs is None:
        return None
    proc_pidpath, proc_listallpids, _ = funcs
    estimated = proc_listallpids(None, 0)
    if estimated <= 0:
        return None
    pid_array = (ctypes.c_int * (estimated + 128))()
    count = proc_listallpids(pid_array, ctypes.sizeof(pid_array))
    if count <= 0:
        return None
    expected_name = Path(executable_path_suffix).name if executable_path_suffix else process_name
    path_buffer = ctypes.create_string_buffer(4096)
    matches: list[LocatedTarget] = []
    for index in range(min(count, len(pid_array))):
        pid = int(pid_array[index])
        if pid <= 0:
            continue
        length = proc_pidpath(pid, path_buffer, len(path_buffer))
        if length <= 0:
            continue
        raw_path = os.fsdecode(path_buffer.value)
        if expected_name:
            raw_name = raw_path.rsplit('/', 1)[-1]
            suffix_match = bool(executable_path_suffix) and raw_path.endswith('/' + executable_path_suffix)
            if raw_name != expected_name and not suffix_match:
                continue
        matched = _match_located_target(
            pid,
            raw_path,
            process_name=process_name,
            bundle_identifier=bundle_identifier,
            executable_path_suffix=executable_path_suffix,
        )
        if matched is not None:
            matches.append(matched)
    return matches


def locate_target(
    manifest: Any,
    *,
    timeout: float = TARGET_QUERY_TIMEOUT_SECONDS,
    executable_probe: Optional[Callable[[int], Optional[str]]] = None,
) -> Optional[LocatedTarget]:
    """Locate a single running target matching `manifest` using Host identity rules."""
    if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or not math.isfinite(timeout) or timeout <= 0:
        raise ValueError('locate_target requires a positive finite numeric budget.')
    process_name = (getattr(manifest, 'process_name', '') or '').strip()
    bundle_identifier = (getattr(manifest, 'bundle_identifier', '') or '').strip()
    executable_path_suffix = (getattr(manifest, 'executable_path_suffix', '') or '').strip().lstrip('/')
    if not bundle_identifier and not executable_path_suffix:
        raise ValueError('Target manifest requires bundle_identifier or executable_path_suffix.')

    matches: Optional[list[LocatedTarget]] = None
    if sys.platform == 'darwin' and executable_probe is None and subprocess.run is _ORIGINAL_SUBPROCESS_RUN:
        matches = _locate_target_libproc(process_name, bundle_identifier, executable_path_suffix)

    if matches is None:
        probe = process_executable_path if executable_probe is None else executable_probe
        result = bounded_run(
            ['/bin/ps', '-axo', 'pid=,comm='],
            timeout,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=True,
        )
        expected_name = Path(executable_path_suffix).name if executable_path_suffix else process_name
        matches = []
        for row in result.stdout.splitlines():
            parts = row.strip().split(None, 1)
            if len(parts) != 2:
                continue
            try:
                pid = int(parts[0])
            except ValueError:
                continue
            command = parts[1].strip()
            if expected_name:
                command_name = Path(command).name
                truncated_match = len(expected_name) >= 15 and command_name.startswith(expected_name[:15])
                suffix_match = bool(executable_path_suffix) and command.endswith('/' + executable_path_suffix)
                if command_name != expected_name and not truncated_match and not suffix_match:
                    continue

            resolved = probe(pid)
            # A relative ps comm path is relative to the target process working
            # directory, which is unavailable here. Resolving it against the Host
            # cwd can fabricate an executable path and misidentify the process.
            if (
                resolved is None
                and command.startswith('/')
                and executable_path_suffix
                and command.endswith('/' + executable_path_suffix)
            ):
                resolved = str(Path(command).resolve())
            if not resolved:
                continue

            matched = _match_located_target(
                pid,
                resolved,
                process_name=process_name,
                bundle_identifier=bundle_identifier,
                executable_path_suffix=executable_path_suffix,
            )
            if matched is not None:
                matches.append(matched)

    if len(matches) > 1:
        label = process_name or bundle_identifier or executable_path_suffix
        raise AmbiguousTargetError(f'检测到多个 {label} 进程，请保留一个。')
    return matches[0] if matches else None


def _matches_relative_command(command: str, *, process_name: str, expected_name: str) -> bool:
    if not command or command.startswith('/'):
        return False
    command_name = Path(command).name
    truncated_match = len(expected_name) >= 15 and command_name.startswith(expected_name[:15])
    return command_name == expected_name or command_name == process_name or truncated_match


def _other_app(executable: str, bundle_identifier: str) -> bool:
    """Whether a readable bundle identifier shows the executable belongs to another app.

    Presence errs toward running: a game reported stopped while it runs would let
    a stopped-only Save write proceed under it, so only a positive mismatch
    rules a process out.
    """
    if not bundle_identifier or not executable.startswith('/'):
        return False
    actual = _bundle_identifier(enclosing_app_bundle(Path(executable)))
    return actual is not None and actual != bundle_identifier


def _save_process_table(columns: str) -> str:
    try:
        return bounded_run(
            ['/bin/ps', '-axo', columns],
            TARGET_QUERY_TIMEOUT_SECONDS,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError, BoundedCommandTimeoutError) as error:
        raise SaveBusyError('无法确认目标游戏是否正在运行，请稍后重试。') from error


def _pid_commands(stdout: str) -> Iterator[tuple[int, str]]:
    for row in stdout.splitlines():
        parts = row.strip().split(None, 1)
        if len(parts) != 2:
            continue
        try:
            pid = int(parts[0])
        except ValueError:
            continue
        yield pid, parts[1].strip()


def target_process_running(process_name: str, executable_path_suffix: str = '', bundle_identifier: str = '') -> bool:
    """Return whether a target game executable is running on Darwin."""
    if not process_name:
        return False
    bundle_identifier = bundle_identifier.strip()
    expected_suffix = executable_path_suffix.strip().lstrip('/')
    # macOS ps -o comm prints the executable path, which may be relative.
    # The kernel name that pgrep compares is truncated to MAXCOMLEN.
    if bundle_identifier and not expected_suffix:
        for pid, command in _pid_commands(_save_process_table('pid=,comm=')):
            if command.rsplit('/', 1)[-1] != process_name:
                continue
            # A relative command belongs to the target's working directory.
            # Keep counting it as running if its identity can't be read.
            executable = command if command.startswith('/') else process_executable_path(pid)
            if not executable or not _other_app(executable, bundle_identifier):
                return True
        return False

    executables = [row.strip() for row in _save_process_table('comm=').splitlines()]
    if not expected_suffix:
        return any(executable.rsplit('/', 1)[-1] == process_name for executable in executables)

    if any(
        executable.startswith('/')
        and executable.endswith('/' + expected_suffix)
        and not _other_app(executable, bundle_identifier)
        for executable in executables
    ):
        return True

    expected_name = Path(expected_suffix).name or process_name
    if not any(
        _matches_relative_command(executable, process_name=process_name, expected_name=expected_name)
        for executable in executables
    ):
        return False

    # Direct relative launches can omit the leading path (and long basenames
    # may be truncated to MAXCOMLEN). Inspect `pid=,comm=` and resolve the full
    # executable via `proc_pidpath` before deciding whether the suffix matches.
    for pid, command in _pid_commands(_save_process_table('pid=,comm=')):
        if command.startswith('/'):
            if command.endswith('/' + expected_suffix) and not _other_app(command, bundle_identifier):
                return True
            continue
        if _matches_relative_command(command, process_name=process_name, expected_name=expected_name):
            resolved = process_executable_path(pid)
            if resolved and resolved.endswith('/' + expected_suffix) and not _other_app(resolved, bundle_identifier):
                return True
    return False
