"""Verify static scopes and active host-check policy without a legacy checkout."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def checks(root, *arguments):
    return subprocess.run(
        [sys.executable, "-B", root / "Tools/python_static_checks.py", *arguments],
        cwd=root,
        text=True,
        capture_output=True,
    )


def listing(root, *arguments):
    result = checks(root, "--list", *arguments)
    assert result.returncode == 0, result.stdout + result.stderr
    return json.loads(result.stdout)


def write(root, relative, content):
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    return path


def check_tool_resolution(root, typed):
    commands = root / "commands"
    modules = root / "importable"
    log = root / "runs.jsonl"
    program = f"#!{sys.executable}\n" + """
import json, os, sys
from pathlib import Path
with open(os.environ["RUNS"], "a") as sink:
    print(json.dumps([str(Path.cwd()), Path(sys.argv[0]).name, sys.argv[1:]]), file=sink)
sys.exit(int(os.environ.get("MODULE_EXIT", "0")) if sys.argv[0].endswith(".py") else 0)
"""
    for name in ("ruff", "mypy"):
        write(commands, name, program).chmod(0o755)
        write(modules, name + ".py", program)
    # A Python without site packages can use standalone CLI tools. A failing
    # importable tool must retain its failure even if a different CLI succeeds.
    for installed in (False, True):
        log.write_text("")
        env = dict(os.environ, RUNS=str(log), PATH=str(commands) + os.pathsep + os.environ["PATH"],
                   PYTHONPATH=str(modules) if installed else "", MODULE_EXIT="1")
        result = subprocess.run([sys.executable, "-S", root / "Tools/python_static_checks.py", "--scope", "core"],
                                cwd=root, text=True, env=env, capture_output=True)
        assert result.returncode == int(installed), result
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        assert all(Path(cwd) == root.resolve() and tool.endswith(".py") == installed for cwd, tool, _ in calls), calls
        args, = [args for _, tool, args in calls if tool in ("mypy", "mypy.py")]
        assert args[2:] == typed, args

    missing = subprocess.run([sys.executable, "-S", root / "Tools/python_static_checks.py", "--scope", "core"],
                             cwd=root, text=True, env=dict(os.environ, PYTHONPATH="", PATH=""), capture_output=True)
    assert missing.returncode == 1 and "Missing ruff" in missing.stderr and "Missing mypy" in missing.stderr, missing


def main():
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--", "Tools", "tests", "Modules"],
        cwd=ROOT,
        text=True,
    ).split("\0")
    expected = {
        p for p in tracked if p.endswith((".py", ".pyi")) and "__pycache__" not in Path(p).parts
        and (p.startswith(("Tools/", "tests/")) or (p.startswith("Modules/") and p.split("/")[2] in ("tools", "tests")))
    }
    real = listing(ROOT)
    assert set(real["sources"]) == expected
    with TemporaryDirectory(prefix="mgt-static-host-") as temporary:
        root = Path(temporary)
        (root / "Tools").mkdir()
        for path in [*real["strict"], *real["typed"], "pyproject.toml"]:
            shutil.copy2(ROOT / path, root / path)
        for game in ("alpha", "beta", "swift_only"):
            write(root, f"Modules/{game}/module.json", json.dumps({"id": game}))
        shared = "tests/fixtures/portable.py"
        alpha = "Modules/alpha/tools/lua_export.py"
        beta = "Modules/beta/tests/fixtures/codec.py"
        for file in (shared, alpha, beta):
            write(root, file, "VALUE = 1\n")
        check_tool_resolution(root, real["typed"])
        assert not (root / "Backend").exists()
        assert listing(root, "--scope", "alpha")["sources"] == [alpha]
        assert listing(root, "--scope", "beta")["sources"] == [beta]
        assert listing(root, "--scope", "swift_only")["sources"] == []
        assert set(listing(root, "--scope", "core")["sources"]) == {*real["typed"], *real["strict"], shared}
        assert set(listing(root)["sources"]) == {*real["typed"], *real["strict"], shared, alpha, beta}
        clean = checks(root)
        assert clean.returncode == 0 and "python_static_checks_ok" in clean.stdout, clean.stdout + clean.stderr

        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        subprocess.run(["git", "add", "--", "Tools", "tests", "Modules", "pyproject.toml"], cwd=root, check=True)
        broken_beta = write(root, "Modules/beta/tests/new_driver.py", "def broken():\n    return missing_value\n")
        assert broken_beta.relative_to(root).as_posix() not in listing(root)["sources"]
        assert checks(root).returncode == 0
        subprocess.run(["git", "add", "--", broken_beta], cwd=root, check=True)
        assert checks(root, "--scope", "core").returncode == 0
        assert checks(root, "--scope", "alpha").returncode == 0
        for arguments in ((), ("--scope", "beta")):
            broken = checks(root, *arguments)
            assert broken.returncode == 1
            assert "Undefined name `missing_value`" in broken.stdout and "Modules/beta/tests/new_driver.py" in broken.stdout
        broken_beta.write_text("VALUE = 1\n")

        manifest = root / "Tools/manifest_contract.py"
        original = manifest.read_text()
        manifest.write_text(original + "\nfrom collections import OrderedDict\n")
        prior_strict = checks(root, "--scope", "core")
        assert prior_strict.returncode == 1 and "F401" in prior_strict.stdout and "OrderedDict" in prior_strict.stdout
        manifest.write_text(original)

        typed = root / "Tools/python_static_checks.py"
        typed.write_text(typed.read_text() + '\n\ndef invalid_type() -> int:\n  return "wrong"\n')
        type_error = checks(root, "--scope", "core")
        assert type_error.returncode == 1
        assert "File would be reformatted" in type_error.stdout
        assert "Incompatible return value type" in type_error.stdout
        assert "FAILED: ruff format --check, mypy" in type_error.stderr
        result = checks(root, "--scope", "missing")
        assert result.returncode == 1 and "Unknown static check scope" in result.stderr

    print("python_static_checks_ok")


if __name__ == "__main__":
    main()
