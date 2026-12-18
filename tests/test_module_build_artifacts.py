"""Verify shipped native slices, resident Lua and Python startup bytecode."""
from contextlib import redirect_stderr
import io
import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import module_support
import verify_module_build


def test_native_library_requires_every_declared_architecture():
    with tempfile.TemporaryDirectory(prefix="mgt-native-arch-") as temporary:
        library = Path(temporary) / "libfixture.dylib"
        library.write_text(json.dumps(["arm64", "x86_64"]), encoding="utf-8")

        def lipo(command, **_options):
            assert command[:2] == ["xcrun", "lipo"]
            path = Path(command[2])
            assert command[3] == "-verify_arch"
            architecture = command[4]
            if architecture not in json.loads(path.read_text(encoding="utf-8")):
                raise subprocess.CalledProcessError(1, command, stderr="missing target slice")
            return subprocess.CompletedProcess(command, 0, "", "")

        with patch.object(verify_module_build.subprocess, "run", side_effect=lipo):
            verify_module_build._verify_native_library_architectures(library, ("x86_64", "arm64"))
            library.write_text(json.dumps(["arm64"]), encoding="utf-8")
            try:
                verify_module_build._verify_native_library_architectures(library, ("x86_64", "arm64"))
            except ValueError as error:
                assert "x86_64" in str(error) and "missing target slice" in str(error)
            else:
                raise AssertionError("arm64-only library passed a manifest requiring x86_64")


def test_swift_worker_requires_selected_helper_and_never_falls_back():
    module = SimpleNamespace(id="fixture", requirements=SimpleNamespace(entitlements="", process_time_warp=False))
    selection = SimpleNamespace(modules=(module,), swift_ids=(module.id,), python_ids=(),
                                app=SimpleNamespace(bundle_identifier="org.example"), architectures=("arm64",))
    with tempfile.TemporaryDirectory(prefix="mgt-worker-verifier-") as temporary:
        app = Path(temporary) / "Moved App.app"
        contents = app / "Contents"
        resources = contents / "Resources"
        helper = contents / "Helpers/fixture-worker"
        helper.parent.mkdir(parents=True)
        resources.mkdir()

        def refused(check, reason):
            try:
                check()
            except ValueError as error:
                assert reason in str(error), error
            else:
                raise AssertionError(f"expected rejection: {reason}")

        def verify():
            verify_module_build._verify_swift_workers(contents, selection, None)
            verify_module_build._verify_python_backend(resources, selection)

        def codesign(argv, **options):
            assert argv[0] == "codesign" and Path(argv[-1]) == helper
            if argv[1] == "--verify":
                assert "--strict" in argv and "--all-architectures" in argv
                return subprocess.CompletedProcess(argv, 0, "", "")
            assert argv[1] == "--display" and "arm64" in argv
            return subprocess.CompletedProcess(argv, 0, b"", b"Identifier=org.example.fixture-worker")

        with patch.object(verify_module_build, "_verify_native_library_architectures") as slices, \
             patch.object(verify_module_build.subprocess, "run", side_effect=codesign):
            refused(verify, "missing:")
            helper.write_bytes(b"not executed")
            helper.chmod(0o644)
            refused(verify, "executable Swift worker")
            helper.chmod(0o755)
            verify()
            slices.assert_called_once_with(helper, selection.architectures)
            for name in ("Backend", "Python"):
                (resources / name).mkdir()
                refused(verify, "Unexpected Python payload")
                (resources / name).rmdir()
            stale = helper.with_name("other-worker")
            stale.touch()
            refused(verify, "extra:")
            stale.unlink()
            selection.swift_ids = ()
            refused(verify, "extra:")
            selection.swift_ids = (module.id,)
            module.requirements.process_time_warp = True
            native = resources / "Backend/core/native"
            native.mkdir(parents=True)
            (native / "libMGTTimeWarp.dylib").touch()
            (native / "LICENSE.fishhook").touch()
            verify()
            (native.parent / "server.py").touch()
            refused(verify, "Unexpected Python payload")

        valid = subprocess.CompletedProcess([], 0, "", "")
        bad_signatures = [
            ([subprocess.CompletedProcess([], 1, "", "damaged")], "signature verification"),
            ([valid, subprocess.CompletedProcess([], 0, b"", b"Identifier=org.example.other-worker")], "identity mismatch"),
            ([valid, subprocess.CompletedProcess([], 0, plistlib.dumps({"wrong": True}),
                                                 b"Identifier=org.example.fixture-worker")], "entitlements mismatch"),
        ]
        for replies, reason in bad_signatures:
            with patch.object(verify_module_build.subprocess, "run", side_effect=replies):
                refused(lambda: verify_module_build._verify_worker_signature(helper, selection, module), reason)

        manifest = resources / "Modules" / module.id / "module.json"
        with patch.object(verify_module_build, "WorkerSession", side_effect=OSError("unavailable")) as session:
            refused(lambda: verify_module_build._probe_local_workers(app, selection), "unavailable")
            session.assert_called_once()
            assert session.call_args.args == ([helper, manifest, "--game", module.id],)
            assert session.call_args.kwargs["manifest"] == manifest


def test_swift_only_layout_rejects_python_outside_resources():
    identity = SimpleNamespace(display_name="Fixture", bundle_identifier="org.example.fixture", executable="Fixture")
    selection = SimpleNamespace(app=identity, selection_id="fixture", product=None, modules=(),
                                swift_ids=(), python_ids=())
    with tempfile.TemporaryDirectory(prefix="mgt-swift-bundle-") as temporary:
        dist = Path(temporary)
        app = dist / "Fixture.app"
        contents = app / "Contents"
        executable = contents / "MacOS/Fixture"
        executable.parent.mkdir(parents=True)
        executable.write_bytes(bytes.fromhex("cffaedfe") + bytes(28))
        (contents / "_CodeSignature").mkdir()
        (contents / "_CodeSignature/CodeResources").touch()
        (contents / "Resources/Modules").mkdir(parents=True)
        (contents / "Resources/ACTIVE_GAME_ID").write_text("fixture\n")
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identity.bundle_identifier,
            "CFBundleName": identity.display_name,
            "CFBundleDisplayName": identity.display_name,
            "CFBundleExecutable": identity.executable,
        }))

        with patch.object(verify_module_build, "expected_app_path", return_value=(app, selection)):
            assert verify_module_build.verify_module_build("fixture", dist) == app
            for relative, extra in (
                ("Contents/Frameworks/Python.framework", "Frameworks"),
                ("Contents/MacOS/libpython3.13.dylib", "libpython3.13.dylib"),
            ):
                stray = app / relative
                stray.parent.mkdir(parents=True, exist_ok=True)
                stray.touch()
                try:
                    verify_module_build.verify_module_build("fixture", dist)
                except ValueError as error:
                    assert "Unexpected Swift-only App" in str(error), error
                    assert extra in str(error), error
                else:
                    raise AssertionError(f"Unexpected Python payload passed verification: {relative}")
                stray.unlink()
                if stray.parent != executable.parent:
                    stray.parent.rmdir()
            assert verify_module_build.verify_module_build("fixture", dist) == app
            nested = contents / "Resources/en.lproj/nested"
            nested.mkdir(parents=True)
            (nested / "lldb-help.txt").touch()
            (nested / "liblldb-help.txt").touch()
            command = ["fixture", "--dist-dir", str(dist), "--require-lldb-free"]
            dependency = "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
            extra = nested / "resource-helper"

            def rejected(command, reason):
                with redirect_stderr(io.StringIO()) as diagnostic:
                    assert verify_module_build.main(command) == 2
                assert reason in diagnostic.getvalue(), diagnostic.getvalue()

            with patch.object(verify_module_build.subprocess, "run") as run:
                run.return_value = subprocess.CompletedProcess([], 0, f"{executable}:\n{dependency}", "")
                assert verify_module_build.main(command) == 0
                run.assert_called_once_with(
                    ["xcrun", "otool", "-arch", "all", "-L", str(executable)],
                    check=True, capture_output=True, text=True,
                )
                for relative in (
                    "LLDB.framework/Versions/A/LLDB", "LLDBRPC.framework/LLDBRPC",
                    "DebuggerLLDBService.framework/DebuggerLLDBService",
                    "bin/lldb-server", "bin/lldb-mcp", "bin/debugserver", "_lldb.cpython-315t-darwin.so",
                ):
                    with tempfile.TemporaryDirectory(dir=nested) as case:
                        stray = Path(case) / relative
                        stray.parent.mkdir(parents=True, exist_ok=True)
                        stray.touch()
                        assert verify_module_build.verify_module_build("fixture", dist) == app
                        rejected(command, "Unexpected LLDB payload")

                # The normal-looking nested file is not in the declared native
                # inventory, but its fat magic requires every slice to be read.
                extra.write_bytes(bytes.fromhex("cafebabe00000002") + bytes(40))
                good_extra = f"{extra} (architecture arm64):\n{dependency}{extra} (architecture x86_64):\n{dependency}"
                bad_extra = good_extra + (
                    "\t@rpath/LLDBRPC.framework/Versions/A/LLDBRPC "
                    "(compatibility version 1.0.0, current version 1.0.0)\n"
                )

                def listing(command, **options):
                    assert command[:4] == ["xcrun", "otool", "-arch", "all"] and command[4] == "-L"
                    assert options == {"check": True, "capture_output": True, "text": True}
                    if command[-1] == str(extra):
                        return subprocess.CompletedProcess(command, 0, good_extra, "")
                    assert command[-1] == str(executable)
                    return subprocess.CompletedProcess(command, 0, f"{executable}:\n{dependency}", "")

                run.side_effect = listing
                run.reset_mock()
                assert verify_module_build.main([*command, "--require-python-free"]) == 0
                assert [call.args[0][-1] for call in run.call_args_list] == [str(executable), str(extra)]

                def bad_listing(command, **options):
                    valid = listing(command, **options)
                    if command[-1] == str(extra):
                        return subprocess.CompletedProcess(command, 0, bad_extra, "")
                    return valid

                run.side_effect = bad_listing
                rejected(command, "Unexpected LLDB linkage")


def test_python_free_check_checks_nested_payload():
    with tempfile.TemporaryDirectory(prefix="mgt-python-free-nested-") as temporary:
        app = Path(temporary)
        nested = app / "Contents/Resources/en.lproj/nested"
        nested.mkdir(parents=True)
        for filename in ("Localizable.strings", "python-help.txt"):
            (nested / filename).touch()
        verify_module_build._verify_no_python_payload(app)
        for relative in ("__pycache__/fixture.CPYTHON-315.PYC",
                         "Python.framework/Versions/3.15/Python", "python315.zip"):
            with tempfile.TemporaryDirectory(dir=nested) as case:
                stray = Path(case) / relative
                stray.parent.mkdir(parents=True, exist_ok=True)
                stray.touch()
                try:
                    verify_module_build._verify_no_python_payload(app)
                except ValueError as error:
                    assert relative.split("/")[0] in str(error)
                else:
                    raise AssertionError(f"Nested Python payload passed verification: {relative}")
        verify_module_build._verify_no_python_payload(app)


def test_optional_runtime_checks_inspect_mach_o_linkage_in_all_slices():
    binary = Path("/package/Standalone App.app/Contents/Helpers/worker")
    listing = (
        f"{binary} (architecture arm64):\n"
        "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
        f"{binary} (architecture x86_64):\n"
        "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)\n"
    )
    python = (("Python", verify_module_build.PYTHON_RUNTIME_PATH),)
    lldb = (("LLDB", verify_module_build.LLDB_RUNTIME_PATH),)

    def inspect(policy=python + lldb):
        verify_module_build._verify_runtime_linkage(binary, shape=(True, 2), forbidden_linkage=policy)

    with patch.object(verify_module_build.subprocess, "run") as run:
        run.return_value = subprocess.CompletedProcess([], 0, listing, "")
        inspect()
        run.assert_called_once_with(
            ["xcrun", "otool", "-arch", "all", "-L", str(binary)],
            check=True, capture_output=True, text=True,
        )
        # Each forbidden dependency appears only in the second architecture.
        for name, dependency, ignored in (
            ("Python", "@rpath/libpython3.15.dylib", lldb),
            ("Python", "/Library/Frameworks/Python.framework/Versions/3.15/Python", lldb),
            ("LLDB", "@rpath/liblldb.22.dylib", python),
            ("LLDB", "/Applications/Xcode.app/Contents/SharedFrameworks/LLDB.framework/Versions/A/LLDB", python),
            ("LLDB", "@rpath/DebuggerLLDBService.framework/DebuggerLLDBService", python),
        ):
            poisoned = listing + f"\t{dependency} (compatibility version 1.0.0, current version 1.0.0)\n"
            run.return_value = subprocess.CompletedProcess([], 0, poisoned, "")
            inspect(ignored)
            try:
                inspect()
            except ValueError as error:
                assert name in str(error) and str(binary) in str(error) and dependency in str(error)
            else:
                raise AssertionError(f"{name} dependency passed verification: {dependency}")

        for stdout, stderr in (
            (f"{binary}: is not an object file\n", ""),
            (listing + f"xcrun: error: truncated load command in {binary}\n", ""),
            (listing, "otool: warning: truncated load command"),
            (listing.split(f"{binary} (architecture x86_64):")[0], ""),
            (listing.replace("architecture x86_64", "architecture arm64"), ""),
        ):
            run.return_value = subprocess.CompletedProcess([], 0, stdout, stderr)
            try:
                inspect()
            except ValueError as error:
                assert "Mach-O linkage" in str(error) and str(binary) in str(error)
            else:
                raise AssertionError(f"Malformed otool listing passed verification: {stdout!r} {stderr!r}")


def test_archive_cli_only_publishes_verified_bytes():
    with tempfile.TemporaryDirectory(prefix="mgt-archive-publication-") as temporary:
        root = Path(temporary)
        archive = root / "Trainer ZIP.zip"
        app = root / "Trainer.app"
        command = ["fixture", "--archive", str(archive)]

        def write(source, destination):
            assert source == app
            destination.write_bytes(b"candidate")
            destination.chmod(0o644)

        def verify(_game, candidate, **_options):
            assert candidate.read_bytes() == b"candidate"
            assert archive.read_bytes() == b"previous"

        with patch.object(verify_module_build, "expected_app_path", return_value=(app, None)), \
             patch.object(verify_module_build, "write_archive", side_effect=write) as pack, \
             patch.object(verify_module_build, "verify_archive") as check, redirect_stderr(io.StringIO()):
            archive.write_bytes(b"previous")
            archive.chmod(0o600)
            check.side_effect = ValueError("bad signature")
            assert verify_module_build.main(command) == 2
            assert archive.read_bytes() == b"previous"
            assert stat.S_IMODE(archive.stat().st_mode) == 0o600
            assert list(root.iterdir()) == [archive]

            archive.unlink()
            assert verify_module_build.main(command) == 2
            assert not list(root.iterdir())

            archive.write_bytes(b"previous")
            archive.chmod(0o600)
            check.side_effect = verify
            assert verify_module_build.main(command) == 0
            assert archive.read_bytes() == b"candidate"
            assert stat.S_IMODE(archive.stat().st_mode) == 0o600
            assert list(root.iterdir()) == [archive]

            archive.unlink()
            check.side_effect = None
            assert verify_module_build.main(command) == 0
            assert stat.S_IMODE(archive.stat().st_mode) == 0o644
            assert check.call_args.kwargs["require_lldb_free"] is False
            assert verify_module_build.main([*command, "--require-lldb-free"]) == 0
            assert check.call_args.kwargs["require_lldb_free"] is True

            archive.unlink()
            target = root / "elsewhere.zip"
            target.write_bytes(b"keep")
            archive.symlink_to(target)
            pack.reset_mock()
            check.reset_mock()
            assert verify_module_build.main(command) == 2
            assert archive.readlink() == target and target.read_bytes() == b"keep"
            target.unlink()
            assert verify_module_build.main(command) == 2
            assert archive.readlink() == target and not target.exists()
            pack.assert_not_called()
            check.assert_not_called()

        legacy = SimpleNamespace(
            modules=(SimpleNamespace(id="legacy", requirements=SimpleNamespace(lldb_python=True)),),
        )
        with patch.object(verify_module_build, "load_selection", return_value=legacy), \
             patch.object(verify_module_build, "write_archive") as pack, redirect_stderr(io.StringIO()) as diagnostic:
            assert verify_module_build.main([*command, "--require-lldb-free"]) == 2
            assert "still requires LLDB for: legacy" in diagnostic.getvalue()
            pack.assert_not_called()


def test_shipped_module_lua_paths_are_verified_against_source():
    synthetic = SimpleNamespace(
        id="fixture",
        module_directory="Modules/fixture",
        backend_source_directory="Modules/fixture/backend",
        requirements=SimpleNamespace(lua_scripts=("runtime.lua", "custom/resident.lua")),
    )

    with tempfile.TemporaryDirectory(prefix="mgt-runtime-lua-") as temporary:
        project = Path(temporary)
        observed = []
        original_root = verify_module_build.ROOT
        verify_module_build.ROOT = project
        try:
            module_dir = project / "package/Modules" / synthetic.id
            for relative in synthetic.requirements.lua_scripts:
                source_root = project / synthetic.backend_source_directory
                source = source_root / relative
                packaged = module_dir / "backend" / relative
                source.parent.mkdir(parents=True, exist_ok=True)
                packaged.parent.mkdir(parents=True, exist_ok=True)
                source.write_text("return { valid = true }\n", encoding="utf-8")
                packaged.write_bytes(source.read_bytes())
            with patch.object(verify_module_build, "_verify_lua_syntax", side_effect=lambda path: observed.append(path)):
                verify_module_build._verify_shipped_runtime(synthetic, module_dir)
            expected_packaged = module_dir / "backend" / synthetic.requirements.lua_scripts[-1]
            assert observed[-1] == expected_packaged

            backend_source = project / synthetic.backend_source_directory / "custom/resident.lua"
            relocated_source = project / synthetic.module_directory / "runtime/resident.lua"
            relocated_source.parent.mkdir()
            backend_source.rename(relocated_source)
            synthetic.app_resources = (
                SimpleNamespace(source=relocated_source.relative_to(project).as_posix(),
                                destination="backend/custom/resident.lua"),
            )
            observed.clear()
            with patch.object(verify_module_build, "_verify_lua_syntax", side_effect=lambda path: observed.append(path)):
                verify_module_build._verify_shipped_runtime(synthetic, module_dir)
            assert observed[-1] == expected_packaged
            expected_packaged.write_text("return { invalid = true }\n", encoding="utf-8")
            try:
                verify_module_build._verify_shipped_runtime(synthetic, module_dir)
            except ValueError as error:
                assert "differs from source" in str(error)
            else:
                raise AssertionError(f"modified {synthetic.id} resident Lua passed package verification")
        finally:
            verify_module_build.ROOT = original_root


def test_lua_syntax_verifier_checks_the_packaged_file():
    with tempfile.TemporaryDirectory(prefix="mgt-lua-syntax-") as temporary:
        runtime = Path(temporary) / "sample.lua"
        runtime.write_text("return true\n", encoding="utf-8")
        calls = []

        def run(command, **options):
            calls.append(command)
            assert command == ["/fixture/lua5.2", "-", str(runtime)]
            assert "loadfile(arg[1])" in options["input"]
            return subprocess.CompletedProcess(command, 0, "", "")

        with patch.object(verify_module_build, "_lua52_executable", return_value="/fixture/lua5.2"), \
             patch.object(verify_module_build.subprocess, "run", side_effect=run):
            verify_module_build._verify_lua_syntax(runtime)
        assert len(calls) == 1

        def invalid(command, **_options):
            raise subprocess.CalledProcessError(1, command, stderr="syntax error near 'end'")

        with patch.object(verify_module_build, "_lua52_executable", return_value="/fixture/lua5.2"), \
             patch.object(verify_module_build.subprocess, "run", side_effect=invalid):
            try:
                verify_module_build._verify_lua_syntax(runtime)
            except ValueError as error:
                assert "syntax error" in str(error)
            else:
                raise AssertionError("invalid resident Lua syntax was accepted")


def test_real_lua_parses_unicode_paths_without_executing_the_runtime():
    with tempfile.TemporaryDirectory(prefix="mgt-lua-unicode-") as temporary:
        runtime = Path(temporary) / '驻留 "runtime".lua'
        runtime.write_text('error("verification must not execute resident code")\n', encoding="utf-8")
        verify_module_build._verify_lua_syntax(runtime)
        runtime.write_text("local = invalid syntax\n", encoding="utf-8")
        try:
            verify_module_build._verify_lua_syntax(runtime)
        except ValueError as error:
            assert "syntax verification" in str(error)
            assert str(runtime) in str(error)
        else:
            raise AssertionError("malformed Lua at a Unicode path was accepted")


def test_startup_bytecode_is_relocatable_and_source_bound():
    from startup_bytecode import compile_startup, verify_startup_bytecode

    version = ".".join(str(value) for value in sys.version_info[:3])
    with tempfile.TemporaryDirectory(prefix="mgt-bytecode-") as temporary:
        root = Path(temporary).resolve()
        resources = root / "original"
        relative = Path("Modules/example/backend/adapter.py")
        source = resources / relative
        source.parent.mkdir(parents=True)
        (resources / "Python").mkdir()
        source.write_text("answer = 42\n")
        compile_startup(resources, [relative])
        resources = resources.rename(root / "moved App")

        def verify():
            return verify_startup_bytecode(resources, version, ["arm64"], {relative})

        def rejected(reason):
            try:
                verify()
            except ValueError as error:
                assert reason in str(error), error
            else:
                raise AssertionError(f"expected rejection: {reason}")

        (cache,) = verify()
        original = cache.read_bytes()
        assert os.fsencode(root) not in original
        source = resources / relative
        probe = """
import sys
sys.path.insert(0, sys.argv[1])
compiled = []
sys.addaudithook(lambda event, args: compiled.append(args[1]) if event == "compile" else None)
import adapter
print(adapter.answer, adapter.__file__ in compiled)
"""

        def read():
            return subprocess.check_output(
                [sys.executable, "-I", "-B", "-u", "-c", probe, source.parent], text=True,
            ).strip()

        assert read() == "42 False"
        os.utime(source, (1, 1))
        compile_startup(resources, [relative])
        assert cache.read_bytes() == original
        source.write_text("answer = 43\n")
        os.utime(source, (1, 1))
        rejected("Stale")
        assert read() == "43 True" and cache.read_bytes() == original
        compile_startup(resources, [relative])
        verify()
        assert cache.read_bytes() != original and read() == "43 False"
        wrong = cache.with_name("adapter.cpython-999.pyc")
        cache.rename(wrong)
        rejected("Missing")
        wrong.rename(cache)
        wrong.write_bytes(original)
        rejected("Unexpected")
        wrong.unlink()
        cache.write_bytes(original)
        rejected("Stale")


if __name__ == "__main__":
    test_native_library_requires_every_declared_architecture()
    test_swift_worker_requires_selected_helper_and_never_falls_back()
    test_swift_only_layout_rejects_python_outside_resources()
    test_python_free_check_checks_nested_payload()
    test_optional_runtime_checks_inspect_mach_o_linkage_in_all_slices()
    test_archive_cli_only_publishes_verified_bytes()
    test_shipped_module_lua_paths_are_verified_against_source()
    test_lua_syntax_verifier_checks_the_packaged_file()
    test_real_lua_parses_unicode_paths_without_executing_the_runtime()
    test_startup_bytecode_is_relocatable_and_source_bound()
    print("module_build_artifacts_ok")
