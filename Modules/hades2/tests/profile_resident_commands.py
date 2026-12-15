"""Opt-in #1364 resident CPU profile. From the repository root, with Lua 5.2:

    python3 Modules/hades2/tests/profile_resident_commands.py --size 96 --samples 100
    python3 Modules/hades2/tests/profile_resident_commands.py --size 24 --samples 300

Compare revisions on the same machine and Lua build. This uses the existing
synthetic pipe, not an installed game. No frame wait, native game work,
Python localization, Host delivery or rendering is timed. No timing gate.
"""

import argparse
from collections import defaultdict
import json
from math import ceil
import os
from pathlib import Path
import platform
from statistics import median
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core.operation_profile import normalize_record, operation
from games.hades2.resident_session import Hades2ResidentSession
from offline_lua_transport import OfflineLuaTransport

WARMUP = 3
CASES = ("set_feature.fresh", "set_feature.repeat", "spawn_reward.fresh", "spawn_reward.repeat", "status")


def exercise(transport, session, samples, size):
    with operation("setup", "status"):
        baseline = session.observe_status().payload
    if len(baseline["currentRunTraits"]) != size or len(baseline["resources"]) != size:
        raise ValueError("Synthetic inventory did not match the requested workload")
    fire, currency = 3, 100
    for index in range(samples + WARMUP):
        enabled = index % 2 == 0
        for case in CASES:
            command = case.split(".")[0]
            if case.endswith(".fresh"):
                # Invalidate all three retained domains outside the measured command.
                fire, currency = 7 - fire, 201 - currency
                transport.execute("""
                    CurrentRun.CurrentRoom = {}
                    CurrentRun.Hero.Elements.Fire = 7 - CurrentRun.Hero.Elements.Fire
                    GameState.Resources.MetaCurrency = 201 - GameState.Resources.MetaCurrency
                    return '{}'
                """)
            identity = f"{index:06d}:{case}"
            with operation(identity, command):
                if command == "status":
                    reply = session.observe_status()
                elif command == "set_feature":
                    reply = session.mutate(command, {"feature": "infiniteHealth", "value": enabled})
                else:
                    # A repeat is a new action on unchanged collections, never a retry.
                    receipt = "fixture-" + identity
                    reply = session.mutate(command, {"reward": "MetaCurrencyDrop", "requestId": receipt})
                    action = reply.payload["lastAction"]
                    if action["requestId"] != receipt or action["outcome"] != "completed" or reply.payload["duplicate"]:
                        raise ValueError("Expected a distinct completed fixture action")
            if reply.outcome_unknown or reply.connection_error or reply.observation_error:
                raise ValueError("Unconfirmed synthetic observation; stopping without retry")
            state = reply.payload
            if (state["activeFeatures"]["infiniteHealth"] is not enabled
                    or next(r["count"] for r in state["elements"] if r["id"] == "Fire") != fire
                    or next(r["count"] for r in state["resources"] if r["id"] == "MetaCurrency") != currency):
                raise ValueError("Stale synthetic observation")


def summarize(events, samples):
    requests = defaultdict(dict)
    for line in events.read_text().splitlines():
        if not line.startswith("OperationProfile "):
            continue
        event = normalize_record(json.loads(line.split(" ", 1)[1]))
        key = (event["request_id"], event["command"])
        phase = event["phase"]
        if phase in requests[key]:
            raise ValueError(f"Duplicate {phase} for {key}")
        requests[key][phase] = event

    def pair(values):
        values = sorted(values)
        p95 = values[ceil(.95 * len(values)) - 1]
        return f"{median(values):g}/{p95}" if isinstance(p95, int) else f"{median(values):.3f}/{p95:.3f}"

    print("case  dispatch_ms*  reconciliation_ms  observation_ms  JSON_ms  resident_ms  reply_bytes")
    for case in CASES:
        command = case.split(".")[0]
        rows = []
        for index in range(WARMUP, samples + WARMUP):
            phases = requests[f"{index:06d}:{case}", command]
            encoded = phases["resident.json_serialize"]
            if encoded["response_kind"] != ("patch" if case.endswith(".repeat") else "full"):
                raise ValueError(f"Unexpected observation type for {case}")
            dispatch = "resident.read_dispatch" if command == "status" else "resident.mutation_dispatch"
            # materialize_dispatch already contains the first three columns.
            rows.append((phases[dispatch]["elapsed_ms"], phases["resident.reconciliation"]["elapsed_ms"],
                         phases["resident.observation"]["elapsed_ms"], encoded["elapsed_ms"],
                         phases["resident.materialize_dispatch"]["elapsed_ms"] + encoded["elapsed_ms"],
                         encoded["reply_bytes"]))
        print(case, *(pair(values) for values in zip(*rows, strict=True)))
    print("* Remaining read/mutation dispatch including bookkeeping. Resident = materialize + JSON per request.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--size", type=int, choices=(24, 96), default=96)
    parser.add_argument("--samples", type=int, default=100)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="mgt-resident-profile-") as home:
        events = Path(home) / "events"
        with patch.dict(os.environ, HOME=home, MGT_PROFILE_EVENTS=str(events), MGT_PROFILE_OPERATIONS="1",
                        MGT_PROFILE_TRAITS=str(args.size), MGT_PROFILE_RESOURCES=str(args.size), MGT_PROFILE_CATALOG="256"):
            transport = OfflineLuaTransport()
            try:
                session = Hades2ResidentSession(transport, game_path=Path(home) / "Synthetic.app")
                exercise(transport, session, args.samples, args.size)
            finally:
                transport.close()
        print(f"Offline Lua 5.2 CPU ms, median/p95 (nearest rank); {platform.system()} {platform.machine()}, "
              f"Python {platform.python_version()}; {args.size} traits/resources, catalog 256; "
              f"n={args.samples}/case after setup + {WARMUP} warm-up rounds")
        print("Synthetic stubs only; excludes native game, frame wait, Python, Host and rendering.")
        summarize(events, args.samples)


if __name__ == "__main__":
    main()
