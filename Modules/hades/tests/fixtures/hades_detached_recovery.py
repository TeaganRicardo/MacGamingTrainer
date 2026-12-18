"""Preserve detached runtime receipts across real Host reads and worker restart."""

from copy import deepcopy
import json


def check_detached_recovery(root, host, invoke, contract, records):
    unknown = {"pid": 77, "identity": "synthetic", "method": "set_feature"}
    confirmed = dict(unknown, schemaVersion=2, outcome="confirmed", receipt={"requestId": "a", "value": None})
    corrupt = {"schemaVersion": 99}
    requests = [
        {"id": "observe", "command": "observe_status", "params": {"diagnostics": False}},
        {"id": "status", "command": "status"},
        {"id": "reload", "command": "reload_preferences"},
        {"id": "disconnect", "command": "disconnect"},
    ]

    def receipt(index, request_id):
        return deepcopy(next(row["reply"] for row in contract.batches[str(index)] if row["request"]["id"] == request_id))

    def check(home, batch, expected, *, replace=None):
        actual = invoke(home, host, batch, replace_journal=replace)["replies"]
        for request, seen, wanted in zip(batch, actual, expected, strict=True):
            assert seen == wanted, (home.name, request, seen, wanted)
        return len(actual)

    def bytes_for(value):
        return (" " + json.dumps(value, ensure_ascii=False) + "\n").encode()

    count = 0
    for index, name, preference, document in (
        (2, "pending", "旧版", unknown),
        (1, "confirmed", "Current", confirmed),
        (3, "unavailable", "Invalid", corrupt),
        (4, "absent", "Future", None),
    ):
        home = root / ("detached-recovery-" + name)
        data = home / "Library/Application Support/MacGamingTrainer/hades"
        data.mkdir(parents=True)
        prefs = data / "preferences.json"
        marker = data / "runtime-request.json"
        original_prefs = bytes_for(records[preference])
        prefs.write_bytes(original_prefs)
        original = None if document is None else bytes_for(document)
        if original is not None:
            marker.write_bytes(original)
        expected = [receipt(index, request["id"]) for request in requests]
        count += check(home, requests, expected)
        assert prefs.read_bytes() == original_prefs
        if original is None:
            assert not marker.exists()
        else:
            assert marker.read_bytes() == original

        if name != "pending":
            continue
        # A completely new worker sees the pending receipt. A fixture writer
        # publishes a confirmed receipt between replies while that worker is
        # alive. Fresh observations see it; an exact ID replay remains pinned.
        pending = receipt(index, "status")
        fresh = deepcopy(pending)
        fresh["id"] = "changed-receipt"
        confirmed_state = receipt(1, "status")["result"]["recovery"]
        fresh["result"]["recovery"] = confirmed_state
        replacement = bytes_for(confirmed)
        marker.with_suffix(".json.next").write_bytes(replacement)
        count += check(home, [requests[1], {"id": fresh["id"], "command": "status"}, requests[1]],
                       [pending, fresh, pending], replace=marker)
        assert marker.read_bytes() == replacement and prefs.read_bytes() == original_prefs

        # The published confirmation stays visible across another restart;
        # passive reads and preference reload never clear it.
        for reply in expected:
            reply["result"]["recovery"] = confirmed_state
        count += check(home, requests, expected)
        assert marker.read_bytes() == replacement and prefs.read_bytes() == original_prefs
    print(f"Hades detached recovery: {count} Host replies, original preferences and journal bytes preserved", flush=True)
