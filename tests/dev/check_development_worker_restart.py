"""Manual native development Host restart/rollback check on disposable Reference workers."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT)]

from portable_worker_fixture import launch_worker_fixture  # noqa: E402
from reference_module_project import MODULE_ID, create_swift_project  # noqa: E402
from swift_fixture_layout import portable_runtime_core_module  # noqa: E402
from Tools.manifest_contract import HOST_PROTOCOL_VERSION  # noqa: E402


def run(base: Path) -> None:
    project = base / "checkout"
    module = create_swift_project(project)
    manifest = module / "module.json"
    metadata = json.loads(manifest.read_text())
    catalog = module / "backend/synthetic/catalog.json"
    catalog.parent.mkdir(parents=True)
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
    # Deny the old subprocess after project setup, for both the initial
    # native build and every rebuild launched by the actual Host.
    blockers = base / "blocked"
    blockers.mkdir()
    for name in ("python", "python3"):
        stub = blockers / name
        stub.write_text("#!/bin/bash\nexit 99\n")
        stub.chmod(0o755)
    env = dict(os.environ, PATH=f"{blockers}{os.pathsep}{os.environ['PATH']}")
    subprocess.run(["bash", str(project / "Tools/build_swift_worker.sh"), MODULE_ID,
                    "--development", "--output", str(worker)], env=env, check=True)
    candidate = source.read_text().replace('fields["revision"] = 1', 'fields["revision"] = 2')
    source.write_text(candidate.replace('["backend/synthetic/catalog.json"]', '["catalog.json"]'))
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
        env=dict(env, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(scratch),
                 MGT_DEVELOPMENT_CHECKOUT=str(project)),
        text=True, capture_output=True,
    )
    assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
    # No module-only build may replace or modify the separately built peer.
    assert (child.stat().st_ino, child.stat().st_mtime_ns) == (child_stat.st_ino, child_stat.st_mtime_ns)
    assert not list(scratch.glob("mgt-*")), list(scratch.iterdir())
    print(json.dumps(json.loads(result.stdout.splitlines()[-1])))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-development-restart-") as directory:
        run(Path(directory).resolve())
