"""Deep Hades resident-session seam over the LLDB/Lua transport.

Callers express semantic resident operations here. Raw Lua construction, bootstrap
state, debugger budgets, transaction ledger, Trait Tray handoff, decode trust and
resident-generation recovery stay behind this interface.
"""

from dataclasses import dataclass, replace
import json
import logging
import math
import time
import uuid
from typing import Optional

from core.runtime_recovery import ProcessLifetime
from core.operation_profile import correlation, record
from pathlib import Path

from core.adapter import AdapterError
from core.resident_source import resident_source

from .catalog import localize_catalog
from .config import LUA_TRANSPORT_RESULT_LIMIT_BYTES
from .error_presentation import Hades2ValueError
from .localization import revalidate_display_names
from .operation_budgets import (
    LUA_EXPRESSION_TIMEOUT_SECONDS,
    REPLAY_EXPRESSION_TIMEOUT_SECONDS,
    TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS,
)
from .recovery import BOOTSTRAP_MAILBOX_METHOD


TransportError = AdapterError

_TRAIT_TRAY_HANDOFF_KEY = "__trainerTraitTrayHandoff"
_ACTION_OBSERVATION_ERROR_KEY = "__trainerActionObservationError"
_STATUS_PAGE_KEY = "__trainerStatusPage"
_TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS = TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS
_TRAIT_TRAY_HANDOFF_POLL_SECONDS = 0.05
_REPLAY_EXPRESSION_TIMEOUT_SECONDS = REPLAY_EXPRESSION_TIMEOUT_SECONDS
_OBSERVATION_COLLECTIONS = frozenset(("resources", "elements", "currentRunTraits"))


def _copy_json_collection(value):
    """Isolate decoded JSON containers; immutable scalar values can be shared."""
    if isinstance(value, dict):
        result = value.copy()
        for key, item in value.items():
            if isinstance(item, (dict, list)):
                result[key] = _copy_json_collection(item)
        return result
    if isinstance(value, list):
        return [_copy_json_collection(item) if isinstance(item, (dict, list)) else item for item in value]
    return value


@dataclass(frozen=True)
class ResidentMetrics:
    boundary_duration: float = 0.0
    json_duration: float = 0.0
    localize_duration: float = 0.0
    expression_duration: float = 0.0


@dataclass(frozen=True)
class ResidentReply:
    payload: dict
    metrics: ResidentMetrics
    generation_reset: bool = False
    outcome_unknown: bool = False
    connection_error: Optional["ResidentConnectionError"] = None
    recovery_request: object = None
    observation_error: Optional[str] = None


class ResidentSessionError(AdapterError):
    """Semantic resident-session failure with transaction diagnostics."""

    def __init__(self, code, presentation, metrics, *, diagnostic=None, arguments=()):
        super().__init__(
            code,
            presentation,
            diagnostic=diagnostic,
            arguments=arguments,
        )
        self.metrics = metrics

    @classmethod
    def from_adapter_error(cls, error, metrics):
        return cls(
            error.code,
            error.presentation,
            metrics,
            diagnostic=error.diagnostic,
            arguments=error.arguments,
        )


class ResidentConnectionError(ResidentSessionError):
    """A known resident receipt whose acceptance connection cannot be reused."""


class ResidentGenerationInvalidated(Exception):
    """A non-status call discovered that the resident generation disappeared."""

    def __init__(self, original):
        super().__init__(str(original))
        self.original = original


def lua_value(value):
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        if not math.isfinite(value):
            raise Hades2ValueError("hades2.error.statFinite", "必须输入有限数值。")
        return str(value)
    if isinstance(value, str):
        return (
            '"'
            + "".join(("\\%03d" % ord(char)) if ord(char) < 32 or char in ('"', "\\") else char for char in value)
            + '"'
        )
    if isinstance(value, dict):
        return "{" + ",".join("[" + lua_value(key) + "]=" + lua_value(item) for key, item in value.items()) + "}"
    raise Hades2ValueError("hades2.error.invalidParamsObject", "参数类型不支持。")


class Hades2ResidentSession:
    def __init__(self, transport, bootstrap=None, game_path=None, recovery=None):
        self._transport = transport
        self._recovery = recovery
        set_bootstrap_guard = getattr(transport, "set_bootstrap_guard", None)
        if recovery is not None and set_bootstrap_guard is not None:
            set_bootstrap_guard(self._guard_bootstrap)
        if bootstrap is None:
            bootstrap = (Path(__file__).with_name("runtime") / "hades.lua").read_text()
        self._bootstrap = resident_source(bootstrap)
        self._game_path = Path(game_path) if game_path is not None else None
        self._generation_ready = False
        self._observation_generation = None
        self._observation_revision = None
        self._observation_collections = {}
        self._connection_error = None

    def set_game_path(self, game_path):
        self._game_path = Path(game_path) if game_path is not None else None

    def prewarm(self, pid, executable):
        prewarm = getattr(self._transport, "prewarm", None)
        if prewarm is not None:
            prewarm(pid, executable)

    @property
    def pid(self):
        return self._transport.pid

    @property
    def last_attach_profile(self):
        return dict(getattr(self._transport, "last_attach_profile", {}) or {})

    def alive(self):
        return self._connection_error is None and self._transport.alive()

    @property
    def connection_error(self):
        return self._connection_error

    @property
    def transport_tainted(self):
        # Cleanup may fail after game execution and replace the primary error.
        # The transport's sticky trust evidence remains authoritative then.
        return bool(getattr(self._transport, 'tainted', False))

    @property
    def has_attachment(self):
        """Last acknowledged attachment; execution must still verify liveness."""
        return self.pid is not None

    @property
    def cleanup_pending(self):
        return bool(getattr(self._transport, "cleanup_pending", False))

    @property
    def pending_resume_pid(self):
        return getattr(self._transport, "pending_resume_pid", None)

    def allows_process_time_warp(self):
        """Whether the current resident generation makes Host Time Warp safe.

        This exposes the semantic capability, not bootstrap/catalog bookkeeping.
        """
        return self._connection_error is None and self._generation_ready

    def _guard_bootstrap(self, lifetime, operation):
        pid = lifetime.pid
        if self._recovery.lifetime is None:
            self._recovery.bind(pid)
        if not lifetime.same(ProcessLifetime(*self._recovery.lifetime)):
            raise AdapterError(
                "disconnected", "hades2.error.notAttached", diagnostic="Target process changed before bootstrap"
            )
        pending = self._recovery.begin(pid, BOOTSTRAP_MAILBOX_METHOD)
        try:
            result = operation()
        except AdapterError as error:
            if (
                error.code not in ('outcome_unknown', 'restart_required', 'restore_failed', 'recovery_failed')
                and not self.transport_tainted
                and not self.cleanup_pending
                and self.pending_resume_pid is None
            ):
                self._recovery.require_current(pending, pid)
                self._recovery.complete(pending)
            raise
        # The worker has explicitly acknowledged debugger release. Confirm
        # before retirement so a disk failure cannot relabel a known receipt.
        self._recovery.require_current(pending, pid)
        self._recovery.confirm(pending, {'actionOutcome': 'completed'})
        self._recovery.complete(pending)
        return result

    def attach(self, pid, *, recover_lost_attach=False):
        if recover_lost_attach:
            self._transport.attach(pid, recover_lost_attach=True)
        else:
            self._transport.attach(pid)
        self._connection_error = None
        # A debugger reconnect is the synchronization seam for resident source.
        # Re-bootstrap once even when the same game process survived a manual detach.
        self.invalidate_generation()

    def detach(self):
        self._transport.detach()
        self.invalidate_generation()

    def close(self):
        self._transport.close()

    def invalidate_generation(self):
        self._generation_ready = False
        self._observation_generation = None
        self._observation_revision = None
        self._observation_collections = {}
        revalidate_display_names()

    def status(self, params=None):
        return self._execute_status(params or {}, read_only=False)

    def observe_status(self, params=None):
        return self._execute_status(params or {}, read_only=True)

    def mutate(self, command, params=None):
        return self._execute(command, params or {}, replay=False, read_only=False, batch=None)

    def reconcile(self, calls):
        return self._execute("replay_preferences", {}, replay=True, read_only=False, batch=list(calls))

    @staticmethod
    def _runtime_generation_missing(error):
        message = str(error)
        return error.code == "resident_generation_missing" or (
            error.code == "lua_error" and "__MacGamingTrainerV1" in message and "nil value" in message
        )

    def _acknowledge_result(self, reply, *, handoff=False):
        if self._recovery is not None:
            self._recovery.require_current(reply.recovery_request, self.pid)
            receipt = (
                {'actionOutcome': 'not_executed'}
                if handoff
                else {
                    key: reply.payload[key]
                    for key in ('requestId', 'actionOutcome', 'applied', 'lastAction')
                    if key in reply.payload
                }
            )
            # Persist the decoded receipt before releasing the transport. A
            # crash or failed ACK must never relabel a known action as unknown.
            self._recovery.confirm(reply.recovery_request, receipt)
        acknowledge = getattr(self._transport, "acknowledge_result", None)
        try:
            if acknowledge is not None:
                acknowledge()
        except Exception as error:
            # Decoding/localization already accepted this receipt. Only the
            # connection is terminal; do not relabel the action as unknown or
            # issue another command merely to report the failed release.
            self._connection_error = ResidentConnectionError(
                "restart_required",
                "hades2.error.commandNotExecutedConnectionLost"
                if handoff
                else "hades2.error.commandResultConnectionLost",
                reply.metrics,
                diagnostic=getattr(error, "diagnostic", None) or str(error),
            )
            self.invalidate_generation()
            return self._connection_error
        if self._recovery is not None:
            self._recovery.require_current(reply.recovery_request, self.pid)
            self._recovery.complete(reply.recovery_request)
        return None

    @staticmethod
    def _resident_cleanup_failed(error):
        return error.code == "lua_error" and "MGT_RESIDENT_RESTART_REQUIRED:" in str(error)

    def _execute_status(self, params, read_only):
        runtime_params = dict(params)
        recovered_generation = False
        generation_reset = False
        while True:
            try:
                reply = self._execute("status", runtime_params, replay=False, read_only=read_only, batch=None)
                if generation_reset:
                    return replace(reply, generation_reset=True)
                return reply
            except TransportError as error:
                if self._resident_cleanup_failed(error):
                    raise ResidentSessionError(
                        "restart_required",
                        "hades2.error.residentCleanupFailed",
                        getattr(error, "metrics", ResidentMetrics()),
                        diagnostic=str(error),
                    ) from error
                if not self._runtime_generation_missing(error):
                    raise
                self.invalidate_generation()
                if recovered_generation:
                    raise
                recovered_generation = True
                generation_reset = True
                logging.info("Lua runtime generation reset detected; re-bootstrap status in same debugger attachment")

    def _execute(self, command, params, *, replay, read_only, batch):
        if self._connection_error is not None:
            raise self._connection_error
        if not self.has_attachment:
            raise TransportError(
                "disconnected",
                "hades2.error.notConnected",
                diagnostic="请先连接游戏。",
            )

        runtime_params = dict(params)
        runtime_params["includeCatalogs"] = False

        trait_tray_started = None
        trait_tray_boundaries = 0
        while True:
            if (
                trait_tray_started is not None
                and time.monotonic() - trait_tray_started >= _TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS
            ):
                raise TransportError(
                    "waiting",
                    "hades2.error.traitTrayCloseTimeout",
                    diagnostic="游戏内祝福菜单未能及时关闭，修改尚未执行。",
                )

            observation = self._observation_source(command, runtime_params, batch)
            if command == "status":
                dispatch = f"return __MacGamingTrainerV1.encodeStatus({observation},{LUA_TRANSPORT_RESULT_LIMIT_BYTES})"
            else:
                observation = self._mutation_handoff_source(observation)
                dispatch = "return __MacGamingTrainerV1.encodeObservation(" + observation + ")"
            code = self._bootstrap + "\n" + dispatch if not self._generation_ready else dispatch

            boundary_started = time.monotonic()
            try:
                reply = self._cross(
                    command,
                    code,
                    replay=replay,
                    read_only=read_only,
                    expression_timeout_seconds=(_REPLAY_EXPRESSION_TIMEOUT_SECONDS if batch is not None else None),
                    request_id=runtime_params.get('requestId'),
                )
            except TransportError as error:
                if self._resident_cleanup_failed(error):
                    raise ResidentSessionError(
                        "restart_required",
                        "hades2.error.residentCleanupFailed",
                        getattr(error, "metrics", ResidentMetrics()),
                        diagnostic=str(error),
                    ) from error
                if self._runtime_generation_missing(error):
                    if command == "status":
                        raise
                    self.invalidate_generation()
                    raise ResidentGenerationInvalidated(error) from error
                raise

            handoff = reply.payload.get(_TRAIT_TRAY_HANDOFF_KEY) if isinstance(reply.payload, dict) else None
            if handoff is None:
                break
            connection_error = self._acknowledge_result(reply, handoff=True)
            if connection_error is not None:
                raise connection_error
            if handoff == "unsupported":
                raise TransportError(
                    "incompatible",
                    "hades2.error.traitTrayCloseUnsupported",
                    diagnostic="游戏内祝福菜单缺少受支持的关闭流程，无法安全继续修改。",
                )
            if handoff != "closing":
                raise TransportError(
                    "lua_error",
                    "hades2.error.traitTrayCloseTimeout",
                    diagnostic="游戏内祝福菜单未能及时关闭，修改尚未执行。",
                )
            if trait_tray_started is None:
                trait_tray_started = boundary_started
            trait_tray_boundaries += 1
            elapsed = time.monotonic() - trait_tray_started
            if elapsed >= _TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS:
                raise TransportError(
                    "waiting",
                    "hades2.error.traitTrayCloseTimeout",
                    diagnostic="游戏内祝福菜单未能及时关闭，修改尚未执行。",
                )
            time.sleep(
                min(
                    _TRAIT_TRAY_HANDOFF_POLL_SECONDS,
                    max(0.0, _TRAIT_TRAY_HANDOFF_TIMEOUT_SECONDS - elapsed),
                )
            )

        if trait_tray_started is not None:
            logging.info(
                "TraitTrayHandoff command=%s duration=%.0fms boundaries=%d",
                command,
                (time.monotonic() - trait_tray_started) * 1000,
                trait_tray_boundaries + 1,
            )

        self._generation_ready = True

        last_action = reply.payload.get("lastAction") if isinstance(reply.payload, dict) else None
        outcome_unknown = reply.payload.get("runtimeOutcomeUnknown") is True or (
            isinstance(last_action, dict) and last_action.get("outcome") == "outcome_unknown"
        )
        if outcome_unknown:
            if self._recovery is not None:
                self._recovery.unknown(reply.recovery_request, last_action)
            self._transport.tainted = True
        if isinstance(last_action, dict) and last_action.get("outcome") == "failed" and last_action.get("error"):
            logging.warning(
                "LuaAction command=%s requestId=%s outcome=failed raw=%s",
                last_action.get("command"),
                last_action.get("requestId"),
                last_action.get("error"),
            )

        if outcome_unknown:
            return replace(reply, outcome_unknown=True)
        connection_error = self._acknowledge_result(reply)
        return replace(reply, connection_error=connection_error) if connection_error else reply

    def _observation_source(self, command, params, batch):
        install_nonce = lua_value(uuid.uuid4().hex)
        acknowledged_revision = lua_value(self._observation_revision)
        if batch is None:
            dispatch_value = (
                "__MacGamingTrainerV1.observe("
                + lua_value(command)
                + ","
                + lua_value(params)
                + ","
                + install_nonce
                + ","
                + acknowledged_revision
                + ")"
            )
        else:
            calls = []
            for batch_command, batch_params in batch:
                item_params = dict(batch_params or {})
                item_params["includeCatalogs"] = False
                calls.append('{["command"]=' + lua_value(batch_command) + ',["params"]=' + lua_value(item_params) + "}")
            dispatch_value = (
                "__MacGamingTrainerV1.observeBatch({"
                + ",".join(calls)
                + "},"
                + lua_value(params.get("includeCatalogs") is True)
                + ","
                + install_nonce
                + ","
                + acknowledged_revision
                + ")"
            )
        return dispatch_value

    def _localize_observation(self, payload):
        # The Trait Tray handoff is a control marker, not an observation.
        if _TRAIT_TRAY_HANDOFF_KEY in payload:
            return payload, False
        metadata = payload.pop("__trainerObservation", None)
        if metadata is None:
            # An uncompressed full reply needs no retained-domain state.
            self._observation_generation = None
            self._observation_revision = None
            self._observation_collections = {}
            if self._game_path is not None:
                return localize_catalog(payload, game_path=self._game_path), False
            return localize_catalog(payload), False
        generation = metadata.get("generation")
        revision = metadata.get("revision")
        retained = metadata.get("retained")
        if (
            not isinstance(generation, str)
            or not generation
            or type(revision) is not int
            or revision <= 0
            or not isinstance(retained, list)
        ):
            raise ValueError("Invalid resident observation identity")
        if any(not isinstance(key, str) or key not in _OBSERVATION_COLLECTIONS or key in payload for key in retained):
            raise ValueError("Invalid retained resident collection")
        same_generation = generation == self._observation_generation
        previous = self._observation_collections if same_generation else {}
        if any(key not in previous for key in retained):
            raise ValueError("Resident collection baseline is unavailable")
        if same_generation and self._observation_revision is not None and revision <= self._observation_revision:
            raise ValueError("Resident observation revision did not advance")
        generation_reset = self._observation_generation is not None and not same_generation
        if not same_generation:
            revalidate_display_names()
        if self._game_path is not None:
            payload = localize_catalog(payload, game_path=self._game_path)
        else:
            payload = localize_catalog(payload)
        current = {}
        for key in _OBSERVATION_COLLECTIONS:
            if key in retained:
                current[key] = previous[key]
                payload[key] = _copy_json_collection(previous[key])
            elif key in payload:
                # Neither the returned reply nor the Adapter may mutate the
                # private localized baseline used by a later observation.
                current[key] = _copy_json_collection(payload[key])
        self._observation_generation = generation
        self._observation_revision = revision
        self._observation_collections = current
        return payload, generation_reset

    @staticmethod
    def _mutation_handoff_source(observation):
        return (
            '(function() '
            'local __mgtScreen=(type(ActiveScreens)=="table") and ActiveScreens.TraitTrayScreen or nil;'
            'if __mgtScreen~=nil then '
            'if type(thread)~="function" or type(TraitTrayScreenClose)~="function" then '
            'return {["' + _TRAIT_TRAY_HANDOFF_KEY + '"]="unsupported"} end;'
            'if not __mgtScreen.Closing then thread(TraitTrayScreenClose,__mgtScreen) end;'
            'return {["' + _TRAIT_TRAY_HANDOFF_KEY + '"]="closing"} end;' + 'return ' + observation + ' end)()'
        )

    @property
    def catalog_generation(self):
        return self._observation_generation

    def catalog(self, generation):
        """Read a catalog independently of the action-recovery journal."""
        if (
            not isinstance(generation, str)
            or not generation
            or generation != self.catalog_generation
            or not self.has_attachment
        ):
            return None
        encoded_generation = lua_value(generation)
        limit = LUA_TRANSPORT_RESULT_LIMIT_BYTES
        raw = self._transport.execute(
            f"return __MacGamingTrainerV1.encodeCatalogSnapshot({encoded_generation},{limit})"
        )
        try:
            payload = json.loads(raw)
            if isinstance(payload, dict) and _STATUS_PAGE_KEY in payload:
                payload = json.loads(self._read_snapshot_pages(payload, None, catalog_generation=generation))
            if (
                not isinstance(payload, dict)
                or payload.get("catalogGeneration") != generation
                or generation != self.catalog_generation
                or any(
                    not isinstance(payload.get(key), list)
                    for key in ("boons", "rewards", "nativeRarityOrder", "occurrenceTargets")
                )
            ):
                return None
            if self._game_path is not None:
                return localize_catalog(payload, game_path=self._game_path)
            return localize_catalog(payload)
        except (ValueError, TimeoutError) as error:
            logging.warning("Resident catalog read discarded: %s", error)
            return None
        finally:
            # The command above is catalog-only. A malformed snapshot does not
            # invalidate its transport receipt or any earlier action receipt.
            self._transport.acknowledge_result()

    def _read_snapshot_pages(self, page, recovery_request, *, catalog_generation=None):
        total = page.get("totalBytes")
        if type(total) is not int or total <= LUA_TRANSPORT_RESULT_LIMIT_BYTES:
            raise ValueError("Invalid resident status length")
        offset = 0
        fragments = []
        deadline = time.monotonic() + LUA_EXPRESSION_TIMEOUT_SECONDS
        while True:
            if (
                not isinstance(page, dict)
                or type(page.get("offset")) is not int
                or page.get("offset") != offset
                or type(page.get("totalBytes")) is not int
                or page.get("totalBytes") != total
            ):
                raise ValueError("Unexpected resident snapshot page")
            fragment = page.get(_STATUS_PAGE_KEY)
            if not isinstance(fragment, str) or not fragment:
                raise ValueError("Missing resident status fragment")
            offset += len(fragment.encode("utf-8"))
            if offset > total:
                raise ValueError("Resident status exceeds its declared length")
            fragments.append(fragment)
            if offset == total:
                logging.info(
                    "Lua%s replyBytes=%d pages=%d",
                    "Catalog" if catalog_generation is not None else "Status",
                    total,
                    len(fragments),
                )
                return "".join(fragments)
            if time.monotonic() >= deadline:
                raise TimeoutError("Timed out receiving resident status")

            # Acknowledge each validated fragment. Keep the last reply pending
            # until the reassembled observation passes the normal receipt checks.
            self._transport.acknowledge_result()
            if catalog_generation is None:
                continuation = f"readStatusPage({offset},{LUA_TRANSPORT_RESULT_LIMIT_BYTES})"
            else:
                continuation = (
                    f"readCatalogPage({lua_value(catalog_generation)},{offset},{LUA_TRANSPORT_RESULT_LIMIT_BYTES})"
                )
            raw = self._transport.execute("return __MacGamingTrainerV1." + continuation)
            if recovery_request is not None:
                self._recovery.require_current(recovery_request, self.pid)
            page = json.loads(raw)

    def _cross(self, command, source, *, replay, read_only, expression_timeout_seconds, request_id=None):
        recovery_request = self._recovery.begin(self.pid, command, request_id) if self._recovery is not None else None
        started = time.monotonic()
        crossed = False
        json_duration = 0.0
        localize_duration = 0.0
        generation_reset = False
        observation_error = None
        try:
            if expression_timeout_seconds is None:
                raw = self._transport.execute(source)
            else:
                raw = self._transport.execute(
                    source,
                    expression_timeout_seconds=expression_timeout_seconds,
                )
            crossed = True
            if self._recovery is not None:
                self._recovery.require_current(recovery_request, self.pid)
            boundary_duration = getattr(self._transport, "last_duration", 0.0)
            if type(boundary_duration) not in (int, float) or boundary_duration <= 0:
                boundary_duration = time.monotonic() - started

            phase = time.monotonic()
            payload = json.loads(raw)
            if command == "status" and isinstance(payload, dict) and _STATUS_PAGE_KEY in payload:
                raw = self._read_snapshot_pages(payload, recovery_request)
                boundary_duration = time.monotonic() - started
                phase = time.monotonic()
                payload = json.loads(raw)
            if not isinstance(payload, dict):
                raise TypeError("resident observation must be a JSON object")
            json_duration = time.monotonic() - phase
            if correlation() is not None:
                record("resident.json_decode", json_duration, reply_bytes=len(raw.encode("utf-8")))
            phase = time.monotonic()
            if _ACTION_OBSERVATION_ERROR_KEY in payload:
                observation_error = payload.pop(_ACTION_OBSERVATION_ERROR_KEY)
                receipt = payload.get("lastAction")
                outcome = payload.get("actionOutcome")
                if (
                    not isinstance(observation_error, str)
                    or not isinstance(request_id, str)
                    or not isinstance(receipt, dict)
                    or receipt.get("command") != command
                    or receipt.get("requestId") != request_id
                    or payload.get("requestId") != request_id
                    or outcome not in ("completed", "opened", "accepted", "failed", "outcome_unknown")
                    or receipt.get("outcome") != outcome
                    or payload.get("applied") is not (outcome in ("completed", "opened"))
                ):
                    raise ValueError("Invalid action receipt without a resident observation")
                # The action is known, but no observation revision was consumed.
                # Request fresh live state on the next boundary.
                self._observation_revision = None
            else:
                payload, generation_reset = self._localize_observation(payload)
            localize_duration = time.monotonic() - phase
            record(
                "resident.localization",
                localize_duration,
                response_kind="marker" if _TRAIT_TRAY_HANDOFF_KEY in payload else "full",
            )
        except Exception as error:
            if self._recovery is not None:
                known_failure = (
                    not crossed
                    and isinstance(error, AdapterError)
                    and not self.transport_tainted
                    and not self._resident_cleanup_failed(error)
                    and error.code not in ('outcome_unknown', 'restart_required', 'restore_failed')
                )
                # A verified pre-execution disconnect can clear the transport's
                # PID. Resolve only this owned request; a replacement journal or
                # binding still fails the immutable ownership check.
                target_pid = recovery_request.pid if known_failure and self.pid is None else self.pid
                self._recovery.require_current(recovery_request, target_pid)
                if known_failure:
                    self._recovery.complete(recovery_request)
            boundary_duration = getattr(self._transport, "last_duration", 0.0)
            if type(boundary_duration) not in (int, float) or boundary_duration <= 0:
                boundary_duration = time.monotonic() - started
            metrics = ResidentMetrics(
                boundary_duration=boundary_duration,
                json_duration=json_duration,
                localize_duration=localize_duration,
                expression_duration=(getattr(self._transport, "last_expression_duration", 0.0) or 0.0),
            )
            if crossed:
                self._transport.tainted = True
            logging.info(
                "LuaBoundary command=%s duration=%.0fms outcome=%s crossed_transport=%s replay=%s readOnly=%s decodeError=%s expression=%.0fms",
                command,
                boundary_duration * 1000,
                "outcome_unknown" if crossed else getattr(error, "code", type(error).__name__),
                "yes" if crossed else "no",
                bool(replay),
                bool(read_only),
                type(error).__name__ if crossed else "none",
                metrics.expression_duration * 1000,
            )
            if crossed:
                raise ResidentSessionError(
                    "outcome_unknown",
                    "hades2.error.outcomeUnknownGeneric",
                    metrics,
                    diagnostic="游戏调用结果不明，未自动重试；请检查游戏并重启。",
                ) from error
            if isinstance(error, AdapterError):
                raise ResidentSessionError.from_adapter_error(error, metrics) from error
            raise

        metrics = ResidentMetrics(
            boundary_duration=boundary_duration,
            json_duration=json_duration,
            localize_duration=localize_duration,
            expression_duration=(getattr(self._transport, "last_expression_duration", 0.0) or 0.0),
        )
        logging.info(
            "LuaBoundary command=%s duration=%.0fms outcome=ok crossed_transport=yes replay=%s readOnly=%s expression=%.0fms",
            command,
            metrics.boundary_duration * 1000,
            bool(replay),
            bool(read_only),
            metrics.expression_duration * 1000,
        )
        return ResidentReply(
            payload=payload,
            metrics=metrics,
            generation_reset=generation_reset,
            recovery_request=recovery_request,
            observation_error=observation_error,
        )
