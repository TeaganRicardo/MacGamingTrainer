"""Replace one running development worker; the other context stays live."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from portable_worker_fixture import launch_worker_fixture
from reference_module_project import MODULE_ID, ROOT, create_project, tool
from swift_test_compiler import portable_runtime_core_module
sys.path.insert(0, str(ROOT / "Backend"))
from core.protocol import HOST_PROTOCOL_VERSION

MGT_PLATFORM = "both"

# Only copied artifacts and this stdlib driver are available during execution.
LIVE_RECEIPT_REPLAY = r'''
"""Exercise the prebuilt Reference worker's same-lifetime receipt boundary."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time


def same(actual, expected):
    # Wire types matter: true is not 1, an explicit null is not omission.
    assert json.dumps(actual, sort_keys=True) == json.dumps(expected, sort_keys=True), (actual, expected)


def check(root, host_version):
    manifest = root / "module.json"
    module = json.loads(manifest.read_bytes())
    home = root / "live-home"
    peer_home = root / "live-peer"
    data = home / "Library/Application Support/MacGamingTrainer" / module["id"]
    journal = data / "journal.json"
    target = data / "synthetic-target.json"
    envelope = dict(type="result", protocolVersion=host_version, gameID=module["id"],
                    moduleProtocolVersion=module["protocolVersion"])

    @contextmanager
    def connect(directory):
        # Small, request/receipt pairs only. The peer stays live while the
        # first worker processes its late receipt, using a disjoint HOME.
        directory.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root) as temporary:
            session = Path(temporary)
            config = dict(version=1, inlineBytes=4096, hostPID=os.getpid())
            (session / "session.json").write_text(json.dumps(config))
            with subprocess.Popen(
                [root / "worker", manifest, "--game", module["id"]], cwd=directory,
                env=dict(HOME=str(directory), CFFIXED_USER_HOME=str(directory), TMPDIR=temporary,
                         MGT_JSONL_SESSION_V1=temporary, PATH=os.defpath),
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            ) as worker:
                def send(*steps):
                    for request, expected in steps:
                        worker.stdin.write(json.dumps(request).encode() + b"\n")
                        worker.stdin.flush()
                        deadline = time.monotonic() + 10
                        line = b""
                        while not line.endswith(b"\n"):
                            remaining = deadline - time.monotonic()
                            assert remaining > 0 and select.select([worker.stdout], [], [], remaining)[0], request
                            part = os.read(worker.stdout.fileno(), 4096)
                            assert part, (request, worker.poll(), line)
                            line += part
                            assert len(line) <= 4096, request
                        same(json.loads(line), dict(envelope, id=request["id"], **expected))

                try:
                    yield send
                    worker.stdin.close()
                    assert worker.wait(timeout=10) == 0
                    assert not worker.stdout.read(), "unexpected extra Reference reply"
                finally:
                    if worker.poll() is None:
                        worker.kill()
                        worker.wait(timeout=10)

    def step(name, command, tick, expected, **params):
        return dict(id=name, command=command, params=dict(tickMs=tick, **params)), expected

    def state(gold, sends, *, recovery=None, late=False):
        return dict(ok=True, targetScope=dict(kind="observation"),
                    result=dict(connected=True, enabled=True, gold=gold, sends=sends, revision=1,
                                ready=recovery is None, recovery=recovery, generation=1, lateRejected=late))

    pending = dict(pid=4242, method="set_gold", requestId="lost", outcome="unknown", receipt=None)
    uncertain = dict(ok=False, error=dict(code="outcome_unknown", presentation="host.backend.error.outcomeUnknown"))
    refused = dict(ok=False, error=dict(code="restart_required", presentation="fixture.blocked"))
    invalid = dict(ok=False, error=dict(code="invalid_value", presentation="referenceFixture.error.goldRange",
                                       arguments=["0", "9999"]))
    history = ["restore", "invalid", "lost"]
    blocked = state(77, history, recovery=pending)
    peer_data = peer_home / data.relative_to(home)
    peer_target = peer_data / target.name
    peer_journal = peer_data / journal.name
    with connect(home) as a, connect(peer_home) as b:
        a(step("open", "connect", 0, state(0, ["restore"])))
        b(step("open", "connect", 0, state(0, ["restore"])))
        original = target.read_bytes()
        untouched_peer = peer_target.read_bytes()
        a(
            step("invalid", "set_gold", 5, invalid, value=-1),
            step("after-refusal", "status", 6, state(0, ["restore", "invalid"])),
        )
        assert target.read_bytes() == original and not journal.exists(), "ordinary refusal wrote or left a receipt"
        a(
            step("lost", "set_gold", 10, uncertain, value=77, deliverAtMs=80),
            step("observe", "status", 20, blocked),
        )
        before = journal.read_bytes()
        sent = target.read_bytes()
        same(json.loads(sent), dict(generation=1, enabled=True, gold=77, sends=history))
        a(
            step("rebind", "connect", 30, blocked),
            step("late", "status", 80, state(77, history, recovery=pending, late=True)),
            step("still-blocked", "set_gold", 81, refused, value=99),
            step("after-late", "status", 82, blocked),
        )
        b(step("before-peer-write", "status", 82, state(0, ["restore"])))
        assert peer_target.read_bytes() == untouched_peer and not peer_journal.exists(), "unresolved A changed B"
        b(step("peer-write", "set_gold", 83, state(31, ["restore", "peer-write"]), value=31))
        same(json.loads(peer_target.read_bytes()), dict(generation=1, enabled=True, gold=31,
                                                        sends=["restore", "peer-write"]))
        assert not peer_journal.exists(), "confirmed peer write left a receipt"
        assert journal.read_bytes() == before and target.read_bytes() == sent, "late receipt or peer changed A"

    print("Reference late-receipt and independent-root assertions passed")


if __name__ == "__main__":
    check(Path(__file__).resolve().parent, int(sys.argv[1]))
'''


def run(base: Path) -> None:
    project = base / "checkout"
    module = create_project(project)
    manifest = module / "module.json"
    metadata = json.loads(manifest.read_text())
    catalog = module / "backend/synthetic/catalog.json"
    catalog.parent.mkdir()
    catalog.write_text("true")
    metadata["appResources"].append({"source": "backend/synthetic/catalog.json", "destination": "catalog.json"})
    manifest.write_text(json.dumps(metadata))
    source = module / "worker/ReferenceWorker.swift"
    fixture = ROOT / "tests/fixtures/reference_fixture/ReplayAdapter.swift"
    replay = fixture.read_text().replace(
        "        file = dataDirectory",
        r'''        let home = ProcessInfo.processInfo.environment["HOME"]!
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        for path in ["backend/synthetic/catalog.json"] {
            guard try Data(contentsOf: module.appendingPathComponent(path)) == Data("true".utf8) else {
                throw WorkerFailure.invalid("catalog no longer matches this build")
            }
        }
        let brokenBuild = false
        if brokenBuild && FileManager.default.fileExists(atPath: home + "/fail-start") {
            throw WorkerFailure.invalid("blocked live startup")
        }
        // The lease lives until process exit, not merely adapter.close().
        let fd = open(home + "/lease", O_RDWR | O_CREAT, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw WorkerFailure.invalid("overlapping writers")
        }
        file = dataDirectory''',
    ).replace(
        '        fields["sends"]',
        '''        if let barrier = params["barrier"] as? String {
            while !FileManager.default.fileExists(atPath: barrier) { Thread.sleep(forTimeInterval: 0.01) }
        }
        fields["revision"] = 1
        fields["sends"]''',
    ).replace(
        "    private let file: URL", "    private let child = MailboxBootstrapChild()\n    private let file: URL",
    ).replace(
        "            try session.observe(reply, for: owner, verifiedReady: true)",
        """            if let mode = params["bootstrap"] as? String {
                return try probeChild(mode, owner: owner)
            }
            try session.observe(reply, for: owner, verifiedReady: true)""",
    )
    replay += "\n" + fixture.with_name("BootstrapProbe.swift").read_text()
    child = base / "OwnedBootstrap"
    subprocess.run(["swiftc", ROOT / "tests/fixtures/swift/BootstrapChild.swift", "-o", child], check=True)
    child_stat = child.stat()
    source.write_text(source.read_text().replace(
        "typealias SelectedWorkerAdapter = ReferenceWorker", "typealias SelectedWorkerAdapter = ReplayAdapter"
    ) + "\n" + replay)
    worker = base / "initial"
    tool(project, "build_swift_worker.py", MODULE_ID, "--development", "--output", worker)
    # #1528: the build still uses development tooling. The separate replay
    # needs just the artifact, manifest, static catalog and a stdlib driver.
    isolated = base / "prebuilt"
    destination = isolated / catalog.relative_to(module)
    destination.parent.mkdir(parents=True)
    shutil.copy2(catalog, destination)
    shutil.copy2(manifest, isolated / manifest.name)
    shutil.copy2(worker, isolated / "worker")
    driver = shutil.copy2(fixture.with_name("worker_recovery.py"), isolated)
    launch_worker_fixture(
        [sys.executable, "-I", "-S", str(driver), str(HOST_PROTOCOL_VERSION)],
        journey="native.reference_worker_recovery", budgets={"native.reference_worker_recovery": 45.0},
        cwd=isolated, check=True,
    )
    live_driver = isolated / "worker_live_receipts.py"
    live_driver.write_text(LIVE_RECEIPT_REPLAY)
    launch_worker_fixture(
        [sys.executable, "-I", "-S", str(live_driver), str(HOST_PROTOCOL_VERSION)],
        journey="native.reference_worker_recovery", budgets={"native.reference_worker_recovery": 45.0},
        wrapper_step="same_worker_late_receipt", cwd=isolated, check=True,
    )
    candidate = source.read_text().replace('fields["revision"] = 1', 'fields["revision"] = 2')
    source.write_text(candidate.replace('["backend/synthetic/catalog.json"]',
                                        '["backend/synthetic/catalog.json", "catalog.json"]'))
    host = base / "host"
    subprocess.run([
        "swiftc", "-parse-as-library", "-package-name", "MacGamingTrainer", "-D", "MGT_DEVELOPMENT_WORKER",
        *portable_runtime_core_module().sources, ROOT / "Sources/Core/Runtime/DevelopmentWorker.swift",
        ROOT / "tests/fixtures/swift/DevelopmentWorkerRestart.swift", "-o", host,
    ], check=True)
    home = base / "a"
    home.mkdir()
    (base / "b").mkdir()
    scratch = base / "tmp"
    scratch.mkdir()
    result = launch_worker_fixture(
        [str(host), str(worker), str(manifest), MODULE_ID, str(HOST_PROTOCOL_VERSION),
         str(json.loads(manifest.read_text())["protocolVersion"])],
        journey="native.development_worker_restart", budgets={"native.development_worker_restart": 90.0},
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(scratch),
                 MGT_DEVELOPMENT_CHECKOUT=str(project)),
        text=True, capture_output=True,
    )
    assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
    # No module-only build may replace or modify the separately built peer.
    assert (child.stat().st_ino, child.stat().st_mtime_ns) == (child_stat.st_ino, child_stat.st_mtime_ns)
    assert not list(scratch.glob("mgt-*")), list(scratch.iterdir())
    print(json.dumps(json.loads(result.stdout.splitlines()[-1])))


if __name__ == "__main__":
    if sys.platform == "darwin":
        subprocess.run(["bash", "build.sh", "--typecheck", "--development-worker", "--all"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory() as directory:
        run(Path(directory))
