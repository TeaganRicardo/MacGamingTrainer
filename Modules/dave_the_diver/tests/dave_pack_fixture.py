"""Real Dave native mailbox and Core-only Pack test staging, never a frontend build."""
from pathlib import Path
import json
import shutil
import subprocess
import sys

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from build_support_fixture import compile_build_tool
from supported_build import native_header
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture

def build_fixture_mailbox(module, declaration, *, cold):
    native = module / "native"
    native.mkdir()
    # Keep the synthetic build identity beside the translation unit. Resolve
    # all other headers from the module, just as the production build does.
    source = (MODULE / "native/CommandMailbox.c").read_text()
    if cold:
        # Simulate PID reuse at the exact native claim boundary. The real
        # producer and its POSTED packet survive, but its recorded birth does not.
        anchor = "    if (epoch && (atomic_load_explicit(&dave_exited_epoch, memory_order_acquire) >= epoch ||"
        assert source.count(anchor) == 1
        source = source.replace(anchor, """    const char *stale = getenv("MGT_DAVE_FIXTURE_STALE_PRODUCER");
    if (slot && epoch && stale && mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED && unlink(stale) == 0)
        ++dave_live_producer.sec;
""" + anchor)
    else:
        # The mounted Host shares the synthetic game's main queue. Step 31
        # simulates the game thread being unavailable without blocking Core.
        # Gate all game-thread update entry points, including real reverse
        # mailbox wakes; skipping only the fixture's timer no longer models
        # an unstarted request once the event source is armed at startup.
        anchor = """EXPORT void MGTDaveUpdate(void) {
    if (!pthread_main_np() || !runtime.read || in_pump || installing) return;
"""
        assert source.count(anchor) == 1
        source = source.replace(anchor, "extern bool fixtureGameThreadAvailable(void);\n" + anchor +
                                "    if (!fixtureGameThreadAvailable()) return;\n")
    (native / "CommandMailbox.c").write_text(source)
    (native / "SupportedBuildIdentity.h").write_text(
        native_header(declaration["supportedBuild"], game_name=declaration["displayName"])
    )
    subprocess.run([
        "xcrun", "clang", "-dynamiclib", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra",
        *(["-DMGT_DAVE_DIRECT_FIXTURE"] if cold else []),
        "-I", ROOT / "Native/CommandMailbox", "-I", MODULE / "native", native / "CommandMailbox.c",
        MODULE / "tests/fixtures/DaveGame.c", "-o", native / "libMGTCommandMailbox.dylib",
    ], check=True)


# The watchdog still owns the Worker process. The only test substitution is
# its executable launcher; the verified manifest, admission, resources and
# real process ownership remain the exact standalone session.
def build_pack_host(directory, binary, profile):
    source = ROOT / "Sources/Core/Runtime/TrainerBackendSession.swift"
    patched = directory / "FixtureBackendSession.swift"
    patched.write_text(source.read_text() + """
extension TrainerBackendSession {
    static func fixturePack(pack: TrainerGamePack, ownedWorker: URL) -> TrainerBackendSession {
        TrainerBackendSession(
            client: BackendClient(process: BackendProcess(executableURL: ownedWorker)),
            packagedWorker: (pack.location.moduleID, pack.location.workerExecutableURL, pack.location.manifestURL),
            standaloneContract: (pack.identity.descriptor, pack.commands, pack.identity.recoversLostOutcomes),
            acquireTargetOwnership: { try TrainerTargetOwnership.acquire(for: pack.identity.descriptor) }
        )
    }
}

// A receipt projection fixture deliberately withholds a numeric reading while
// retaining the real native fixture's owner. It also supplies a changed-owner
// report without ever asking the Worker to execute against that fake binding.
extension BackendReply {
    func fixtureMetricReport(_ change: (inout [String: [String: Any]]) -> Void) -> BackendReply {
        var result = self.result!
        var workbench = result[WorkbenchState.payloadKey] as! [String: Any]
        var controls = workbench["controls"] as! [String: [String: Any]]
        change(&controls)
        workbench["controls"] = controls
        result[WorkbenchState.payloadKey] = workbench
        var next = BackendReply(requestID: UUID().uuidString, command: command,
                                hostProtocolVersion: hostProtocolVersion, moduleProtocolVersion: moduleProtocolVersion,
                                gameID: gameID, operation: operation, announceSuccess: false, success: true,
                                projectedResult: result, projectedState: nil, deferredBody: nil, failure: nil,
                                targetScope: targetScope, hello: nil, save: nil, managementPayload: nil)
        next.targetAccepted = targetAccepted
        next.admittedObservation = admittedObservation
        return next
    }
}
""")
    core = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)
    for language in ("en", "zh-CN"):
        destination = directory / f"{language}.lproj"
        shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", destination, dirs_exist_ok=True)
    build_offline_fixture(profile, modules=[core], patched={source: patched}, output=binary,
                          harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                                           ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                                           MODULE / "tests/fixtures/DaveGame.swift",
                                           MODULE / "tests/fixtures/DavePackHost.swift"])


def seal_fixture_pack(directory, declaration, worker, *, name):
    manifest = directory / "module.json"
    manifest.write_text(json.dumps(declaration))
    shutil.copy2(MODULE / "commands.json", directory / "commands.json")
    pack = directory / name
    pack.mkdir()
    binary = pack / "worker/dave-worker"
    binary.parent.mkdir()
    shutil.copy2(worker, binary)
    for resource in declaration["appResources"]:
        relative = resource["source"]
        if relative.startswith("@supportedBuild/"):
            actual = MODULE / declaration["supportedBuild"]["referenceDirectory"] / relative.split("/", 1)[1]
        else:
            actual = MODULE / relative
        destination = pack / resource["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        fixture = directory / destination.name
        if destination.name == "dave_the_diver.installed_source_hashes.json" or (
                destination.name == "dave_the_diver.unity_plugin.json" and fixture.exists()):
            actual = fixture
        shutil.copy2(actual, destination)
    (pack / "native").mkdir()
    shutil.copy2(directory / "native/libMGTCommandMailbox.dylib", pack / "native/libMGTCommandMailbox.dylib")
    tool = compile_build_tool(directory / "DavePackFixtureTool")
    subprocess.run([str(tool), "emit-pack-manifest", "--manifest", str(manifest),
                    "--pack-dir", str(pack), "--worker", "worker/dave-worker"], cwd=ROOT, check=True)
    return pack / "pack.json", binary


def declare_fixture_identity(directory, declaration, binary):
    import hashlib
    from macho_uuid import macho_slice_uuid
    target = dict(processName=binary.name, bundleIdentifier="",
                  executablePathSuffix=f"{directory.name}/{binary.name}")
    build = declaration["supportedBuild"]
    build["originalExecutableSHA256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
    build["uuid"] = macho_slice_uuid(binary, architecture="arm64", require_filetype=2)
    reference = directory / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {f"{directory.name}/{binary.name}": build["originalExecutableSHA256"]}}))
    return target
