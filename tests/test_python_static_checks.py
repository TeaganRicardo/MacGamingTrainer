"""Verify static scopes and active host-check policy without a legacy checkout."""

import json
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
    assert real["strict"] == ["Tools/manifest_contract.py"]
    assert set(real["typed"]) == {
        "Tools/build_inputs.py", "Tools/module_inventory.py", "Tools/python_static_checks.py",
    }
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
        assert not (root / "Backend").exists()
        assert listing(root, "--scope", "alpha")["sources"] == [alpha]
        assert listing(root, "--scope", "beta")["sources"] == [beta]
        assert listing(root, "--scope", "swift_only")["sources"] == []
        assert set(listing(root, "--scope", "core")["sources"]) == {*real["typed"], *real["strict"], shared}
        assert set(listing(root)["sources"]) == {*real["typed"], *real["strict"], shared, alpha, beta}
        clean = checks(root)
        assert clean.returncode == 0 and "python_static_checks_ok" in clean.stdout, clean.stdout + clean.stderr

        # Retired files may remain tracked until callers migrate, but static
        # scope discovery no longer reads their old manifest fields or sources.
        for file in ("Backend/core/retired.py", "Modules/alpha/backend/adapter.py"):
            write(root, file, "return old_runtime\n")
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        subprocess.run(["git", "add", "--", "Tools", "tests", "Modules", "Backend", "pyproject.toml"], cwd=root, check=True)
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

        manifest = root / real["strict"][0]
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
