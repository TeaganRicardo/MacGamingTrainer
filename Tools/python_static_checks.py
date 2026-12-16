#!/usr/bin/env python3
"""Lint, format-check and type-check the runtime Python that the App ships.

Targets come from the module inventory and each module.json, never from a list
of games: the shared Backend packages and passive manifest contract, each module's backend.sourceDirectory,
and every declared saveManagement.provider. CI and local runs use this script.
In a Git checkout, sources come from the index, so stage new files first.

  python3 Tools/python_static_checks.py           run every check
  python3 Tools/python_static_checks.py --format  apply Ruff formatting
  python3 Tools/python_static_checks.py --list    print the discovered targets

Workers that LLDB starts import Core and game packages under Xcode's Python, so
every runtime source is also compiled by that interpreter version (the Ruff
target-version in pyproject.toml). macOS uses `/usr/bin/xcrun python3`, the
interpreter LLDB runs; elsewhere set MGT_LLDB_PYTHON to one of that version.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tomllib

from manifest_contract import GameModuleManifest, ManifestError, module_backend_directory, read_module_manifest
from module_inventory import ModuleInventoryError, discover_module_manifests
from package_app import MANIFEST_CONTRACT_SOURCE

ROOT = Path(__file__).resolve().parents[1]

# Core modules held to the typed policy in pyproject.toml. Save providers are added from their manifests.
TYPED_CORE_SOURCES = (
    "Backend/core/cheats.py",
    "Backend/core/save_editor.py",
    "Backend/core/save_resolution.py",
    "Backend/core/structured_save_edit.py",
)

_COMPILE = """
import sys
failed = 0
for path in sys.argv[1:]:
    with open(path, 'rb') as stream:
        source = stream.read()
    try:
        compile(source, path, 'exec', dont_inherit=True)
    except SyntaxError as error:
        failed = 1
        print('%s:%s: %s' % (path, error.lineno, error.msg))
sys.exit(failed)
"""


class StaticCheckError(RuntimeError):
    pass


@dataclass(frozen=True)
class RuntimeModule:
    id: str
    manifest: Path
    backend: Path
    provider: str | None
    provider_source: Path | None


@dataclass(frozen=True)
class Targets:
    root: Path
    scope: str
    modules: tuple[RuntimeModule, ...]
    sources: tuple[Path, ...]
    typed: tuple[Path, ...]

    def relative(self, path: Path) -> str:
        return path.relative_to(self.root).as_posix()


def _python_sources(root: Path, directory: Path) -> list[Path]:
    if (root / ".git").exists():
        listed = subprocess.run(
            ["git", "--literal-pathspecs", "ls-files", "-z", "--", directory.relative_to(root).as_posix()],
            cwd=root,
            check=True,
            capture_output=True,
        ).stdout
        paths = [root / os.fsdecode(path) for path in listed.split(b"\0") if path]
    else:
        paths = [path for path in directory.rglob("*") if "__pycache__" not in path.parts]
    return sorted(path for path in paths if path.suffix in (".py", ".pyi"))


def _provider_source(root: Path, manifest: Path, backend: Path, provider: str) -> Path:
    """Map a games.<id>.<module>:<Class> declaration to its source in the module's backend package."""
    parts = provider.partition(":")[0].split(".")[2:]
    if parts and all(part.isidentifier() for part in parts):
        module = backend.joinpath(*parts)
        for source in (module / "__init__.py", module.parent / f"{module.name}.py"):
            if source.is_file():
                return source
    raise StaticCheckError(
        f"{manifest.relative_to(root)}: saveManagement.provider {provider!r} does not resolve to a module "
        f"in {backend.relative_to(root)}."
    )


def discover(root: Path = ROOT, scope: str = "all") -> Targets:
    root = Path(root).resolve()
    discovered = discover_module_manifests(root)
    if scope not in ("all", "core") and scope not in discovered:
        raise StaticCheckError(f"Unknown static check scope: {scope!r}")

    selected_items = (
        () if scope == "core" else (discovered.items() if scope == "all" else ((scope, discovered[scope]),))
    )
    modules = []
    for game_id, manifest in selected_items:
        try:
            runtime = GameModuleManifest.load(manifest)
            backend = module_backend_directory(manifest, read_module_manifest(manifest))
        except ManifestError as error:
            raise StaticCheckError(f"{manifest.relative_to(root)}: {error}") from error
        provider = runtime.save_management.provider if runtime.save_management is not None else None
        source = _provider_source(root, manifest, backend, provider) if provider is not None else None
        modules.append(RuntimeModule(game_id, manifest, backend, provider, source))

    sources: list[Path] = []
    if scope in ("all", "core"):
        sources.extend(_python_sources(root, root / "Backend"))
        sources.append(root / MANIFEST_CONTRACT_SOURCE)
    for module in modules:
        backend_sources = _python_sources(root, module.backend)
        if not backend_sources:
            raise StaticCheckError(f"{module.backend.relative_to(root)} has no Python sources in the Git index.")
        sources.extend(backend_sources)
    typed: list[Path] = [root / path for path in TYPED_CORE_SOURCES] if scope in ("all", "core") else []
    typed.extend(module.provider_source for module in modules if module.provider_source is not None)
    return Targets(root, scope, tuple(modules), tuple(sources), tuple(typed))


def _run(command: list[str], cwd: Path, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=cwd, env=env, text=True, capture_output=True)


def _report(completed: subprocess.CompletedProcess[str], stdout: str | None = None) -> bool:
    print(completed.stdout if stdout is None else stdout, end="")
    print(completed.stderr, end="", file=sys.stderr)
    return completed.returncode == 0


def _ruff(targets: Targets, *arguments: str) -> bool:
    files = [targets.relative(path) for path in targets.sources]
    return _report(_run([sys.executable, "-m", "ruff", *arguments, *files], targets.root))


def _swap_prefix(path: str, prefixes: dict[str, str]) -> str | None:
    matches = [prefix for prefix in prefixes if path == prefix or path.startswith(prefix + "/")]
    if not matches:
        return None
    prefix = max(matches, key=len)
    return prefixes[prefix] + path[len(prefix) :]


def _mypy(targets: Targets) -> bool:
    """Type-check each target under the package name the runtime imports it as."""
    with tempfile.TemporaryDirectory(prefix="mgt-static-view-") as temporary:
        view = Path(temporary)
        # The view lays out the runtime namespace: Backend's packages beside games/<id>,
        # which the resolver maps to each module's backend.sourceDirectory.
        sources = {}
        backend = targets.root / "Backend"
        for entry in backend.iterdir():
            if entry.name != "games":
                (view / entry.name).symlink_to(entry)
                sources[entry.name] = targets.relative(entry)
        (view / "manifest_contract.py").symlink_to(targets.root / MANIFEST_CONTRACT_SOURCE)
        # Only the resolver ships from Backend/games; each game package is a module's backend.
        (view / "games").mkdir()
        (view / "games/__init__.py").symlink_to(backend / "games/__init__.py")
        sources["games/__init__.py"] = "Backend/games/__init__.py"
        contracts = {}
        for module in targets.modules:
            (view / "games" / module.id).symlink_to(module.backend)
            sources[f"games/{module.id}"] = targets.relative(module.backend)
            if module.provider is not None:
                # Core constructs the declared class from a context and uses it as a SaveProvider.
                module_name, _, class_name = module.provider.partition(":")
                contract = f"mgt_save_provider_{module.id}.py"
                (view / contract).write_text(
                    "from typing import Callable\n\n"
                    "from core.save_resolution import SaveProvider, SaveProviderContext\n"
                    f"from {module_name} import {class_name} as declared_provider\n\n"
                    "contract: Callable[[SaveProviderContext], SaveProvider] = declared_provider\n",
                    encoding="utf-8",
                )
                contracts[contract] = f"{targets.relative(module.manifest)} saveManagement.provider"

        views = {source: view_path for view_path, source in sources.items()}
        files = [_swap_prefix(targets.relative(path), views) for path in targets.typed]
        if not files and not contracts:
            print("No typed targets in scope; skipping mypy.")
            return True
        completed = _run(
            [sys.executable, "-m", "mypy", "--config-file", str(targets.root / "pyproject.toml"), *files, *contracts],
            view,
            {**os.environ, "MYPYPATH": str(view)},
        )

    def source_path(match: re.Match[str]) -> str:
        path = match.group("path")
        if path in contracts:
            return contracts[path] + ":"
        return (_swap_prefix(path, sources) or path) + match.group("line")

    output = re.sub(r"(?m)^(?P<path>[^\s:]+\.pyi?)(?P<line>:\d+:)", source_path, completed.stdout)
    return _report(completed, output)


def _runtime_python_version(root: Path) -> str:
    target = tomllib.loads((root / "pyproject.toml").read_text(encoding="utf-8"))["tool"]["ruff"]["target-version"]
    match = re.fullmatch(r"py3(\d+)", target)
    if match is None:
        raise StaticCheckError(f"Unexpected Ruff target-version: {target!r}")
    return f"3.{match.group(1)}"


def _runtime_compile(targets: Targets) -> bool:
    version = _runtime_python_version(targets.root)
    configured = os.environ.get("MGT_LLDB_PYTHON")
    if configured:
        interpreter = [configured]
    elif sys.platform == "darwin":
        interpreter = ["/usr/bin/xcrun", "python3"]
    else:
        raise StaticCheckError(f"Set MGT_LLDB_PYTHON to a Python {version} interpreter.")
    try:
        probe = _run([*interpreter, "-I", "-c", "import sys; print('%d.%d' % sys.version_info[:2])"], targets.root)
    except OSError as error:
        raise StaticCheckError(f"Cannot run {' '.join(interpreter)}: {error}") from error
    if probe.returncode or probe.stdout.strip() != version:
        raise StaticCheckError(
            f"{' '.join(interpreter)} is Python {probe.stdout.strip() or '?'}, not the runtime's {version}. "
            f"Set MGT_LLDB_PYTHON to a Python {version} interpreter."
        )
    files = [targets.relative(path) for path in targets.sources]
    return _report(_run([*interpreter, "-I", "-B", "-c", _COMPILE, *files], targets.root))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--scope",
        default=None,
        help="check only 'all', 'core', or a single game module id (default: MGT_CI_SCOPE or 'all')",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="print the discovered targets as JSON")
    mode.add_argument("--format", action="store_true", help="apply Ruff formatting to the runtime sources")
    args = parser.parse_args(argv)
    scope = args.scope or os.environ.get("MGT_CI_SCOPE") or "all"
    try:
        targets = discover(scope=scope)
    except (ManifestError, ModuleInventoryError, StaticCheckError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    if args.list:
        listing = {
            "scope": targets.scope,
            "sources": [targets.relative(path) for path in targets.sources],
            "typed": [targets.relative(path) for path in targets.typed],
            "saveProviders": {
                module.id: {"target": module.provider, "source": targets.relative(module.provider_source)}
                for module in targets.modules
                if module.provider_source is not None
            },
        }
        print(json.dumps(listing, indent=2))
        return 0
    if args.format:
        return 0 if _ruff(targets, "format") else 1

    version = _runtime_python_version(targets.root)
    checks = (
        ("ruff check", lambda: _ruff(targets, "check")),
        ("ruff format --check", lambda: _ruff(targets, "format", "--check")),
        ("mypy", lambda: _mypy(targets)),
        (f"Python {version} compile", lambda: _runtime_compile(targets)),
    )
    failed = []
    for name, check in checks:
        print(f"==> {name}", flush=True)
        try:
            passed = check()
        except StaticCheckError as error:
            print(f"error: {error}", file=sys.stderr)
            passed = False
        if not passed:
            failed.append(name)
        sys.stdout.flush()
    if failed:
        print("FAILED: " + ", ".join(failed), file=sys.stderr)
        return 1
    print("python_static_checks_ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
