# Native mailbox and journal contracts

Run `python3 tests/test_native_owned_mailbox_receipts.py` on Linux or macOS.
The fixtures use the shipping C protocol/consumer headers and Swift journal:
one successful claim, exact keyed terminal receipts, cancellation, poisoning,
durable settlement and schema migration. Native rendezvous and replacement
Worker recovery are additionally exercised by `tests/test_native_mailbox_rendezvous_macos.py`.
