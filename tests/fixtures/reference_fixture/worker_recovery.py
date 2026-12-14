"""Run the prebuilt Reference replay worker without the legacy backend or Host."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def same(actual, expected):
    # Wire types matter: true is not 1, an explicit null is not omission.
    assert json.dumps(actual, sort_keys=True) == json.dumps(expected, sort_keys=True), (actual, expected)


def check(root, host_version):
    manifest = root / "module.json"
    module = json.loads(manifest.read_bytes())
    home = root / "home"
    home.mkdir()
    data = home / "Library/Application Support/MacGamingTrainer" / module["id"]
    journal = data / "journal.json"
    target = data / "synthetic-target.json"
    envelope = dict(type="result", protocolVersion=host_version, gameID=module["id"],
                    moduleProtocolVersion=module["protocolVersion"])

    def exchange(*steps):
        # Only small inline JSONL frames. Don't use the legacy framing or replay helpers.
        with tempfile.TemporaryDirectory(dir=root) as directory:
            session = Path(directory)
            config = dict(version=1, inlineBytes=4096, hostPID=os.getpid())
            (session / "session.json").write_text(json.dumps(config))
            result = subprocess.run(
                [root / "worker", manifest, "--game", module["id"]], cwd=home,
                env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=directory,
                         MGT_JSONL_SESSION_V1=directory, PATH=os.defpath),
                input=b"".join(json.dumps(request).encode() + b"\n" for request, _ in steps),
                stdout=subprocess.PIPE, timeout=10, check=True,
            )
        rows = [json.loads(line) for line in result.stdout.splitlines()]
        assert len(rows) == len(steps), rows
        for (request, expected), row in zip(steps, rows):
            same(row, dict(envelope, id=request["id"], **expected))

    def step(name, command, tick, expected, **params):
        return dict(id=name, command=command, params=dict(tickMs=tick, **params)), expected

    def state(gold, sends, *, recovery=None, generation=1):
        return dict(ok=True, targetScope=dict(kind="observation"),
                    result=dict(connected=True, enabled=True, gold=gold, sends=sends, revision=1,
                                ready=recovery is None, recovery=recovery, generation=generation, lateRejected=False))

    pending = dict(pid=4242, method="set_gold", requestId="lost", outcome="unknown", receipt=None)
    uncertain = dict(ok=False, error=dict(code="outcome_unknown", presentation="host.backend.error.outcomeUnknown"))
    refused = dict(ok=False, error=dict(code="restart_required", presentation="fixture.blocked"))
    history = ["restore", "lost"]
    blocked = state(77, history, recovery=pending)
    exchange(
        step("open", "connect", 0, state(0, ["restore"])),
        step("lost", "set_gold", 10, uncertain, value=77, deliverAtMs=80),
        step("observe", "status", 20, blocked),
    )
    before = journal.read_bytes()
    sent = target.read_bytes()
    same(json.loads(sent), dict(generation=1, enabled=True, gold=77, sends=history))

    # Reusing read IDs in a fresh worker must not replay cached receipts.
    # A second restart past the lost reply's due time is still not a new target.
    for tick in (30, 90):
        exchange(
            step("open", "connect", tick, blocked),
            step("blocked", "set_gold", tick + 1, refused, value=99),
            step("observe", "status", tick + 2, blocked),
        )
        assert journal.read_bytes() == before and target.read_bytes() == sent

    # Only the synthetic target lifetime changes. Restore the setting once,
    # clear the old receipt explicitly and dispatch one fresh write, not two.
    restored = [*history, "restore"]
    written = [*restored, "fresh"]
    edit = step("fresh", "set_gold", 120, state(42, written, generation=2), value=42)
    exchange(
        step("open", "connect", 100, blocked),
        step("replace", "connect", 110, state(0, restored, generation=2), replacement=True),
        edit, edit,
        step("verify", "status", 130, state(42, written, generation=2)),
    )
    assert not journal.exists()
    same(json.loads(target.read_bytes()), dict(generation=2, enabled=True, gold=42, sends=written))


if __name__ == "__main__":
    check(Path(__file__).resolve().parent, int(sys.argv[1]))
