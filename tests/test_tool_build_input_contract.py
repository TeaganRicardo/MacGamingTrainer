"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
import os
from pathlib import Path
import shutil
import sys
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch

from build_support_fixture import compile_build_tool
from dev.app_batch_products import check_app_batch
from reference_module_project import MODULE_ID, create_swift_project, tool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from command_metadata import parse_command_contract
from module_inventory import discover_module_ids
from package_app import app_build_identity, prepare_swift_inputs
from verify_module_build import _verify_linked_host_modules



def test_app_publication_transaction():
    # Compile the actual filesystem transaction, not a separate Python model.
    with TemporaryDirectory(prefix="mgt-app-publication-") as temporary:
        executable = Path(temporary) / "app-publication"
        subprocess.run(
            ["swiftc", "-swift-version", "6", "-strict-concurrency=targeted", "-warnings-as-errors",
             ROOT / "Tools/BuildSupport/AppPublication.swift", ROOT / "tests/BuildSupport/AppPublicationChecks.swift",
             "-o", executable],
            check=True, timeout=60,
        )
        subprocess.run([executable], check=True, timeout=30)


def test_core_only_verifier_selectors():
    # The canonical archive identity must resolve the explicit empty selection
    # without game discovery, just as the original :core selector does.
    import contextlib
    import io
    from verify_module_build import main

    with TemporaryDirectory(prefix="mgt-empty-verifier-") as temporary:
        diagnostics = []
        for selector in ("core-only", ":core"):
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                assert main([selector, "--dist-dir", temporary]) == 2
            diagnostics.append(stderr.getvalue())
        assert diagnostics[0] == diagnostics[1], diagnostics
        assert "Expected built app is missing or not a real app directory" in diagnostics[0], diagnostics


def test_core_link_inputs():
    # The compiler's manifest is authoritative, even if an old product survived.
    import swift_build
    with TemporaryDirectory(prefix="mgt-core-link-") as temporary:
        checkout = Path(temporary)
        scratch = checkout / ".build"
        debug = scratch / "debug"
        debug.mkdir(parents=True)
        (debug / "old.swift.o").touch()
        obj = debug / "Current.swift.o"
        target = dict(moduleName="TrainerCore", otherArguments=["-package-name", "test_checkout"],
                      importPath=str(debug / "Modules"), objects=[str(obj)])
        (debug / "description.json").write_text(json.dumps({"swiftCommands": {"current": target}}))
        with patch.object(swift_build, "SCRATCH", scratch), patch.object(sys, "platform", "darwin"), \
             patch.object(subprocess, "run") as build, patch.dict(os.environ, {"MGT_SWIFT_TEST_SESSION": ""}):
            try:
                swift_build.core_inputs()
            except RuntimeError as error:
                assert "Incomplete TrainerCore" in str(error)
            else:
                raise AssertionError("Accepted an incomplete product")
            obj.touch()
            flags, objects = swift_build.core_inputs()
            assert flags == ["-package-name", "test_checkout", "-I", str(debug / "Modules")]
            assert objects == [str(obj)]
            build.side_effect = subprocess.CalledProcessError(1, ["swift", "build"])
            try:
                swift_build.core_inputs()
            except subprocess.CalledProcessError:
                pass
            else:
                raise AssertionError("Reused stale objects after a failed build")

        lane = scratch / "lane"
        lane.mkdir()
        (checkout / "Package.swift").write_text("test manifest")
        source = checkout / "Sources/Core/Current.swift"
        source.parent.mkdir(parents=True)
        source.write_text("let n = 1")
        dependency = checkout / "tests/SwiftPM/Original.swift"
        dependency.parent.mkdir(parents=True)
        dependency.touch()
        product = debug / "MacGamingTrainerPackageTests"
        module = debug / "TrainerCore.swiftmodule"
        target.update(sources=[str(source)], moduleOutputPath=str(module))
        tests = dict(moduleName="ReferenceTests", sources=[str(dependency)])
        plan = {"swiftCommands": {"current": target, "ReferenceTests": tests}, "builtTestProducts": [{"binaryPath": str(product)}],
                "targetDependencyMap": {"MacGamingTrainerPackageTests": ["TrainerCore", "ReferenceTests"], "TrainerCore": []}}

        def prepare(*args, **kwargs):
            product.touch()
            module.touch()
            (debug / "description.json").write_text(json.dumps(plan))

        with patch.object(swift_build, "SCRATCH", scratch), patch.object(swift_build, "ROOT", checkout), \
             patch.object(sys, "platform", "darwin"), patch.object(subprocess, "run", side_effect=prepare) as build, \
             patch.dict(os.environ, {"MGT_SWIFT_TEST_SESSION": str(lane), "MGT_MACOS_TEST_SCOPE": "core"}):
            swift_build.prepare_core(tests=True)
            # SwiftPM can replace the live plan while running --skip-build.
            (debug / "description.json").write_text("{")
            assert swift_build.core_inputs() == (flags, objects)
            assert build.call_count == 1
            source.touch()
            assert swift_build.core_inputs() == (flags, objects)
            assert build.call_count == 1
            for count, changed in enumerate([source, obj, module, product], 2):
                before = changed.stat()
                replacement = changed.with_suffix(".replacement")
                replacement.write_bytes(changed.read_bytes().replace(b"1", b"2"))
                os.utime(replacement, ns=(before.st_atime_ns, before.st_mtime_ns))
                replacement.replace(changed)
                assert swift_build.core_inputs() == (flags, objects)
                assert build.call_count == count, changed
            for count, directory in enumerate([source.parent, dependency.parent], 6):
                (directory / "Added.swift").touch()
                assert swift_build.core_inputs() == (flags, objects)
                assert build.call_count == count, directory
            with patch.dict(os.environ, {"SDKROOT": str(checkout / "other.sdk")}):
                assert swift_build.core_inputs() == (flags, objects)
                assert build.call_count == 8
            assert swift_build.core_inputs() == (flags, objects)
            assert build.call_count == 9
            marker = lane / "MacGamingTrainerPackageTests.json"
            damaged = json.loads(marker.read_bytes())
            damaged["target"]["objects"] = [str(debug / "old.swift.o")]
            missing = dict(damaged, generation=None)
            module.unlink()
            for payload in (json.dumps(missing), json.dumps(damaged), "{", "{}", "[]"):
                marker.write_text(payload)
                before_calls = build.call_count
                assert swift_build.core_inputs() == (flags, objects)
                assert build.call_count == before_calls + 1

            def edit_after_compile(*args, **kwargs):
                prepare()
                source.write_text("let n = 3")
                # Model an edit after the build start even on coarse filesystem clocks.
                os.utime(source, times=(source.stat().st_mtime + 60,) * 2)

            marker.unlink()
            build.side_effect = edit_after_compile
            swift_build.core_inputs()
            assert not marker.exists(), "Published a generation newer than its objects"
            source.touch()
            build.side_effect = prepare
            before_calls = build.call_count
            assert swift_build.core_inputs() == (flags, objects)
            assert swift_build.core_inputs() == (flags, objects)
            assert build.call_count == before_calls + 1
            with patch.dict(os.environ, {"MGT_MACOS_TEST_SCOPE": "other"}):
                swift_build.core_inputs()
                assert build.call_args.args[0][-2:] == ["--target", "TrainerCore"]


def test_pack_fixture_link_inputs():
    import swift_build
    with TemporaryDirectory(prefix="mgt-pack-link-") as temporary:
        root = Path(temporary).resolve()
        job, private = root / "mounted", root / "standalone"
        job.mkdir()
        private.mkdir()
        (root / "Package.swift").touch()
        swiftc = root / "swiftc"
        swiftc.touch()
        session = root / "Sources/Core/Runtime/TrainerBackendSession.swift"
        extension = root / "tests/fixtures/swift/pack_parity/FixturePackSession.swift"
        for source in (session, extension):
            source.parent.mkdir(parents=True)
            source.write_text(source.stem)
        archive = job / "libTrainerCore.a"
        module = job / "TrainerCore.swiftmodule"
        marker = job / "session.generation"

        def compile_fixture(args):
            folder = Path(args[-1]).parent
            source = (folder / session.name) if "-DDEVELOPMENT" not in args else session
            assert str(source) in args
            if source != session:
                assert source.read_bytes() == session.read_bytes() + b"\n" + extension.read_bytes()
            Path(args[args.index("-emit-module-path") + 1]).write_bytes(b"module")
            Path(args[-1]).write_bytes(b"archive")

        def link(*opts, expected=job, development=False):
            flags, objects = swift_build.instrument_core(private, [str(swiftc), *opts],
                                                        ["-DDEVELOPMENT"] if development else [],
                                                        fixture_session=not development)
            assert flags[-1] == str(expected)
            assert objects == [str(expected / archive.name)]

        with patch.object(swift_build, "ROOT", root), patch.object(sys, "platform", "darwin"), \
             patch.object(swift_build, "compile_swift", side_effect=compile_fixture) as build, \
             patch.dict(os.environ, {"MGT_PACK_FIXTURE_CORE": str(job), "MGT_SWIFT_TEST_JOB_TOOLCHAIN": "v1"}):
            link()
            link()
            assert build.call_count == 1
            # Files in a synced checkout may get a metadata update after
            # linking. A real byte change still invalidates even with the
            # original size, inode and modification time.
            for output in (archive, module):
                before = build.call_count
                info = output.stat()
                output.chmod(info.st_mode ^ 0o100)
                output.chmod(info.st_mode)
                link()
                assert build.call_count == before, output
                output.write_bytes(b"?" * info.st_size)
                os.utime(output, ns=(info.st_atime_ns, info.st_mtime_ns))
                link()
                assert build.call_count == before + 1, output
            for changed in (extension, session, swiftc, archive, module, marker):
                before = build.call_count
                changed.write_bytes(b"changed")
                link()
                link()
                assert build.call_count == before + 1, changed
            for changed in (archive, module):
                before = build.call_count
                changed.unlink()
                link()
                assert build.call_count == before + 1
            before = build.call_count
            os.environ["MGT_SWIFT_TEST_JOB_TOOLCHAIN"] = "v2"
            link()
            link("-O")
            link("-O")
            assert build.call_count == before + 2

            # A failed or changing input cannot certify an older archive.
            build.side_effect = subprocess.CalledProcessError(1, ["swiftc"])
            try:
                link()
            except subprocess.CalledProcessError:
                pass
            else:
                raise AssertionError("Reused objects for a different compiler command")
            assert not marker.exists()

            def edited_during_build(args):
                compile_fixture(args)
                os.utime(session, times=(session.stat().st_mtime + 60,) * 2)

            build.side_effect = edited_during_build
            link()
            assert not marker.exists()
            session.touch()
            build.side_effect = compile_fixture
            # A folder name ending in .swift is not a source file.
            (session.parent / "Archive.swift").mkdir()
            before = build.call_count
            link()
            link(development=True, expected=private)
            with patch.dict(os.environ, {"MGT_PACK_FIXTURE_CORE": ""}):
                link(expected=private)
                link(expected=private)
            link()
            assert build.call_count == before + 4


def test_linked_host_modules():
    def check_output(command, *, text, input=None):
        if command[1] == "nm":
            assert command == ["xcrun", "nm", "-arch", command[3], "-gUj", "Host"]
            return command[3]
        assert command == ["xcrun", "swift-demangle", "--compact"] and text
        names = ["ExampleA", "ExampleB"] if input == "x86_64" else ["ExampleA"]
        return "\n".join(f"nominal type descriptor for {name}.{name}GameModuleBinding" for name in names)

    with patch("verify_module_build.subprocess.check_output", side_effect=check_output):
        _verify_linked_host_modules(Path("Host"), ["arm64"], {"ExampleA"})
        _verify_linked_host_modules(Path("Host"), ["x86_64"], {"ExampleA", "ExampleB"})
        for arch, expected in (("x86_64", {"ExampleA"}), ("arm64", {"ExampleA", "ExampleB"})):
            try:
                _verify_linked_host_modules(Path("Host"), [arch], expected)
            except ValueError as error:
                assert f"Host module selection mismatch ({arch})" in str(error)
            else:
                raise AssertionError(f"Accepted an incorrect linked Host selection for {arch}")


def test_static_development_package():
    # The static SwiftPM graph keeps the App Core-only and builds each
    # standalone Worker independently, including the reference Worker.
    plan = json.loads(subprocess.check_output(
        ["swift", "package", "--package-path", ROOT, "dump-package"], text=True,
    ))
    config = json.loads((ROOT / "app.json").read_text())
    assert config["modules"] == []
    targets = {target["name"]: target for target in plan["targets"]}
    products = {product["name"]: product for product in plan["products"]}
    worker_ids = discover_module_ids(ROOT)
    assert {name for name in products if name.endswith("-worker")} == {
        "reference_fixture-worker", *(game + "-worker" for game in worker_ids),
    }
    worker_targets = []
    for game in worker_ids:
        target, = products[game + "-worker"]["targets"]
        assert targets[target]["path"] == f"Modules/{game}/worker"
        worker_targets.append(target)
    assert plan["platforms"][0]["version"] == config["minimumMacOS"]

    def dependencies(name):
        # SwiftPM encodes string dependencies as byName and explicit ones as target.
        return {edge[0] for dependency in targets[name]["dependencies"]
                for kind, edge in dependency.items() if kind in {"byName", "target"}}

    assert dependencies("TrainerApp") == {"TrainerCore"}
    assert not targets["TrainerApp"].get("pluginUsages")
    for name in ("TrainerCore", "TrainerBackendCore", "MGTMailboxClient"):
        assert not dependencies(name), (name, dependencies(name))
    for worker in ["ReferenceFixtureWorker", *worker_targets]:
        linked = dependencies(worker)
        assert {"TrainerBackendCore"} <= linked <= {"TrainerBackendCore", "MGTMailboxClient"}, (worker, linked)
    for name in ["TrainerCore", "TrainerApp", "TrainerBackendCore", "ReferenceFixtureWorker", *worker_targets]:
        flags = {flag for setting in targets[name]["settings"] if setting["tool"] == "swift"
                 for flag in setting["kind"].get("unsafeFlags", {}).get("_0", [])}
        assert {"-strict-concurrency=targeted", "-warnings-as-errors"} <= flags, name
    # Host selection, Core-only, standalone/exported modules, source-index
    # ownership, and rejected inputs are exercised through the shipping CLI below.


def test_product_typecheck_entry(native: Path, work: Path, empty_checkout: Path):
    """Run the actual build.sh option, selection and compiler dispatch without a macOS SDK."""
    tools = work / "typecheck-tools"
    tools.mkdir()
    for name in ("codesign", "plutil"):
        (tools / name).symlink_to("/bin/false")
    for name, body in {
        "xcrun": 'if [ "$1" = --sdk ]; then echo /test/MacOS.sdk; '
                 'elif [ "$2" = swiftc ]; then echo "$FIXTURE_TOOLS/swiftc"; '
                 'elif [ "$2" = actool ]; then exit 1; else echo /bin/false; fi',
        "sysctl": "echo 2",
        "swiftc": 'echo "$@" >>"$FIXTURE_TOOLS/invocations"; '
                  'if [ "$#" -eq 4 ] && [ "$1" = -typecheck ] && [ "$4" = - ]; then '
                  'source=$(cat); case "$source" in *"@State"*) ;; *) exit 9;; esac; '
                  '[ -z "${FIXTURE_SWIFTUI_FAIL:-}" ]; fi',
    }.items():
        script = tools / name
        script.write_text("#!/bin/sh\n" + body + "\n")
        script.chmod(0o755)
    output = work / "not-published"
    env = dict(os.environ, MGT_BUILD_TOOL=str(native), MGT_BUILD_OUTPUT_DIR=str(output),
               PATH=str(tools) + os.pathsep + os.environ["PATH"], FIXTURE_TOOLS=str(tools))
    for checkout, args, selected in [(ROOT, ["--core-only"], ":core"),
                                     (empty_checkout, ["--all"], "all"),
                                     (empty_checkout, [], "all")]:
        run = subprocess.run(["bash", checkout / "build.sh", "--typecheck", *args], env=env,
                             capture_output=True, text=True, check=True)
        assert f"MGT_BUILD_TIMING mode=typecheck selection={selected} phase=swift-typecheck" in run.stdout
        calls = (tools / "invocations").read_text().splitlines()
        assert len(calls) == 3 and calls[0] == "-typecheck -sdk /test/MacOS.sdk -"
        assert "-emit-module" in calls[1] and "-module-name TrainerCore" in calls[1]
        assert "-typecheck" in calls[2] and "-module-name TrainerApp" in calls[2]
        for command in calls[1:]:
            flags = command.split()
            assert flags.count("-whole-module-optimization") == 1, command
            assert not {"-O", "-o", "-emit-library", "-emit-object"}.intersection(flags)
            assert not any("skip" in flag for flag in flags if flag.startswith("-"))
        assert not output.exists()
        (tools / "invocations").unlink()
    failed = subprocess.run(["bash", ROOT / "build.sh", "--typecheck", "--core-only"],
                            env={**env, "FIXTURE_SWIFTUI_FAIL": "1"}, capture_output=True)
    assert failed.returncode == 2 and b"cannot typecheck SwiftUI @State" in failed.stderr, failed
    assert (tools / "invocations").read_text().splitlines() == ["-typecheck -sdk /test/MacOS.sdk -"]
    (tools / "invocations").unlink()
    failed = subprocess.run(["bash", ROOT / "build.sh", "--core-only"], env=env, capture_output=True)
    assert failed.returncode == 2 and b"requires actool" in failed.stderr, failed
    assert not (tools / "invocations").exists() and not output.exists()
    ids = discover_module_ids(ROOT)
    for retired in (("--swiftpm",), ("--direct",), ("--swift-worker", ids[0]), *((id,) for id in ids)):
        rejected = subprocess.run(["bash", ROOT / "build.sh", *retired], env=env, capture_output=True)
        assert rejected.returncode == 2 and b"Usage: ./build.sh" in rejected.stderr, rejected
        assert not (tools / "invocations").exists() and not output.exists()


def test_build_identity_checkout_states():
    selection = {"id": MODULE_ID, "moduleIDs": [MODULE_ID]}
    with TemporaryDirectory(prefix="mgt-build-identity-") as temporary:
        base = Path(temporary).resolve()
        unknown = app_build_identity(base, selection)
        assert unknown["sourceRevision"] == unknown["sourceState"] == unknown["origin"] == "unknown"
        source = base / "source"
        source.mkdir()
        index_project(source)
        nested = source / "not-the-checkout-root"
        nested.mkdir()
        assert app_build_identity(nested, selection)["sourceRevision"] == "unknown"
        tracked = source / "tracked"
        tracked.write_text("one")
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        subprocess.run(["git", "-C", str(source), "-c", "user.name=fixture",
                        "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "-qm", "fixture"], check=True)
        clean = app_build_identity(source, selection)
        assert clean["sourceState"] == "clean" and len(clean["sourceRevision"]) in [40, 64]
        assert app_build_identity(source, selection) == clean
        tracked.write_text("two")
        dirty = app_build_identity(source, selection)
        assert dirty["sourceState"] == "dirty" and dirty["sourceRevision"] == clean["sourceRevision"]
        assert set(dirty) == {"sourceRevision", "sourceState", "origin", "productSelection", "moduleIDs"}
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        assert app_build_identity(source, selection)["sourceState"] == "dirty"
        subprocess.run(["git", "-C", str(source), "restore", "--source=HEAD", "--staged", "--worktree", "tracked"],
                       check=True)
        (source / "new-source").write_text("untracked")
        assert app_build_identity(source, selection)["sourceState"] == "dirty"


def index_project(checkout):
    subprocess.run(["git", "init", "-q", str(checkout)], check=True)
    subprocess.run(["git", "-C", str(checkout), "add", "-A"], check=True)


def declare_data(module, *names):
    path = module / "module.json"
    raw = json.loads(path.read_bytes())
    raw["appResources"].extend({"source": name, "destination": name} for name in names)
    path.write_text(json.dumps(raw))
    return raw


def test_indexed_file_replaced_by_directory():
    with TemporaryDirectory(prefix="mgt-input-file-type-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        name = "data/nested/fixture.json"
        declare_data(module, name)
        paths = (module / name, checkout / "Resources/Extra/nested/fixture.json")
        for path in paths:
            path.parent.mkdir(parents=True)
            path.write_text('{"fixture": true}\n', encoding="utf-8")

        index_project(checkout)
        paths[0].unlink()
        paths[0].mkdir()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and name in invalid.stderr, invalid.stderr

        paths[0].rmdir()
        paths[0].write_text('{"fixture": true}\n', encoding="utf-8")
        paths[1].unlink()
        paths[1].mkdir()
        invalid = tool(checkout, "package_app.py", "stage-source-tree", checkout,
                       checkout / "Resources/Extra", base / "export", check=False)
        assert invalid.returncode == 1 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.json" in invalid.stderr, invalid.stderr


def test_declared_lua_is_in_packaging_inventory():
    with TemporaryDirectory(prefix="mgt-input-declared-lua-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        manifest = module / "module.json"
        script = module / "scripts/fixture.lua"
        raw = declare_data(module, "scripts/fixture.lua")
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        index_project(checkout)
        script.parent.mkdir()
        script.write_text("-- inert fixture\n", encoding="utf-8")
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr
        assert "scripts/fixture.lua" in invalid.stderr
        subprocess.run(["git", "-C", str(checkout), "add", str(script)], check=True)
        tool(checkout, "validate_game_module.py", MODULE_ID)

        raw["buildRequirements"]["luaScripts"] = ["other.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "appResources destination" in invalid.stderr, invalid.stderr

        excluded = module / "__pycache__/fixture.lua"
        excluded.parent.mkdir()
        excluded.write_text("-- excluded fixture\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(checkout), "add", "-f", str(excluded)], check=True)
        raw["appResources"][-1]["source"] = "__pycache__/fixture.lua"
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr


def test_swift_build_data_does_not_require_a_python_package():
    with TemporaryDirectory(prefix="mgt-input-swift-data-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        payload = module / "data/fixture.json"
        payload.parent.mkdir()
        payload.write_bytes(b'{"fixture": true}\n')
        lua = module / "runtime/resident.lua"
        lua.parent.mkdir()
        lua.write_bytes(b"-- inert fixture\n")
        raw = declare_data(module, "data/fixture.json", "runtime/resident.lua")
        raw["buildRequirements"]["luaScripts"] = ["runtime/resident.lua"]
        manifest = module / "module.json"
        manifest.write_text(json.dumps(raw))
        index_project(checkout)

        for key, value, reason in (("lldbPython", True, "lldbPython is no longer supported"),
                                   ("swiftWorker", False, "swiftWorker must be true")):
            changed = {**raw, "buildRequirements": {**raw["buildRequirements"], key: value}}
            manifest.write_text(json.dumps(changed))
            rejected = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr
        for change, reason in (({"backend": {"sourceDirectory": "backend", "adapter": "games.fake:Adapter"}}, "backend is retired"),
                               ({"saveManagement": {**raw["saveManagement"], "provider": None}}, "saveManagement.provider")):
            manifest.write_text(json.dumps({**raw, **change}))
            rejected = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr

        manifest.write_text(json.dumps(raw))
        tool(checkout, "validate_game_module.py", MODULE_ID)
        payload.unlink()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and payload.name in invalid.stderr, invalid.stderr


def test_command_codegen_without_legacy_backend() -> None:
    """Run the generator with no Backend and no module adapter Python packages."""
    with TemporaryDirectory(prefix="mgt-cmd-json-") as tmp:
        bare = Path(tmp)
        tools = bare / "Tools"
        tools.mkdir()
        for name in ("generate_module_commands.py", "module_inventory.py", "command_metadata.py", "numeric_control.py"):
            shutil.copyfile(ROOT / "Tools" / name, tools / name)
        modules = bare / "Modules"
        sources = [*sorted((ROOT / "Modules").glob("*/module.json")),
                   ROOT / "ContractFixtures/reference_module/module.json", ROOT / "ContractFixtures/reference_pack/module.json"]
        checked_in = {}
        pure = {}
        for manifest in sources:
            raw = json.loads(manifest.read_text())
            module = modules / raw["id"]
            module.mkdir(parents=True)
            contract = parse_command_contract(raw)
            assert contract is not None
            if "frontend" in raw:
                frontend = Path(raw["frontend"]["sourceDirectory"])
                filename = contract.enum_name + ".generated.swift"
                target = module / frontend / "Generated" / filename
                target.parent.mkdir(parents=True)
                checked_in[target] = (manifest.parent / frontend / "Generated" / filename).read_bytes()
            else:
                pure[raw["id"]] = contract.enum_name
            shutil.copyfile(manifest, module / "module.json")
            shutil.copyfile(manifest.with_name("commands.json"), module / "commands.json")
            locale_files = {f'{raw["id"]}.{language}.json' for language in ("zh-CN", "en")}
            for asset in raw.get("appResources", ()):
                if asset["destination"] in locale_files:
                    locale = Path(asset["source"])
                    (module / locale).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(manifest.parent / locale, module / locale)
        assert not (bare / "Backend").exists() and not list(modules.rglob("*.py"))

        def generate(*args):
            return subprocess.run([sys.executable, "-I", "-B", tools / "generate_module_commands.py", *args],
                                  cwd=bare, capture_output=True, text=True)

        result = generate("--all")
        assert result.returncode == 0, result.stderr
        assert {path: path.read_bytes() for path in checked_in} == checked_in
        assert generate("--check").returncode == 0
        for game, command in pure.items():
            # The Worker contract is generated by the native tool in the real
            # compile. A pure source checkout does not have an idle frontend
            # enum to recreate merely because the portable oracle runs.
            assert not list((modules / game).rglob("*.swift"))
            target = bare / (game + "-binding.swift")
            generated = generate(game, str(target))
            assert generated.returncode == 0, generated.stderr
            body = target.read_text()
            assert f"enum {command}" in body and "import TrainerCore" not in body

        # Reject obsolete executable metadata in every module, including shipping ones.
        other = next(path for path in modules.glob("*/module.json") if path.parent.name != MODULE_ID)
        original = other.read_bytes()
        raw = json.loads(original)
        raw["commandContract"]["metadata"] = f"games.{other.parent.name}.contract:commands"
        other.write_text(json.dumps(raw), encoding="utf-8")
        rejected = generate("--check")
        assert rejected.returncode == 2 and "metadata must be commands.json" in rejected.stderr, rejected
        other.write_bytes(original)

        metadata = modules / MODULE_ID / "commands.json"
        command_manifest = metadata.with_name("module.json")
        original_rows = metadata.read_bytes()
        original_manifest = command_manifest.read_bytes()
        for timeout in (1e-12, 86_400.1, 1e30):
            rows = json.loads(original_rows)
            rows[0]["timeoutSeconds"] = timeout
            metadata.write_text(json.dumps(rows))
            invalid = generate("--check")
            assert invalid.returncode == 2 and "invalid timeoutSeconds" in invalid.stderr, invalid
        metadata.write_bytes(original_rows)
        for timeout in (1e-12, 86_400.1, 1e30):
            raw = json.loads(original_manifest)
            raw["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(raw))
            invalid = generate("--check")
            assert invalid.returncode == 2 and "defaultTimeoutSeconds" in invalid.stderr, invalid
        command_manifest.write_bytes(original_manifest)
        rows = json.loads(original_rows)
        rows[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False, supportsOfflineIntent=True)
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require target ownership" in invalid.stderr, invalid
        rows = json.loads(original_rows)
        rows[0]["supportsOfflineIntent"] = True  # status is not trusted-target-only.
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require a trusted target" in invalid.stderr, invalid
        metadata.unlink()
        missing = generate("--all")
        assert missing.returncode == 2 and "commands.json" in missing.stderr, missing


def test_native_direct_inputs_and_worker_routes():
    """Exercise the production portable planning and direct Worker handlers.

    Retain the independent Python planning/command renderer as the oracle. This
    needs one small native compiler bootstrap, not a macOS application build.
    """
    with TemporaryDirectory(prefix="mgt-native-direct-") as temporary:
        work = Path(temporary).resolve()
        native = compile_build_tool(work / "native-direct", timeout=180)
        # Catch interpreter routing through PATH on Linux. The opt-in macOS
        # acceptance script additionally denies absolute interpreter execution.
        deny = work / "deny-python"
        deny.mkdir()
        for name in ("python", "python3", f"python{sys.version_info.major}.{sys.version_info.minor}"):
            tool_path = deny / name
            tool_path.write_text('#!/bin/sh\nprintf denied > "$PYTHON_DENIAL_RECEIPT"\nexit 97\n')
            tool_path.chmod(0o755)
        denial = work / "python-denied"
        native_env = dict(os.environ, PATH=str(deny) + os.pathsep + os.environ["PATH"],
                          PYTHON_DENIAL_RECEIPT=str(denial))
        control = subprocess.run(["python3", "-c", "print('unexpected')"], env=native_env, capture_output=True)
        assert control.returncode == 97 and denial.read_text() == "denied"
        denial.unlink()

        def call(root, *args, success=True, extra_env=None, unset_env=()):
            env = {**native_env, "MGT_BUILD_ROOT": str(root), **(extra_env or {})}
            for name in unset_env:
                env.pop(name, None)
            result = subprocess.run([native, *args], cwd=root, capture_output=True, text=True,
                                    env=env, timeout=120)
            assert not denial.exists(), "native entry point attempted to execute Python"
            assert (result.returncode == 0) == success, result.stderr + result.stdout
            return result.stdout

        check_app_batch(native, ROOT)

        def oracle(root, tool_name, *args):
            return subprocess.check_output([sys.executable, "-B", root / "Tools" / tool_name, *args],
                                           cwd=root, text=True, timeout=90)

        def plan(root, selection, path, *options):
            actual = call(root, "product-selection", selection, *options)
            expected = oracle(root, "product_support.py", selection, *options)
            actual_json, expected_json = json.loads(actual), json.loads(expected)
            assert actual_json == expected_json, (selection, actual_json, expected_json)
            path.write_text(actual)
            return actual_json

        exported = work / "module-only export"
        reference = create_swift_project(exported)
        assert not (exported / "Package.swift").exists() and not (exported / "app.json").exists()
        config = json.loads((ROOT / "app.json").read_text())
        exported_config = exported / "app.json"
        exported_config.write_text(json.dumps({**config, "modules": []}))
        try:
            empty_plan = work / "empty-product.json"
            empty = plan(exported, "all", empty_plan)
            explicit = plan(exported, ":core", work / "explicit-core.json")
            assert empty == explicit and empty["id"] == "core-only"
            assert empty["moduleIDs"] == empty["swiftWorkerIDs"] == empty["appResources"] == []
            assert [module["role"] for module in empty["frontend"]["swift"]["modules"]] == ["core", "app"]
            assert json.loads(call(exported, "product-selection", "--all")) == json.loads(
                oracle(exported, "product_support.py", "--", "--all")) == empty
            test_product_typecheck_entry(native, work, exported)

            bad_dist = work / "invalid-app"
            bad_dist.mkdir()
            (bad_dist / (empty["app"]["displayName"] + ".app")).write_text("not an App directory")
            def verify_empty(selector, *args):
                return subprocess.run([native, "verify-module-build", selector,
                                       "--dist-dir", bad_dist, *args], cwd=exported,
                                      env={**native_env, "MGT_BUILD_ROOT": str(exported)},
                                      capture_output=True, text=True, timeout=30)

            equivalent = [verify_empty(selector) for selector in ("all", ":core", "core-only")]
            assert all(result.returncode == 2 for result in equivalent)
            assert len({result.stderr for result in equivalent}) == 1, [r.stderr for r in equivalent]
            assert "Expected directory" in equivalent[0].stderr, equivalent[0].stderr
            assert verify_empty("all", "--manifest", empty_plan).stderr == equivalent[0].stderr
            call(exported, "product-selection", "all", "--swift-worker", MODULE_ID, success=False)
            for bad in [None, [MODULE_ID], [MODULE_ID, MODULE_ID], [""]]:
                exported_config.write_text(json.dumps({**config, "modules": bad}))
                call(exported, "product-selection", "all", success=False)
                assert tool(exported, "product_support.py", "all", check=False).returncode != 0
        finally:
            exported_config.unlink()

        case = work / "core-inputs"
        case.mkdir()
        manifest = case / "plan.json"
        selected = plan(ROOT, ":core", manifest)
        assert selected["moduleIDs"] == selected["swiftWorkerIDs"] == [] and "pythonModuleIDs" not in selected
        # Real Core staging must reject retired runtime metadata and a nonmatching
        # Worker inventory before it writes output or tries invoking Python.
        rejected_plan = work / "invalid-core-worker-plan.json"
        rejected_resources = work / "Rejected.app/Contents/Resources"
        for invalid in ({"swiftWorkerIDs": [MODULE_ID]}, {"pythonModuleIDs": []}, {"pythonModuleIDs": [MODULE_ID]}):
            rejected_plan.write_text(json.dumps({**selected, **invalid}))
            refused = subprocess.run(
                [native, "stage-runtime", rejected_plan, ROOT, rejected_resources],
                cwd=ROOT, env={**native_env, "MGT_BUILD_ROOT": str(ROOT)},
                capture_output=True, text=True, timeout=120,
            )
            assert refused.returncode == 2 and "requires a Swift worker" in refused.stderr, refused
            assert not denial.exists() and not rejected_resources.exists()
        old_lists, source_lists = case / "expected-lists", case / "source-lists"
        expected = oracle(ROOT, "package_app.py", "prepare-swift-inputs", manifest, ROOT, old_lists)
        actual = call(ROOT, "prepare-swift-inputs", manifest, ROOT, source_lists)
        assert actual == expected
        assert set(source_lists.iterdir()) == {source_lists / "TrainerApp.txt", source_lists / "TrainerCore.txt"}
        # Foundation can spell the macOS temporary directory as /var or
        # /tmp while pathlib spells it /private/var or /private/tmp.
        def inputs(path):
            return [Path(line).resolve(strict=True) for line in path.read_text().splitlines()]

        for path in source_lists.iterdir():
            assert inputs(path) == inputs(old_lists / path.name)
        assert inputs(source_lists / "TrainerApp.txt") == [
            (ROOT / "Sources/App.swift").resolve(strict=True),
            (ROOT / "Sources/ProductMigrations.swift").resolve(strict=True),
        ]
        # A stale plan must fail before writing lists, even if it calls a
        # bundled module TrainerCore or hides it behind an App dependency.
        layout = selected["frontend"]["swift"]["modules"]
        invalid_modules = [
            [layout[0], {"role": "game", "name": "Unselected"}, layout[1]],
            [{**layout[0], "sources": ["Sources/Backend"]}, layout[1]],
            [layout[0], {**layout[1], "dependencies": ["TrainerCore", "Unselected"]}],
            [layout[1], layout[0]],
            [layout[0], {**layout[1], "gameID": MODULE_ID}],
        ]
        front = selected["frontend"]
        swift = front["swift"]
        invalid_frontends = [{"swift": {**swift, "modules": items}} for items in invalid_modules]
        invalid_frontends += [{"swift": {**swift, "packageName": "Legacy"}}, {"architectures": []},
                              {"architectures": ["arm64", "arm64"]}, {"minimumMacOS": "invalid"}]
        invalid_requirements = [{"debuggerEntitlement": True}, {"processTimeWarp": True},
                                {"processTimeWarp": 0}, {"entitlements": ["unexpected"]}]
        changes = [{"moduleIDs": [MODULE_ID]}, {"swiftWorkerIDs": [MODULE_ID]},
                   {"pythonModuleIDs": []}, {"appResources": ["unexpected"]}]
        changes.extend({"frontend": {**front, **change}} for change in invalid_frontends)
        changes.extend({"buildRequirements": {**selected["buildRequirements"], **change}}
                       for change in invalid_requirements)
        rejected_lists = case / "rejected-lists"
        for change in changes:
            rejected_plan.write_text(json.dumps({**selected, **change}))
            call(ROOT, "prepare-swift-inputs", rejected_plan, ROOT, rejected_lists, success=False)
            assert not rejected_lists.exists(), change
            try:
                prepare_swift_inputs(rejected_plan, ROOT, rejected_lists)
            except ValueError:
                pass
            else:
                raise AssertionError(f"Python planner accepted an invalid Core plan: {change}")
            assert not rejected_lists.exists(), change
        first = discover_module_ids(ROOT)[0]
        call(ROOT, "product-selection", ":core", "--swift-worker", first, success=False)
        # The real standalone Worker has no bundled frontend.
        index_project(exported)

        # A real direct-worker CLI invocation uses an isolated fake compiler to
        # preserve flags/override rules without compiling unrelated game workers.
        compiler = work / "explicit-swiftc"
        capture = work / "capture"
        capture.mkdir()
        compiler.write_text('''#!/bin/sh
printf '%s\\n' "$@" > "$CAPTURE/args"
for arg do
    case "$arg" in
        */WorkerBinding.swift) cp "$arg" "$CAPTURE/binding.swift";;
        */OverrideProbe.swift) cp "$arg" "$CAPTURE/override.swift";;
    esac
done
if [ "${COMPILER_RESULT:-0}" != 0 ]; then exit "$COMPILER_RESULT"; fi
while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then shift; printf compiled > "$1"; fi
    shift
done
''')
        compiler.chmod(0o755)
        probe = reference / "worker/OverrideProbe.swift"
        probe.write_text("let overrideProbe = 1\n")
        subprocess.run(["git", "-C", exported, "add", str(probe.relative_to(exported))], check=True)
        replacement = work / "replacement.swift"
        replacement.write_text("let overrideProbe = 2\n")
        output = work / "worker"

        def worker(*args, success=True, fail=False):
            (capture / "args").unlink(missing_ok=True)
            call(exported, "build-swift-worker", exported, MODULE_ID, output, "--compiler", compiler, *args,
                 success=success, extra_env={"CAPTURE": str(capture), "COMPILER_RESULT": "23" if fail else "0"})
            return (capture / "args").read_text().splitlines() if (capture / "args").exists() else []

        release = worker()
        for flag in ("-O", "-whole-module-optimization", "-package-name", "MacGamingTrainer", "-parse-as-library", "-module-name", "MGTWorker"):
            assert flag in release, release
        gate = {"-strict-concurrency=targeted", "-warnings-as-errors"}
        assert gate <= set(release) and "-typecheck" not in release
        assert output.read_bytes() == b"compiled"
        # Old direct route is an independent source-list and binding oracle.
        receipt = subprocess.check_output([sys.executable, "-B", "-c", '''import json
from pathlib import Path
import sys
sys.path.insert(0, 'Tools')
from swift_worker_sources import shared_worker_sources, worker_binding
from build_inputs import runtime_source_files
from module_support import ROOT, load_manifest
from generate_module_commands import render_commands
m=load_manifest('reference_fixture')
files=shared_worker_sources()+[p for p in runtime_source_files(ROOT, ROOT/m.module_directory/'worker') if p.suffix=='.swift']
print(json.dumps({'sources': list(map(str,files)), 'binding': worker_binding(m.runtime, m.command_contract.enum_name, render_commands(m.id, worker=True))}))
'''], cwd=exported, text=True)
        expected_worker = json.loads(receipt)
        actual_files = [arg for arg in release if arg.endswith(".swift") and not arg.endswith("/WorkerBinding.swift")]
        # Compare ordered absolute source paths across Darwin's /private/var alias.
        assert [Path(f).resolve(strict=True) for f in actual_files] == [
            Path(f).resolve(strict=True) for f in expected_worker["sources"]]
        # Public metadata JSON may be serialized in a different key order; the
        # command declarations and remaining WorkerConfiguration are exact.
        def split_binding(text):
            prefix, _, tail = text.partition("    static let gameJSON = ")
            metadata, _, suffix = tail.partition("\n")
            return prefix, json.loads(json.loads(metadata)), suffix

        assert split_binding((capture / "binding.swift").read_text()) == split_binding(expected_worker["binding"])
        debug = worker("--debug")
        assert "-O" not in debug and debug[debug.index("-num-threads") + 1] == "4"
        assert gate <= set(debug) and "-typecheck" not in debug
        checked = worker("--target", "arm64-apple-macosx26.0", "--typecheck", "--source-override", probe.name, replacement)
        assert "-typecheck" in checked and "-o" not in checked and "-target" in checked and "arm64-apple-macosx26.0" in checked
        assert gate <= set(checked)
        assert checked.count("-whole-module-optimization") == 1 and "-O" not in checked and "-num-threads" not in checked
        assert (capture / "override.swift").read_bytes() == replacement.read_bytes()
        assert probe.read_text() == "let overrideProbe = 1\n" and output.read_bytes() == b"compiled"
        assert not worker("--source-override", "Absent.swift", replacement, success=False)
        duplicate = probe.parent / "Nested" / probe.name
        duplicate.parent.mkdir()
        duplicate.write_text("let anotherProbe = 3\n")
        subprocess.run(["git", "-C", exported, "add", str(duplicate.relative_to(exported))], check=True)
        assert not worker("--source-override", probe.name, replacement, success=False)
        worker(success=False, fail=True)
        assert output.read_bytes() == b"compiled"

        # The Core-only App emits no Worker helper; independent Workers use
        # their direct source build above and below.
        core_plan = work / "core-plan.json"
        plan(ROOT, ":core", core_plan)
        (capture / "args").unlink()
        call(ROOT, "build-swift-workers", core_plan, work / "core-contents", compiler, extra_env={"CAPTURE": str(capture)})
        assert not (capture / "args").exists() and not (work / "core-contents").exists()

        declaration = reference / "module.json"
        pure = json.loads(declaration.read_text())
        minimum = "26.1"
        pure["buildRequirements"].update(minimumMacOS=minimum, architectures=["arm64"])
        def source_manifest(raw, *, success=True):
            declaration.write_text(json.dumps(raw))
            actual = subprocess.run([native, "validate-module", MODULE_ID, "--json"], cwd=exported,
                                    capture_output=True, text=True, env={**native_env, "MGT_BUILD_ROOT": str(exported)},
                                    timeout=30)
            expected = tool(exported, "validate_game_module.py", MODULE_ID, "--json", check=False)
            assert (actual.returncode == expected.returncode == 0) == success, (actual.stderr, expected.stderr)
            if success:
                value = json.loads(actual.stdout)
                assert value == json.loads(expected.stdout), (value, expected.stdout)
                return value
            assert actual.returncode == expected.returncode == 2, (actual.stderr, expected.stderr)

        value = source_manifest(pure)
        assert "frontend" not in value
        assert value["buildRequirements"]["minimumMacOS"] == minimum
        assert value["buildRequirements"]["architectures"] == ["arm64"]
        # A standalone source pack must never masquerade as a bundled App.
        call(exported, "product-selection", MODULE_ID, success=False)
        assert tool(exported, "product_support.py", MODULE_ID, check=False).returncode == 2
        exported_config.write_text(json.dumps({**config, "modules": [MODULE_ID]}))
        try:
            call(exported, "product-selection", "all", success=False)
            assert tool(exported, "product_support.py", "all", check=False).returncode == 2
            source_manifest(pure, success=False)
        finally:
            exported_config.unlink()
        for change in ({"minimumMacOS": "invalid"}, {"architectures": ["arm64", "arm64"]}, {"architectures": ["i386"]}):
            source_manifest({**pure, "buildRequirements": {**pure["buildRequirements"], **change}}, success=False)
        missing_capability = dict(pure)
        del missing_capability["hostCapabilities"]
        source_manifest(missing_capability, success=False)
        value = source_manifest(pure)
        args = worker()
        if sys.platform == "darwin":
            assert args[args.index("-target") + 1] == f"{os.uname().machine}-apple-macosx{minimum}"
        assert split_binding((capture / "binding.swift").read_text()) == split_binding(expected_worker["binding"])

        # Build the real Reference worker through the same native direct route,
        # with no frontend, app.json or SwiftPM package. The fixture never targets a game.
        subprocess.run(["git", "-C", exported, "rm", "-f", str(probe.relative_to(exported)),
                        str(duplicate.relative_to(exported))], check=True, stdout=subprocess.DEVNULL)
        real = work / "reference-direct-worker"
        call(exported, "build-swift-worker", exported, MODULE_ID, real, "--debug")
        good = real.read_bytes()
        adapter = reference / "worker/ReferenceWorker.swift"
        warning = work / "warning.swift"
        warning.write_text(adapter.read_text() + '\n#warning("Worker diagnostic gate probe")\n')
        refused = subprocess.run(
            [native, "build-swift-worker", exported, MODULE_ID, real, "--typecheck",
             "--source-override", adapter.name, warning], cwd=exported, capture_output=True, text=True,
            env=native_env, timeout=120,
        )
        assert not denial.exists() and refused.returncode
        assert "error: Worker diagnostic gate probe" in refused.stderr, refused.stderr
        assert real.read_bytes() == good
        from portable_worker_fixture import worker_exchange
        hello, connected, updated, status = worker_exchange(real, reference / "module.json", work / "home", [
            {"id": "hello", "command": "hello"}, {"id": "connect", "command": "connect"},
            {"id": "edit", "command": "set_gold", "params": {"value": 47}}, {"id": "status", "command": "status"},
        ])
        assert all(reply["ok"] is True for reply in (hello, connected, updated, status))
        assert hello["gameID"] == MODULE_ID and hello["protocolVersion"] == 6 and hello["moduleProtocolVersion"] == 1
        assert updated["result"]["gold"] == status["result"]["gold"] == 47
        print("native_direct_mode_acceptance_ok")


if __name__ == "__main__":
    test_app_publication_transaction()
    test_core_only_verifier_selectors()
    test_native_direct_inputs_and_worker_routes()
    test_core_link_inputs()
    test_pack_fixture_link_inputs()
    test_linked_host_modules()
    test_static_development_package()
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    test_swift_build_data_does_not_require_a_python_package()
    test_command_codegen_without_legacy_backend()
    print("build_input_contract_ok")
