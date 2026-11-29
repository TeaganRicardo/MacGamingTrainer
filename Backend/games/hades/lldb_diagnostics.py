"""Bounded, body-free LLDB evidence through the Host-owned stderr channel."""

from contextlib import contextmanager
from contextvars import ContextVar
import json
import re
import sys

_context = ContextVar('hades_lldb_boundary', default={})
_IDENTIFIER = re.compile(r'[A-Za-z0-9_.:-]{1,128}\Z')
_REPORTED_BREAKPOINT = re.compile(r'\bbreakpoint (-?[0-9]{1,10})(?:\.([0-9]{1,10}))?\b')
_MAX_THREADS = 8
_MAX_BREAKPOINTS_PER_THREAD = 4


def _identifier(value):
    return value if isinstance(value, str) and _IDENTIFIER.fullmatch(value) else None


@contextmanager
def request_context(operation, params):
    token = _context.set(
        {
            'operation': _identifier(operation),
            'request_id': _identifier(params.get('requestId')),
            'room_id': _identifier(params.get('roomId')),
            'reward_id': _identifier(params.get('reward')),
        }
    )
    try:
        yield
    finally:
        _context.reset(token)


@contextmanager
def expression_context(command_id, method, stage):
    current = _context.get()
    token = _context.set(
        {
            **current,
            'request_id': current.get('request_id') or _identifier(command_id),
            'operation': current.get('operation') or _identifier(method),
            'command_id': _identifier(command_id),
            'stage': stage,
        }
    )
    try:
        yield
    finally:
        _context.reset(token)


def _read(owner, method, *args):
    # LLDB may have already retired an internal expression breakpoint or
    # thread. Missing evidence must never interrupt protected VM cleanup.
    try:
        return getattr(owner, method)(*args)
    except Exception:
        return None


def _breakpoint(target, identifier, boundary):
    # SBThread exposes unsigned words; LLDB's internal breakpoint IDs can be
    # negative. Convert that representation before FindBreakpointByID.
    if identifier >= 1 << 63:
        identifier -= 1 << 64
    owned = identifier == _read(boundary, 'GetID')
    breakpoint = boundary if owned else _read(target, 'FindBreakpointByID', identifier)
    valid = owned or _read(breakpoint, 'IsValid') is True
    owner = (
        'app_update'
        if owned
        else ('lldb_internal' if valid and _read(breakpoint, 'IsInternal') is True else 'other' if valid else 'unknown')
    )
    return {'id': identifier, 'enabled': _read(breakpoint, 'IsEnabled') if valid else None, 'owner': owner}


def _threads(transport, execution_thread, breakpoint_reason):
    process, target = transport.process, transport.target
    boundary = getattr(transport, '_diagnostic_boundary_breakpoint', None)
    total = _read(process, 'GetNumThreads')
    candidates = [execution_thread] if execution_thread is not None else []
    if type(total) is int:
        candidates += [_read(process, 'GetThreadAtIndex', index) for index in range(min(total, _MAX_THREADS))]
    result, seen = [], set()
    for thread in candidates:
        identifier = _read(thread, 'GetThreadID')
        if identifier is None or identifier in seen or len(result) >= _MAX_THREADS:
            continue
        seen.add(identifier)
        reason = _read(thread, 'GetStopReason')
        entry = {'id': identifier, 'stop_reason': reason, 'breakpoints': []}
        if reason == breakpoint_reason:
            count = _read(thread, 'GetStopReasonDataCount')
            if type(count) is int:
                for index in range(0, min(count - 1, 2 * _MAX_BREAKPOINTS_PER_THREAD), 2):
                    breakpoint_id = _read(thread, 'GetStopReasonDataAtIndex', index)
                    if type(breakpoint_id) is int:
                        entry['breakpoints'].append(
                            {
                                **_breakpoint(target, breakpoint_id, boundary),
                                'location_id': _read(thread, 'GetStopReasonDataAtIndex', index + 1),
                            }
                        )
                entry['breakpoints_truncated'] = count > 2 * _MAX_BREAKPOINTS_PER_THREAD
        result.append(entry)
    return result, type(total) is int and total > len(result)


def emit_boundary(
    transport,
    *,
    thread,
    mutating,
    elapsed,
    expression_elapsed,
    timeout_microseconds,
    phase,
    phase_observation,
    error,
    breakpoint_reason,
    expression_error,
):
    """Emit before cleanup, without source, result bodies, frame text or paths."""
    try:
        boundary = getattr(transport, '_diagnostic_boundary_breakpoint', None)
        boundary_id = _read(boundary, 'GetID')
        threads, truncated = _threads(transport, thread, breakpoint_reason)
        # UnwindOnError may restore thread stop state. Preserve only numeric
        # breakpoint identity from the native evaluator's bounded error text;
        # the text itself can contain expression source and is never emitted.
        reported = _REPORTED_BREAKPOINT.search(expression_error[:1024]) if expression_error else None
        value = {
            'schema': 1,
            **_context.get(),
            'mutating': bool(mutating),
            'elapsed_ms': round(elapsed * 1000, 3),
            'expression_elapsed_ms': None if expression_elapsed is None else round(expression_elapsed * 1000, 3),
            'expression_timeout_ms': timeout_microseconds / 1000,
            'phase': phase,
            'phase_observation': phase_observation,
            'outcome': 'returned' if error is None else _identifier(getattr(error, 'code', None)) or 'error',
            'vm_interrupted': transport.vm_interrupted,
            'process_state': _read(transport.process, 'GetState'),
            'boundary_breakpoint': None
            if boundary_id is None
            else _breakpoint(transport.target, boundary_id, boundary),
            'reported_breakpoint': None
            if reported is None
            else {
                **_breakpoint(transport.target, int(reported[1]), boundary),
                'location_id': int(reported[2]) if reported[2] else None,
            },
            'threads': threads,
            'threads_truncated': truncated,
        }
        # The worker inherits stderr from the backend. The Host already owns
        # session persistence and retention; worker logging levels do not gate
        # this evidence. One bounded record is emitted for each LLDB boundary.
        print(
            'LLDBBoundary ' + json.dumps(value, ensure_ascii=True, allow_nan=False, separators=(',', ':')),
            file=sys.stderr,
            flush=True,
        )
    except Exception:
        # Diagnostics cannot suppress Kill or change the command's outcome.
        pass
