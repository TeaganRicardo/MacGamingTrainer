"""Legacy differential for the isolated #1521 receipt and replacement replay."""

import json
from tempfile import mkdtemp

from core.adapter import AdapterError
from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
from games.hades2.recovery import Hades2RecoveryJournal
from hades2_adapter_fixture import hades2_adapter_context
from hades2_durable_recovery_fixture import FixtureTransport
from hades2_swift_diagnostic_oracle import expected_swift_reply
from hades2_worker_recovery import change, failed_observation, receipt, replacement, snapshot


def python_outcome(root, key, result, *, lose_ack=False):
    def lost():
        raise OSError("lost ACK")

    # Cross the real adapter and router: a receipt can be acknowledged
    # successfully while the adapter must still return a typed error.
    transport = FixtureTransport(snapshot(1))
    transport.pid = 4242
    context = hades2_adapter_context(mkdtemp(prefix=f"python-{key}-", dir=root))
    adapter = Hades2Adapter(context=context, transport=transport, identity=lambda pid: "birth-A")
    adapter.runtime.set_game_path(root / "Fixture.app")
    router = JsonlRequestRouter(adapter)
    assert router.handle(dict(id="initial", command="status"))["result"]["health"] == 41
    transport.result = result
    transport.acknowledge = lost if lose_ack else None
    outcome = router.handle(change(key))
    assert not outcome["ok"] and router.handle(change(key)) == outcome
    assert len(transport.calls) == 2  # One baseline and exactly one action.
    return outcome, adapter.recovery


def same_outcome(reply, expected):
    expected = expected_swift_reply(expected)
    assert reply["ok"] is False and reply["error"] == expected["error"]
    assert reply["targetScope"] == expected["targetScope"] == {"kind": "process", "pid": 4242}
    for key in ("health", "pid", "status", "scene", "connected", "catalogGeneration", "recovery",
                "requestId", "applied", "actionOutcome", "duplicate", "lastAction"):
        assert reply["state"].get(key) == expected["state"].get(key), (key, reply, expected)


def same_record(journal, expected):
    # Each dispatch mints its own UUID. Compare every other field, including the receipt.
    actual = Hades2RecoveryJournal(journal).read()
    reference = expected.read()
    for doc in (actual, reference):
        row, = doc["requests"]
        assert row.pop("id")
    assert actual == reference, (actual, reference)


def compare_recovery(root, run, evidence):
    journal = hades2_adapter_context(root).data_dir / "runtime-recovery.json"
    journal.parent.mkdir(parents=True, exist_ok=True)
    for key, result in (
        ("no", AdapterError("waiting", "hades2.error.commandNotExecuted")),
        ("first", failed_observation("first")),
        ("ack", snapshot(2, **receipt("ack"))),
        ("both", failed_observation("both")),
    ):
        expected, reference = python_outcome(root, key, result, lose_ack=key in ("ack", "both"))
        same_outcome(evidence["actions"][key], expected)
        if key in ("no", "first"):
            assert reference.read() is None
        else:
            # Decode the exact Swift bytes with the old codec, not a reconstructed record.
            journal.write_text(evidence["records"][key])
            same_record(journal, reference)

    # The replacement worker and Python bind must both refuse a surviving unknown action.
    lost = AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric")
    expected, reference = python_outcome(root, "once", lost)
    same_outcome(evidence["actions"]["once"], expected)
    journal.write_text(evidence["records"]["once"])
    same_record(journal, reference)
    try:
        reference.bind(4242)
    except AdapterError as error:
        assert evidence["rejected"] == {"code": error.code, "presentation": error.presentation}
    else:
        raise AssertionError("Python accepted an unresolved action")
    queries, frames = replacement()
    (root / "transcript.json").write_text(json.dumps(dict(pid=4242, identity="birth-A", frames=frames)))
    (root / "requests.json").write_text(json.dumps(queries))
    before = journal.read_bytes()
    expected_presence = [expected_swift_reply(reply) for reply in run(root, "python")]
    assert evidence["presence"] == expected_presence
    assert journal.read_bytes() == before
    journal.unlink()
    print("Hades II recovery: five action outcomes, three durable records and four presence replies matched Python")
