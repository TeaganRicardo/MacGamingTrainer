"""Real Dave native mailbox and the transitional, shared native acceptance executable."""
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
    shutil.copyfile(MODULE / "native/CommandMailbox.c", native / "CommandMailbox.c")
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
def build_pack_host(directory, binary, profile, *, legacy_mode):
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
""")
    fixtures = ROOT / "tests/fixtures/swift"
    own = MODULE / "tests/fixtures"
    harness = [fixtures / "InMemoryDefaults.swift", fixtures / "NativeAccessibility.swift", own / "DaveGame.swift"]
    for language in ("en", "zh-CN"):
        destination = directory / f"{language}.lproj"
        shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", destination, dirs_exist_ok=True)
    if has_legacy_frontend():
        # The bundled frontend is still shipped during the proof stage.
        # Preserve its old executable bodies verbatim except their entry
        # attributes, and dispatch both old and new journeys from one build.
        staged = directory / "fixture-entries"
        staged.mkdir()
        def entry(name, before, after):
            source = (own / name).read_text()
            assert source.count(before) == 1, name
            target = staged / name
            target.write_text(source.replace(before, after))
            return target
        harness.append(entry("DavePackHost.swift", "@main @MainActor\nprivate struct DavePackHost", "@MainActor\nstruct DavePackHost"))
        if legacy_mode == "model":
            harness.append(entry("DaveModel.swift", "@main struct Main", "struct DaveLegacyModelJourney"))
            legacy_entry = "DaveLegacyModelJourney"
        elif legacy_mode == "workbench":
            harness += [entry("DaveWorkbench.swift", "@main\nstruct DaveWorkbenchFixture", "struct DaveWorkbenchFixture"),
                        own / "DaveNumericFixture.swift", ROOT / "tests/fixtures/PercentPathExpectations.swift"]
            legacy_entry = "DaveWorkbenchFixture"
        else:
            raise ValueError(f"Unknown legacy Dave fixture {legacy_mode}")
        dispatch = staged / "DaveFixtureMain.swift"
        dispatch.write_text("""import Foundation
@main @MainActor struct DaveFixtureMain {
    static func main() throws {
        switch ProcessInfo.processInfo.environment["MGT_DAVE_FIXTURE_MODE"] {
        case "legacy-__MODE__": try __ENTRY__.main()
        case "pack": try DavePackHost.main()
        default: preconditionFailure("Unknown Dave fixture journey")
        }
    }
}
""".replace("__MODE__", legacy_mode).replace("__ENTRY__", legacy_entry))
        harness.append(dispatch)
        build_offline_fixture(profile, games=(MODULE.name,), patched={source: patched}, output=binary,
                              harness_sources=harness)
    else:
        core = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)
        build_offline_fixture(profile, modules=[core], patched={source: patched}, output=binary,
                              harness_sources=harness + [own / "DavePackHost.swift"])


def has_legacy_frontend():
    return "frontend" in json.loads((MODULE / "module.json").read_bytes())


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
        if destination.name == "dave_the_diver.installed_source_hashes.json":
            actual = directory / destination.name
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
