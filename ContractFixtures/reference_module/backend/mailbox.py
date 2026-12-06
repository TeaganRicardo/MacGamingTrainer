"""Reference Fixture commands over the Core command mailbox.

The native consumer (native/CommandMailbox.c) runs each request on the target's
main thread. Core owns publication, bounded waiting and every receipt
transition; this module names its errors and says whether an error receipt is a
known refusal or an unknown outcome. A game module keeps this shape and
replaces the payload and that classification.
"""

from core.adapter import AdapterError
from core.command_mailbox import CommandMailbox, Refusal, UnknownOutcome, check_install_status

# REQUEST_REFUSED in native/CommandMailbox.c: the request was refused before any of it ran.
REQUEST_REFUSED = -1000
REQUEST_LIMIT_BYTES = 65536
RESULT_LIMIT_BYTES = 65536
COMMAND_TIMEOUT_SECONDS = 2.0


class ReferenceFixtureCommandMailbox(CommandMailbox):
    """One attachment lease; a closed or poisoned lease is never reopened."""

    label = "Reference Fixture"
    temporary_prefix = "mgt-reference-fixture-mailbox-"
    source_limit = REQUEST_LIMIT_BYTES
    result_limit = RESULT_LIMIT_BYTES

    def _outcome_unknown_error(self, detail):
        return AdapterError("outcome_unknown", "referenceFixture.error.outcomeUnknown", diagnostic=detail)

    def _restart_required_error(self):
        return AdapterError("restart_required", "referenceFixture.error.restartRequired")

    def _not_connected_error(self):
        return AdapterError("disconnected", "referenceFixture.error.notConnected")

    def _unaccepted_reply_error(self):
        return AdapterError(
            "mailbox_unacknowledged",
            "referenceFixture.error.commandConnectionUnavailable",
            diagnostic="The previous reply has not been accepted",
        )

    def _check_payload(self, payload):
        if not 0 < len(payload) <= self.source_limit:
            raise AdapterError("invalid_request", "referenceFixture.error.requestTooLong")

    def _publication_rejected_error(self, result):
        return AdapterError(
            "mailbox_unavailable",
            "referenceFixture.error.commandConnectionUnavailable",
            diagnostic="Mailbox rejected publication: " + str(result),
        )

    def _not_started_error(self, target_lost):
        return AdapterError("disconnected" if target_lost else "waiting", "referenceFixture.error.commandNotExecuted")

    def _close_failed_error(self, status):
        return AdapterError(
            "mailbox_close_failed",
            "referenceFixture.error.commandConnectionUnavailable",
            diagnostic=f"MGTMailboxClose returned {status}",
        )

    def _cancelled_error(self):
        return AdapterError("waiting", "referenceFixture.error.commandNotExecuted")

    def _classify_error(self, receipt, text):
        if receipt.status == REQUEST_REFUSED:
            return Refusal(AdapterError("refused", "referenceFixture.error.commandRefused", diagnostic=text))
        # Any other error may have stopped part-way through the request.
        return UnknownOutcome(text or "The command failed after it started")

    def execute(self, payload, *, timeout_seconds=COMMAND_TIMEOUT_SECONDS):
        return self._execute(payload, timeout_seconds)


def check_install(status, message, mailbox, transport):
    """Raise for a failed MGTCommandMailboxInstall. Restart-required poisons the lease and taints the attachment."""
    check_install_status(
        status,
        message,
        mailbox,
        transport,
        restart_required_key="referenceFixture.error.restartRequired",
        refused_key="referenceFixture.error.commandConnectionUnavailable",
    )
