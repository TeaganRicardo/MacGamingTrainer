#!/usr/bin/env python3
"""Run offline requests in a fresh worker. No App, installed game or user data."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]

from Tools.command_metadata import load_command_rows, parse_command_contract  # noqa: E402
from Tools.headless_worker import WorkerSession, decode_json, stage_worker_localizations  # noqa: E402
from Tools.module_inventory import find_module_manifest  # noqa: E402
from reference_module_project import MODULE_ID, create_swift_project  # noqa: E402


def difference(before: dict, after: dict) -> dict:
    """An absent side is omitted. JSON comparison distinguishes False, 0 and null."""
    return {
        key: {side: state[key] for side, state in (("before", before), ("after", after)) if key in state}
        for key in sorted(before.keys() | after.keys())
        if key not in before
        or key not in after
        or json.dumps(before[key], sort_keys=True) != json.dumps(after[key], sort_keys=True)
    }


def contract(manifest: Path) -> dict:
    spec = parse_command_contract(json.loads(manifest.read_text(encoding="utf-8")))
    if spec is None:
        raise ValueError(f"{manifest}: module does not declare commandContract.")
    return {"hello": spec.default_timeout_seconds,
            **{row["name"]: row["timeoutSeconds"] for row in load_command_rows(manifest)}}


def parse_request(raw: str) -> dict:
    request = decode_json(raw)
    if not isinstance(request, dict) or request.keys() - {"id", "command", "params"}:
        raise ValueError("request must be an object with command and optional id, params")
    identity = request.setdefault("id", str(uuid4()))
    if not isinstance(identity, str) or not 1 <= len(identity) <= 128:
        raise ValueError("expected a nonempty request id of at most 128 characters")
    if not isinstance(request.get("command"), str):
        raise ValueError("missing command")
    json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
    return request


def exercise(args, base: Path, report: dict) -> None:
    home = base / "home"
    reference = args.module in ("reference", MODULE_ID)
    refresh = {"command": "status"}
    if reference:
        module = create_swift_project(base / "project")
        manifest = module / "module.json"
        stage_worker_localizations(manifest, module)
        allowed = None  # The Reference adapter has no live transport.
    else:
        if args.scenario:
            raise ValueError("product modules require a reviewed offline Swift fixture and explicit requests")
        manifest = find_module_manifest(args.module)
        policy = manifest.parent / "tests/fixtures/headless.json"
        if not policy.is_file():
            raise ValueError(f"no offline fixture for {args.module}")
        # 'Untrusted' and 'offline intent' are not isolation guarantees. A
        # module must explicitly opt in its detached commands, including the
        # declared refresh used to observe the page before and after requests.
        allowed = set(json.loads(policy.read_text())["swift"])
        workbench = json.loads(manifest.read_text(encoding="utf-8"))["hostCapabilities"].get("workbench")
        if workbench:
            action = json.loads((manifest.parent / workbench).read_text(encoding="utf-8"))["session"]["refresh"]
            offline = action.get("offline", {})
            refresh = {"command": offline.get("command", action["command"]),
                       "params": offline.get("params", action.get("params", {}))}
        if refresh["command"] not in allowed:
            raise ValueError("offline refresh required")
    budgets = contract(manifest)
    game = manifest.parent.name
    requests = [parse_request(raw) for raw in args.request or []]
    if args.scenario == "reference-smoke":
        requests = [
            {"id": "connect", "command": "connect"},
            {"id": "mutation", "command": "set_gold", "params": {"value": 42}},
        ]
    if args.scenario == "reference-save":
        from reference_save_data import ORIGINAL

        slot = home / "ReferenceFixture/Saves/Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
        requests = [
            {
                "id": "open",
                "command": "save_editor_open",
                "params": {
                    "source": {"rootId": "main", "relativePath": "Slot1.json"},
                },
            }
        ]
    for request in requests:
        command = request["command"]
        if command not in budgets or (allowed is not None and command not in allowed):
            raise ValueError(f"not an authorized offline command for {game}: {command}")
    argv = [args.worker.resolve(), manifest]
    session = WorkerSession([*argv, "--game", game], home=home, manifest=manifest)
    report.update(module=game, implementation="swift", steps=session.steps, cleanShutdown=False)

    def send(request):
        reply = session.send(request, timeout=budgets[request["command"]])
        error = reply.get("error", {})
        if error.get("terminal") or error.get("outcomeUnknown") or error.get("code") == "outcome_unknown":
            raise RuntimeError(f"{request['id']}: unknown outcome; stopped without retry")
        return reply

    def probe(command, **params):
        reply = send({"id": str(uuid4()), "command": command, **params})
        if not reply["ok"]:
            raise RuntimeError(f"{command} failed: {reply['error']['code']}")
        return reply["result"]

    start = time.monotonic()
    with session:
        hello = probe("hello")
        if (
            not isinstance(hello.get("game"), dict)
            or hello["game"].get("id") != game
            or hello.get("hostProtocolVersion") != session.identity["protocolVersion"]
            or hello["game"].get("protocolVersion") != session.identity["moduleProtocolVersion"]
        ):
            raise RuntimeError("worker hello does not match selected module")
        warm = time.monotonic()
        report["startupThroughHelloMs"] = (warm - start) * 1000
        before = probe(**refresh)
        seen = {}
        for request in requests:
            reply = send(request)
            first = seen.setdefault(request["id"], len(session.steps) - 1)
            step = session.steps[-1]
            if first != len(session.steps) - 1:
                step["previousStep"] = first
                previous = session.steps[first]
                step["sameReceipt"] = json.dumps(previous["reply"], sort_keys=True) == json.dumps(reply, sort_keys=True)
            if not reply["ok"]:
                break
            if args.scenario == "reference-save" and request["command"] == "save_editor_open":
                scope = {key: reply["result"][key] for key in ("workspaceId", "baselineGeneration")}
                requests.extend(
                    [
                        {"id": "inspect", "command": "save_editor_query", "params": {**scope, "domain": "inventory"}},
                        {"id": "close", "command": "save_editor_close", "params": scope},
                    ]
                )
        after = probe(**refresh)
        report["warmMs"] = (time.monotonic() - warm) * 1000
        report["stateDiff"] = difference(before, after)
    report["cleanShutdown"] = True
    if args.scenario == "reference-save" and slot.read_bytes() != ORIGINAL:
        raise RuntimeError("inspection changed the disposable document")
    report["ok"] = all(step["reply"]["ok"] for step in session.steps)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--module", default="reference")
    parser.add_argument("--implementation", choices=("swift",))
    parser.add_argument("--worker", type=Path, help="trusted local Swift worker built for the selected module")
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument("--request", action="append", metavar="JSON", help="repeat for an ordered sequence")
    selection.add_argument("--scenario", help="reference-smoke, reference-save or an installed offline replay name")
    args = parser.parse_args()
    report = {"ok": False}
    try:
        if args.scenario and args.scenario not in ("reference-smoke", "reference-save"):
            if args.worker or args.implementation or args.module != "reference":
                raise ValueError("replay scenarios own their worker and module; use --scenario alone")
            try:
                from Tools.offline_replay import run_scenario
            except ModuleNotFoundError as error:
                raise ValueError("offline replay unavailable; choose reference-smoke or reference-save") from error

            report = run_scenario(args.scenario)
        else:
            if not args.worker:
                raise ValueError("supply --worker PATH to a built Swift worker")
            with TemporaryDirectory(prefix="mgt-headless-") as directory:
                exercise(args, Path(directory).resolve(), report)
    except (OSError, ValueError, RuntimeError, KeyError, ImportError, AssertionError) as error:
        report.update(ok=False, failure=str(error))
        print(json.dumps(report))
        return 2
    print(json.dumps(report))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
