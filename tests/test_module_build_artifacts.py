"""Verify shipped native slices and resident Lua source/package identity."""
import json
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


def test_shipped_module_lua_paths_are_verified_against_source():
    hades_manifest = module_support.load_manifest("hades")
    hades2_manifest = module_support.load_manifest("hades2")
    assert hades_manifest.requirements.lua_scripts == ("runtime.lua",)
    assert hades2_manifest.requirements.lua_scripts == ("runtime/hades.lua",)
    synthetic = SimpleNamespace(
        id="fixture",
        module_directory="Modules/fixture",
        backend_source_directory="Modules/fixture/backend",
        requirements=SimpleNamespace(lua_scripts=("custom/resident.lua",)),
    )

    with tempfile.TemporaryDirectory(prefix="mgt-runtime-lua-") as temporary:
        project = Path(temporary)
        observed = []
        original_root = verify_module_build.ROOT
        verify_module_build.ROOT = project
        try:
            for module in (hades_manifest, hades2_manifest, synthetic):
                # The App keeps the backend package where the source module keeps it.
                module_dir = project / "package/Modules" / module.id
                for relative in module.requirements.lua_scripts:
                    source_root = project / module.backend_source_directory
                    source = source_root / relative
                    packaged = module_dir / "backend" / relative
                    source.parent.mkdir(parents=True, exist_ok=True)
                    packaged.parent.mkdir(parents=True, exist_ok=True)
                    source.write_text("return { valid = true }\n", encoding="utf-8")
                    packaged.write_bytes(source.read_bytes())
                with patch.object(verify_module_build, "_verify_lua_syntax", side_effect=lambda path: observed.append(path)):
                    verify_module_build._verify_shipped_runtime(module, module_dir)
                expected_packaged = module_dir / "backend" / module.requirements.lua_scripts[-1]
                assert observed[-1] == expected_packaged
                expected_packaged.write_text("return { invalid = true }\n", encoding="utf-8")
                try:
                    verify_module_build._verify_shipped_runtime(module, module_dir)
                except ValueError as error:
                    assert "differs from source" in str(error)
                else:
                    raise AssertionError(f"modified {module.id} resident Lua passed package verification")
        finally:
            verify_module_build.ROOT = original_root


def test_lua_syntax_verifier_checks_the_packaged_file():
    with tempfile.TemporaryDirectory(prefix="mgt-lua-syntax-") as temporary:
        runtime = Path(temporary) / "hades.lua"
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


if __name__ == "__main__":
    test_native_library_requires_every_declared_architecture()
    test_shipped_module_lua_paths_are_verified_against_source()
    test_lua_syntax_verifier_checks_the_packaged_file()
    test_real_lua_parses_unicode_paths_without_executing_the_runtime()
    print("module_build_artifacts_ok")
