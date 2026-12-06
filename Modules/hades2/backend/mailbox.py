"""Hades II commands over the Core command mailbox.

Only the game-thread consumer evaluates Lua. Core owns publication, bounded
waiting and receipts; this module maps them onto Hades II errors.
"""

from core.adapter import AdapterError
from core.command_mailbox import (  # noqa: F401 - re-exported status values
    BUSY,
    CANCELLED,
    CAPACITY,
    CLOSED,
    DUPLICATE,
    EMPTY,
    ERROR,
    INVALID,
    OK,
    POISONED,
    STALE,
    SUCCESS,
    UNKNOWN,
    CommandMailbox,
    Refusal,
    UnknownOutcome,
)
from .config import LUA_TRANSPORT_RESULT_LIMIT_BYTES, LUA_TRANSPORT_SOURCE_LIMIT_BYTES
from .operation_budgets import LUA_EXPRESSION_TIMEOUT_SECONDS


# Rejection before source evaluation, emitted by the verified native consumer.
GENERATION_CHANGED = -1000


class Hades2CommandMailbox(CommandMailbox):
    """One attachment lease; a closed or poisoned lease is never reopened."""

    label = "Hades"
    temporary_prefix = "mgt-hades2-mailbox-"
    source_limit = LUA_TRANSPORT_SOURCE_LIMIT_BYTES
    result_limit = LUA_TRANSPORT_RESULT_LIMIT_BYTES

    def _outcome_unknown_error(self, detail):
        return AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric", diagnostic=detail)

    def _restart_required_error(self):
        return AdapterError("restart_required", "hades2.error.restartRequired")

    def _not_connected_error(self):
        return AdapterError("disconnected", "hades2.error.notAttached")

    def _unaccepted_reply_error(self):
        return AdapterError(
            "mailbox_unacknowledged",
            "hades2.error.commandConnectionUnavailable",
            diagnostic="The previous resident reply has not been accepted",
        )

    def _check_payload(self, payload):
        if not 0 < len(payload) <= self.source_limit:
            raise AdapterError("invalid_request", "hades2.error.featureCodeTooLong")

    def _publication_rejected_error(self, result):
        return AdapterError(
            "mailbox_unavailable",
            "hades2.error.commandConnectionUnavailable",
            diagnostic="Mailbox rejected publication: " + str(result),
        )

    def _not_started_error(self, target_lost):
        return AdapterError("disconnected" if target_lost else "waiting", "hades2.error.commandNotExecuted")

    def _close_failed_error(self, status):
        return AdapterError(
            "mailbox_close_failed",
            "hades2.error.commandConnectionUnavailable",
            diagnostic=f"MGTMailboxClose returned {status}",
        )

    def _cancelled_error(self):
        return AdapterError("waiting", "hades2.error.commandNotExecuted")

    def _classify_error(self, receipt, text):
        if "MGT_OUTCOME_UNKNOWN:" in text:
            return UnknownOutcome(text)
        if receipt.status == GENERATION_CHANGED:
            return Refusal(
                AdapterError("resident_generation_missing", "Lua runtime generation changed before command execution")
            )
        return Refusal(AdapterError("lua_error", text or "hades2.error.luaFailed"))

    def execute(self, source, *, timeout_seconds=LUA_EXPRESSION_TIMEOUT_SECONDS):
        return self._execute(source, timeout_seconds)
