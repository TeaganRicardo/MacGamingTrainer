"""Two independently compiled helpers and a Python sibling in one disposable App."""
from contextlib import redirect_stderr
import io
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import sys
import tempfile
from unittest.mock import patch

from portable_worker_fixture import launch_worker_fixture
from reference_module_project import MODULE_ID, create_project, tool
from swift_test_compiler import compile_swift_test, main_actor_entrypoint, portable_runtime_core_module
from test_delivered_archive_macos import staged_app, sign

import module_support
import package_app
import product_support
import verify_module_build
from clean_signing_metadata import clean_signing_metadata

MGT_PLATFORM = "both"
ROOT = Path(__file__).resolve().parents[1]

# Use the product compiler and generated bindings. Replace the disposable
# adapter and server with a tiny independent peer, not a copy of the Host.
PEER = r'''
import Foundation

@main struct Peer {
    static func main() throws {
        let id = WorkerConfiguration.identity
        let manifest = WorkerConfiguration.manifestURL
        let game = try JSONSerialization.jsonObject(with: Data(WorkerConfiguration.gameJSON.utf8))
        guard id.gameID == "FIXTURE", CommandLine.arguments.suffix(2) == ["--game", "FIXTURE"],
              manifest.deletingLastPathComponent().lastPathComponent == "FIXTURE" else { exit(64) }
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! [String: Any]
        precondition(raw["id"] as? String == "FIXTURE")
        while let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            precondition(request["command"] as? String == "hello")
            var reply = id.envelope(request["id"] as? String, ok: true)
            reply["result"] = ["game": game, "hostProtocolVersion": id.hostProtocolVersion, "peer": "FIXTURE"]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: reply) + Data([10]))
        }
    }
}
'''

HOST = r'''
let contents = URL(fileURLWithPath: CommandLine.arguments[1])
let descriptors = [AlphaModule.descriptor, BetaModule.descriptor]
let sessions = descriptors.map { TrainerBackendSession(bundledFor: $0, contentsURL: contents) }
var replies = [String: String]()
for (descriptor, session) in zip(descriptors, sessions) {
    try session.start(descriptor: descriptor, applyPayload: { _ in }, resetGameState: {}, log: { _ in })
    session.send("hello", operation: "hello", reply: { replies[descriptor.id] = $0.result?["peer"] as? String })
}
let deadline = Date().addingTimeInterval(6)
while replies.count < 2 && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
precondition(replies == ["alpha": "alpha", "beta": "beta"])
for session in sessions { session.stop() }
while sessions.contains(where: { $0.isStarted }) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
}
precondition(sessions.allSatisfy { !$0.isStarted })
'''


def create_peers(project):
    template = create_project(project)
    (project / "Sources/Backend").rename(project / "UnusedServer")
    (project / "Sources/Backend").mkdir()
    product = json.loads((ROOT / "app.json").read_text())
    product.update(modules=["alpha", MODULE_ID, "beta"], architectures=[platform.machine()])
    (project / "app.json").write_text(json.dumps(product))
    for version, name in enumerate(("alpha", "beta"), 2):
        module = shutil.copytree(template, project / "Modules" / name)
        path = module / "module.json"
        raw = json.loads(path.read_text())
        raw.update(id=name, displayName=name.title(), protocolVersion=version)
        raw["frontend"].update(swiftModule=name.title(), moduleType=name.title() + "Module")
        raw["app"].update(bundleIdentifier=f"org.example.{name}", displayName=name.title())
        for resource in raw["appResources"]:
            resource["destination"] = resource["destination"].replace(MODULE_ID, name)
        raw["backend"]["adapter"] = f"games.{name}.adapter:ReferenceFixtureAdapter"
        raw["commandContract"]["metadata"] = f"games.{name}.command_contract:command_metadata"
        raw["buildRequirements"].update(swiftWorker=True)
        if name == "alpha":
            raw["buildRequirements"]["entitlements"] = "backend/permissions.plist"
            # A standalone ad-hoc helper needs an unrestricted macOS entitlement.
            # Keep the signatures distinct without granting the peer any capability.
            (module / "backend/permissions.plist").write_bytes(plistlib.dumps({"com.apple.security.print": False}))
        path.write_text(json.dumps(raw))
        (module / "backend/owner.json").write_text(json.dumps(name))
        (module / "worker").rename(module / "UnusedAdapter")
        (module / "worker").mkdir()
        (module / "worker/Peer.swift").write_text(PEER.replace("FIXTURE", name))


def exercise_host(project, root, selection, contents):
    generated = root / "generated"
    tool(project, "generate_game_binding.py", ",".join(selection.ids), "--module-sources", generated)
    declarations = ["import Foundation"]
    for module in selection.modules:
        binding = (generated / module.frontend.swift_module / "GameBinding.generated.swift").read_text()
        if module.id == MODULE_ID:
            assert "swiftWorker: false" in binding
            continue
        declarations.append(f"enum {module.frontend.module_type} {{}}")
        # Compile the actual generated descriptors without SwiftUI on Linux.
        declarations.append(binding[binding.index("extension "):binding.index("/// The App")])
    source = root / "main.swift"
    source.write_text("\n".join(declarations) + main_actor_entrypoint(HOST))
    host = root / "Host"
    compile_swift_test(modules=[portable_runtime_core_module(ROOT)], harness_sources=[source],
                       output=host, swiftc=shutil.which("swiftc"), cwd=ROOT)
    home = root / "home"
    home.mkdir()
    launch_worker_fixture([str(host), str(contents)], check=True,
                          env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                          journey="native.packaged_workers", budgets={"native.packaged_workers": 15.0})


def assert_python_free_refuses_python_selections(root):
    archive = root / "refused-selection.zip"
    archive.write_bytes(b"unchanged")
    for game in (MODULE_ID, "all", f"alpha,{MODULE_ID}", f"beta,{MODULE_ID}"):
        errors = io.StringIO()
        with redirect_stderr(errors):
            assert verify_module_build.main([
                game, "--dist-dir", str(root), "--archive", str(archive), "--require-python-free",
            ]) == 2
        assert f"still requires Python for: {MODULE_ID}" in errors.getvalue()
        assert archive.read_bytes() == b"unchanged"


def test_packaged_workers():
    with tempfile.TemporaryDirectory(prefix="mgt-workers-") as temporary:
        root = Path(temporary).resolve()
        project = root / "project"
        create_peers(project)
        tool(project, "validate_game_module.py", "--all")
        compiler = shutil.which("swiftc")
        if sys.platform == "linux":
            # Only the target triple differs from the macOS build command.
            wrapper = root / "swiftc"
            wrapper.write_text(f"""#!{sys.executable}
import os, sys
args = sys.argv[1:]
i = args.index("-target")
assert args[i + 1].startswith("{platform.machine()}-apple-macosx")
del args[i:i+2]
os.execv({compiler!r}, [{compiler!r}, *args])
""")
            wrapper.chmod(0o755)
            compiler = wrapper
        with patch.object(module_support, "ROOT", project), patch.object(product_support, "ROOT", project), \
             patch.object(verify_module_build, "ROOT", project):
            assert_python_free_refuses_python_selections(root)
            for name, swift, python in (("all", ("alpha", "beta"), (MODULE_ID,)),
                                        ("beta", ("beta",), ()), (MODULE_ID, (), (MODULE_ID,))):
                selection = product_support.load_selection(name)
                assert selection.swift_ids == swift and selection.python_ids == python
                dist = root / name
                app = staged_app(project, dist, selection)
                contents = app / "Contents"
                manifest = dist / "plan.json"
                manifest.write_text(tool(project, "product_support.py", name).stdout)
                package_app.write_game_modules_marker(manifest, contents / "Resources/GAME_MODULES.json")
                command = ("package_app.py", "build-swift-workers", manifest, contents, compiler)
                tool(project, *command, "--typecheck")
                assert not (contents / "Helpers").exists()
                tool(project, *command)
                assert {p.name for p in contents.glob("Helpers/*")} == {f"{game}-worker" for game in swift}
                for game in swift:
                    backend = contents / "Resources/Modules" / game / "backend"
                    assert list(backend.iterdir()) == [backend / "owner.json"]
                    assert json.loads((backend / "owner.json").read_text()) == game
                if sys.platform == "darwin":
                    clean_signing_metadata(app, dist)
                    tool(project, "package_app.py", "sign-swift-workers", manifest, contents)
                    sign(app)
                    archive = root / f"{name}.zip"
                    verify_module_build.write_archive(app, archive)
                    verify_module_build.verify_archive(name, archive, probe_local_workers=True)
                    with patch.object(verify_module_build, "WorkerSession",
                                      wraps=verify_module_build.WorkerSession) as sessions:
                        assert verify_module_build.main([
                            name, "--dist-dir", str(dist), "--archive", str(archive), "--probe-local-swift-workers",
                            *([] if python else ["--require-python-free"]),
                        ]) == 0
                    started = [call.args[0][0].name for call in sessions.call_args_list]
                    assert started == [f"{game}-worker" for game in swift], started

                    if not python:
                        nested = contents / "Resources/en.lproj/nested"
                        nested.mkdir(parents=True, exist_ok=True)
                        (nested / "package_test.py").write_text("# harmless nested Python source\n")
                        sign(app)
                        verify_module_build.write_archive(app, archive)
                        # The exact re-extracted ZIP is still signed and otherwise valid.
                        verify_module_build.verify_archive(name, archive)
                        try:
                            verify_module_build.verify_archive(name, archive, require_python_free=True)
                        except ValueError as error:
                            assert "en.lproj/nested/package_test.py" in str(error), error
                        else:
                            raise AssertionError("signed ZIP with nested Python source passed strict verification")
                else:
                    verify_module_build._probe_local_workers(app, selection)
                if name == "all":
                    assert product_support.load_selection(name, swift_worker="beta") == selection
                    exercise_host(project, root, selection, contents)
                    alpha = contents / "Helpers/alpha-worker"
                    beta = contents / "Helpers/beta-worker"
                    beta.unlink()
                    shutil.copy2(alpha, beta)
                    try:
                        if sys.platform == "darwin":
                            verify_module_build.verify_module_build(name, dist)
                        else:
                            verify_module_build._probe_local_workers(app, selection)
                    except ValueError as error:
                        assert "beta" in str(error), error
                    else:
                        raise AssertionError("wrong worker accepted under a sibling's path")

                    if sys.platform == "darwin":
                        # A stale binary packaged under the expected signing identity
                        # passes static checks but cannot answer for its sibling.
                        tool(project, "package_app.py", "sign-swift-workers", manifest, contents)
                        sign(app)
                        verify_module_build.write_archive(app, archive)
                        verify_module_build.verify_archive(name, archive)
                        try:
                            verify_module_build.verify_archive(name, archive, probe_local_swift_workers=True)
                        except ValueError as error:
                            assert "beta (Swift, local slice): extracted worker failed" in str(error), error
                        else:
                            raise AssertionError("a signed helper for the wrong module passed hello")

                    # Neither following diagnostic build may even typecheck this sibling.
                    (project / "Modules/alpha/worker/Peer.swift").write_text('#error("unselected")')


if __name__ == "__main__":
    test_packaged_workers()
    print("packaged_swift_workers_ok")
