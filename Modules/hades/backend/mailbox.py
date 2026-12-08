"""Hades I commands over the Core command mailbox.

Only the game main thread evaluates Lua. Core owns publication, bounded
waiting and receipts; this module maps them onto Hades errors.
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
from .operation_budgets import EXPRESSION_TIMEOUT_MICROSECONDS


GENERATION_CHANGED = -1000
STACK_UNAVAILABLE = -1001

DEFAULT_TRANSPORT_MODE = 'mailbox'
LUA_SOURCE_LIMIT_BYTES = 1_048_576
LUA_RESULT_LIMIT_BYTES = 262144

KNOWN_LUA_REFUSAL_KEYS = (
    'heroNotReady',
    'resourcesNotReady',
    'runtimeNotReady',
    'invalidValue',
    'staleTarget',
    'staleTrait',
    'unsupportedTrait',
    'traitWeaponRequired',
    'traitSlotOccupied',
    'staleRoom',
    'staleDoor',
    'worldUnavailable',
    'chamberObjectExists',
    'chamberObjectPlacement',
    'chamberObjectData',
    'sellDataUnavailable',
    'sellScreenBusy',
    'sellScreenNotOpened',
    'unsupportedRuntime',
)


class HadesCommandMailbox(CommandMailbox):
    """One attachment lease; a closed or poisoned lease is never reopened."""

    label = 'Hades'
    temporary_prefix = 'mgt-hades-mailbox-'
    source_limit = LUA_SOURCE_LIMIT_BYTES
    result_limit = LUA_RESULT_LIMIT_BYTES

    def _outcome_unknown_error(self, detail):
        return AdapterError('outcome_unknown', 'hades.error.outcomeUnknown', diagnostic=detail)

    def _restart_required_error(self):
        return AdapterError('restart_required', 'hades.error.restartRequired')

    def _not_connected_error(self):
        return AdapterError('not_connected', 'hades.error.notConnected')

    def _unaccepted_reply_error(self):
        return AdapterError(
            'restart_required',
            'hades.error.restartRequired',
            diagnostic='The previous resident reply has not been accepted',
        )

    def _check_payload(self, payload):
        if not payload:
            raise ValueError('Hades Lua request cannot be empty')
        if len(payload) > self.source_limit:
            raise ValueError('Hades Lua request exceeds 1 MiB')

    def _publication_rejected_error(self, result):
        return AdapterError(
            'runtime_not_ready',
            'hades.error.runtimeNotReady',
            diagnostic='Mailbox rejected publication: ' + str(result),
        )

    def _not_started_error(self, target_lost):
        if target_lost:
            return AdapterError(
                'not_connected', 'hades.error.notConnected', diagnostic='Game exited before mailbox command started'
            )
        return AdapterError(
            'runtime_not_ready',
            'hades.error.runtimeNotReady',
            diagnostic='Hades mailbox command did not start before deadline',
        )

    def _close_failed_error(self, status):
        return AdapterError(
            'detach_failed',
            'hades.error.detachFailed',
            diagnostic=f'MGTMailboxClose returned {status}',
        )

    def _cancelled_error(self):
        return AdapterError(
            'runtime_not_ready',
            'hades.error.runtimeNotReady',
            diagnostic='Hades mailbox command was cancelled before execution',
        )

    def _classify_error(self, receipt, text, *, mutating):
        if 'hades.error.outcomeUnknown' in text or 'MGT_OUTCOME_UNKNOWN:' in text:
            return UnknownOutcome(text)
        if receipt.status == GENERATION_CHANGED:
            return Refusal(
                AdapterError(
                    'resident_generation_missing',
                    'hades.error.runtimeNotReady',
                    diagnostic=text or 'Lua runtime generation changed before command execution',
                )
            )
        if receipt.status == STACK_UNAVAILABLE:
            return Refusal(AdapterError('runtime_not_ready', 'hades.error.runtimeNotReady', diagnostic=text))
        if 'hades.error.restartRequired' in text:
            return Refusal(AdapterError('restart_required', 'hades.error.restartRequired', diagnostic=text))
        for key in KNOWN_LUA_REFUSAL_KEYS:
            if 'hades.error.' + key in text:
                return Refusal(AdapterError('runtime_not_ready', 'hades.error.' + key, diagnostic=text))
        if mutating:
            return UnknownOutcome(text or 'Unexpected Lua error during mutating command')
        return Refusal(AdapterError('lua_error', 'hades.error.debuggerCall', diagnostic=text or 'Lua execution failed'))

    def execute(self, source, *, timeout_seconds=EXPRESSION_TIMEOUT_MICROSECONDS / 1_000_000, mutating=False):
        return self._execute(source, timeout_seconds, mutating=mutating)
