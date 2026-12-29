#!/usr/bin/env python3
"""Check active host scripts and test drivers without loading a runtime adapter.

Python sources come from Tools, shared tests, and each module's tools/tests.
A Git checkout checks indexed files; a source export checks the available files.
"""

from __future__ import annotations

import argparse
from importlib.util import find_spec
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from build_inputs import source_tree_entries
from module_inventory import ModuleInventoryError, discover_module_manifests

ROOT = Path(__file__).resolve().parents[1]
# The manifest reader was already subject to the old strict style/format policy.
STRICT_HOST_SOURCES = ("Tools/manifest_contract.py",)
TYPED_HOST_SOURCES = ("Tools/build_inputs.py", "Tools/module_inventory.py", "Tools/python_static_checks.py")


def discover(root: Path, scope: str) -> list[str]:
    modules = discover_module_manifests(root)
    if scope not in ("all", "core") and scope not in modules:
        raise ValueError(f"Unknown static check scope: {scope!r}")
    directories = [root / "Tools", root / "tests"] if scope in ("all", "core") else []
    if scope != "core":
        selected = modules.values() if scope == "all" else (modules[scope],)
        directories.extend(manifest.parent / path for manifest in selected for path in ("tools", "tests"))
    return sorted(
        path.relative_to(root).as_posix()
        for directory in directories
        for path in source_tree_entries(root, directory)
        if path.suffix in (".py", ".pyi") and "__pycache__" not in path.parts
    )


def run(root: Path, tool: str, arguments: list[str]) -> bool:
    if find_spec(tool) is not None:
        command = [sys.executable, "-m", tool]
    elif executable := shutil.which(tool):
        command = [executable]
    else:
        print(f"Missing {tool}. Install Tools/python_static_requirements.txt.", file=sys.stderr)
        return False
    return subprocess.run([*command, *arguments], cwd=root).returncode == 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scope", help="all, core, or one module (default: MGT_CI_SCOPE or all)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="print the selected source files as JSON")
    mode.add_argument("--format", action="store_true", help="format the strict and typed host tools")
    args = parser.parse_args(argv)
    scope = args.scope or os.environ.get("MGT_CI_SCOPE") or "all"
    try:
        sources = discover(ROOT, scope)
    except (ModuleInventoryError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    strict = [path for path in STRICT_HOST_SOURCES if path in sources]
    typed = [path for path in TYPED_HOST_SOURCES if path in sources]
    formatted = [*strict, *typed]
    if args.list:
        print(json.dumps({"scope": scope, "sources": sources, "strict": strict, "typed": typed}, indent=2))
        return 0
    if args.format:
        return 0 if not formatted or run(ROOT, "ruff", ["format", *formatted]) else 1

    # Check correctness in every active source without imposing new formatting
    # rules on the existing drivers. Keep the legacy strict policy on its only
    # previously covered active file, and type-check the typed build tooling.
    failed = []
    for name, passed in (
        (
            "ruff check",
            lambda: (
                (
                    not sources
                    or run(ROOT, "ruff", ["check", "--target-version", "py310", "--select", "E9,F63,F7,F82", *sources])
                )
                and (not strict or run(ROOT, "ruff", ["check", *strict]))
            ),
        ),
        ("ruff format --check", lambda: not formatted or run(ROOT, "ruff", ["format", "--check", *formatted])),
        (
            "mypy",
            lambda: (
                not typed
                or run(
                    ROOT,
                    "mypy",
                    ["--config-file", str(ROOT / "pyproject.toml"), *typed],
                )
            ),
        ),
    ):
        print(f"==> {name}", flush=True)
        if not passed():
            failed.append(name)
    if failed:
        print("FAILED: " + ", ".join(failed), file=sys.stderr)
        return 1
    print("python_static_checks_ok", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
