# Application-owned mailbox receipt observation (historical prototype)

This is a test-only prototype, superseded in production by the
[retained-receipt recovery path](../../../Sources/Backend/Mailbox/RetainedReceiptRecovery.swift).

Run `python3 tests/test_native_owned_mailbox_receipts.py` on Linux or macOS to compile the
portable C owner and query it through the Swift recovery journal. Keep the C
owner alive across client instances; an evicted or missing receipt is unknown,
not proof of non-execution. Native completion, a classified refusal, and an
atomic pre-claim cancellation are distinct results, keyed by lease generation,
sequence and exact request ID bytes, and by the owner’s verified PID and start
token. The query neither acknowledges nor submits
commands, and the journal observation neither changes disk state nor clears its
existing fence. This portable test does not add a rendezvous opcode, connect to a
game, or enable recovery for a shipped adapter.
