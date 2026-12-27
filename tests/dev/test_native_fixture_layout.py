"""Developer parity check for native fixture source, resource, and binding layout."""
from __future__ import annotations

import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
import swift_fixture_layout  # noqa: E402
from swift_fixture_layout import (  # noqa: E402
    _fixture_layout_program, _harness_layout_and_resources, _layout_compiler, fixture_driver,
)
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

ORACLE = """
import json, sys
from pathlib import Path
root, output, *games = sys.argv[1:]
sys.path.insert(0, str(Path(root) / "Tools"))
from product_support import swift_library_modules, swift_harness_resources
print(json.dumps({"modules": [[d["name"], d["dependencies"], list(map(str, files))]
                             for d, files in swift_library_modules(games, output)],
                  "resources": swift_harness_resources(games)}))
"""


def files(directory: Path) -> dict[Path, bytes]:
    return {file.relative_to(directory): file.read_bytes() for file in directory.rglob("*.swift")}


def identify(payload: dict, output: Path) -> dict:
    payload["modules"] = [[name, deps, [Path(path).relative_to(output).as_posix()
                                       if Path(path).is_relative_to(output) else path for path in paths]]
                          for name, deps, paths in payload["modules"]]
    return payload


def comparison(binary: Path, checkout: Path, work: Path, games: tuple[str, ...], env: dict,
               *, relative: bool = False) -> int:
    old = Path("old") if relative else work / "old"
    new = Path("new") if relative else work / "new"
    args = [str(checkout)]
    run = subprocess.check_output([sys.executable, "-I", "-c", ORACLE, *args, str(old), *games], cwd=work)
    legacy = identify(json.loads(run), old)
    run = subprocess.check_output([binary, "--fixture-layout", *args, str(new), *games], env=env, cwd=work)
    native = identify(json.loads(run), new)
    assert legacy == native, (checkout, games)
    legacy_files = files(work / old)
    assert legacy_files == files(work / new), (checkout, games, legacy_files.keys())
    return len(legacy_files)


def git(root: Path, *args: str) -> None:
    subprocess.run(["git", "-C", root, *args], check=True)


def indexed_controls(binary: Path, work: Path, env: dict) -> None:
    root = work / "indexed"
    source = root / "Sources/Core"
    source.mkdir(parents=True)
    git(root, "init", "-q")
    original = source / "Real.swift"
    original.write_text("public let answer = 7\n")
    git(root, "add", str(original.relative_to(root)))
    (source / "Untracked.swift").write_text("this must not compile\n")
    decoded = json.loads(subprocess.check_output(
        [binary, "--fixture-layout", root, work / "generated"], env=env,
    ))
    assert decoded["modules"] == [["TrainerCore", [], [str(original)]]]
    outside = work / "Outside.swift"
    outside.write_text("outside\n")
    link = source / "Escape.swift"
    link.symlink_to(outside)
    git(root, "add", str(link.relative_to(root)))
    failed = subprocess.run([binary, "--fixture-layout", root, work / "reject"], env=env, text=True,
                            capture_output=True)
    assert failed.returncode and "inside" in failed.stderr
    git(root, "rm", "--cached", str(link.relative_to(root)))
    link.unlink()
    patched = work / "Patched.swift"
    patched.write_text("public let answer = 19\n")
    harness = work / "FixtureMain.swift"
    harness.write_text("import TrainerCore\n@main struct Main { static func main() { print(answer) } }\n")
    product = work / "probe"
    build_offline_fixture("native-fixture-layout-index-control", checkout=root,
                          harness_sources=[harness], output=product, patched={original: patched})
    assert subprocess.check_output([product], text=True).strip() == "19"


def tool_cache_controls(work: Path, swift: Path, env: dict[str, str]) -> None:
    root = work / "snapshot"
    source = root / "Tools/BindingGenerator/main.swift"
    source.parent.mkdir(parents=True)
    source.write_text('print("source A")\n')
    support = root / "Tools/BuildSupport"
    support.mkdir()
    for name in ("BuildManifest.swift", "Manifest.swift", "ModuleManifestContract.swift", "MetadataJSON.swift", "SupportedBuild.swift"):
        (support / name).touch()
    compiler = _layout_compiler(swift, env)
    wrapper = work / "editing-swiftc"
    calls = work / "editing-compiler-calls"
    wrapper.write_text(
        "#!/bin/sh\n"
        'exec "$MGT_LAYOUT_TEST_PYTHON" - "$@" <<\'PYTHON\'\n'
        "import pathlib, subprocess, sys\n"
        f"source = pathlib.Path({str(source)!r})\n"
        "original = source.read_bytes()\n"
        f"with open({str(calls)!r}, 'a') as stream: print('compile', file=stream)\n"
        "try:\n"
        "    source.write_bytes(original.replace(b'source A', b'source B'))\n"
        f"    code = subprocess.run([{str(compiler)!r}, *sys.argv[1:]]).returncode\n"
        "finally:\n"
        "    source.write_bytes(original)\n"
        "raise SystemExit(code)\n"
        "PYTHON\n"
    )
    wrapper.chmod(0o700)
    edit_env = dict(env, SWIFT_EXEC=str(wrapper), MGT_LAYOUT_TEST_PYTHON=sys.executable)
    with patch.object(swift_fixture_layout, "ROOT", root):
        cache = work / "snapshot-cache"
        binary = _fixture_layout_program(swift, edit_env, cache)
        assert subprocess.check_output([binary], text=True).strip() == "source A"
        assert _fixture_layout_program(swift, edit_env, cache) == binary
        assert calls.read_text().splitlines() == ["compile"]
        assert source.read_text() == 'print("source A")\n'

        frontend = work / "recording-frontend"
        frontend_calls = work / "frontend-calls"
        frontend_env = dict(
            env, SWIFT_DRIVER_SWIFT_FRONTEND_EXEC=str(frontend), MGT_LAYOUT_TEST_CALLS=str(frontend_calls),
            MGT_LAYOUT_TEST_FRONTEND=str(compiler.resolve().with_name("swift-frontend")),
        )

        def set_frontend_marker(path: Path, marker: str) -> None:
            path.write_text(f'#!/bin/sh\nprintf "%s\\n" {marker} >> "$MGT_LAYOUT_TEST_CALLS"\n'
                            'exec "$MGT_LAYOUT_TEST_FRONTEND" "$@"\n')
            path.chmod(0o700)

        set_frontend_marker(frontend, "before")
        binary = _fixture_layout_program(swift, frontend_env, cache)
        before = frontend_calls.read_text().splitlines()
        assert before and set(before) == {"before"}
        set_frontend_marker(frontend, "after")
        changed = _fixture_layout_program(swift, frontend_env, cache)
        assert changed != binary
        after = frontend_calls.read_text().splitlines()
        assert after[:len(before)] == before and set(after[len(before):]) == {"after"}
        assert _fixture_layout_program(swift, frontend_env, cache) == changed
        assert frontend_calls.read_text().splitlines() == after

        alternate = work / "alternate-frontend"
        set_frontend_marker(alternate, "alternate")
        alias = work / "frontend-alias"
        alias.symlink_to(frontend)
        switcher = work / "switching-swiftc"
        switcher.write_text(
            '#!/bin/sh\nset -eu\n'
            'trap \'ln -sfn "$MGT_LAYOUT_FRONTEND_BEFORE" "$MGT_LAYOUT_FRONTEND_LINK"\' EXIT\n'
            'ln -sfn "$MGT_LAYOUT_FRONTEND_ALTERNATE" "$MGT_LAYOUT_FRONTEND_LINK"\n'
            '"$MGT_LAYOUT_TEST_COMPILER" "$@"\n'
        )
        switcher.chmod(0o700)
        alias_env = dict(
            frontend_env, SWIFT_EXEC=str(switcher), SWIFT_DRIVER_SWIFT_FRONTEND_EXEC=str(alias),
            MGT_LAYOUT_TEST_COMPILER=str(compiler), MGT_LAYOUT_FRONTEND_LINK=str(alias),
            MGT_LAYOUT_FRONTEND_BEFORE=str(frontend), MGT_LAYOUT_FRONTEND_ALTERNATE=str(alternate),
        )
        raced = _fixture_layout_program(swift, alias_env, cache)
        calls_after_alias = frontend_calls.read_text().splitlines()
        assert set(calls_after_alias[len(after):]) == {"after"}
        assert alias.resolve() == frontend
        assert _fixture_layout_program(swift, alias_env, cache) == raced
        assert frontend_calls.read_text().splitlines() == calls_after_alias


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-native-layout-parity-") as tmp:
        work = Path(tmp).resolve()
        swift, driver_env, _ = fixture_driver(None)
        # SWIFT_EXEC remains effective after removing the SwiftPM invocation;
        # reusing the warm tool must not even call this compiler wrapper.
        wrapper = work / "swiftc"
        calls = work / "compile-calls"
        wrapper.write_text('#!/bin/sh\nprintf "compile\\n" >> "$MGT_LAYOUT_TEST_CALLS"\n'
                           'exec "$MGT_LAYOUT_TEST_COMPILER" "$@"\n')
        wrapper.chmod(0o755)
        tool_env = dict(driver_env, SWIFT_EXEC=str(wrapper), MGT_LAYOUT_TEST_CALLS=str(calls),
                        MGT_LAYOUT_TEST_COMPILER=str(swift.with_name("swiftc")))
        cache = work / "fixture-tool-cache"
        binary = _fixture_layout_program(swift, tool_env, cache)
        for _ in range(20):
            assert _fixture_layout_program(swift, tool_env, cache) == binary
        assert calls.read_text().splitlines() == ["compile"]
        wrapper.write_text(wrapper.read_text() + "# changed compiler identity\n")
        assert _fixture_layout_program(swift, tool_env, cache) != binary
        assert calls.read_text().splitlines() == ["compile", "compile"]
        tool_cache_controls(work, swift, driver_env)
        assert _harness_layout_and_resources((), work / "bootstrap")[0]
        fake = work / "bin"
        fake.mkdir()
        touched = work / "python-called"
        for name in ("python", "python3"):
            sentinel = fake / name
            sentinel.write_text(f"#!/bin/sh\n: > {touched}\nexit 23\n")
            sentinel.chmod(0o755)
        env = dict(os.environ, PATH=str(fake) + os.pathsep + os.environ["PATH"])
        ids = tuple(json.loads((ROOT / "app.json").read_text())["modules"])
        selections = [g for n in range(len(ids)+1) for g in itertools.combinations(ids, n)]
        count = 0
        for i, games in enumerate([*selections, ids[::-1]]):
            trial = work / str(i)
            trial.mkdir()
            count += comparison(binary, ROOT, trial, games, env)
        relative = work / "relative"
        relative.mkdir()
        count += comparison(binary, ROOT, relative, ids, env, relative=True)
        exported = work / "exported"
        exported.mkdir()
        source_tar = work / "export.tar"
        subprocess.run(["git", "-C", ROOT, "archive", "-o", source_tar, "HEAD"], check=True)
        subprocess.run(["tar", "-xf", source_tar, "-C", exported], check=True)
        reference = exported / "Modules/reference_fixture"
        reference.parent.mkdir(exist_ok=True)
        import shutil
        shutil.copytree(exported / "ContractFixtures/reference_module", reference)
        trial = work / "standalone"
        trial.mkdir()
        refused = subprocess.run([str(binary), "--fixture-layout", str(exported), str(trial), "reference_fixture"],
                                 env=env, capture_output=True, text=True)
        assert refused.returncode != 0 and "swiftModule" in refused.stderr, refused
        indexed_controls(binary, work, env)
        assert not touched.exists()
        print(f"{len(selections)+2} layouts / {count} byte-identical generated files; native-only, indexed, warm-tool, and GraphBuilder checks passed")


if __name__ == "__main__":
    main()
