"""Compile offline fixture executables in a private native SwiftPM graph.

The existing driver owns the fixture sources, resources, and runtime. Only the
build graph is shared: matching indexed libraries are staged into a stable
package, and SwiftPM owns compiler artifacts and incremental invalidation.
"""
from __future__ import annotations

from collections.abc import Mapping, Sequence
from base64 import b64encode
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from swift_fixture_layout import (
    ROOT,
    SWIFT_PACKAGE_NAME,
    SwiftModule,
    _harness_layout_and_resources,
    _patch_modules,
    resolve_swiftc,
)

RUNNER = "TrainerTestHarness"
CORE_CACHE = ROOT / ".build" / "offline-fixtures"
WHOLE_MODULE = ("-whole-module-optimization", "-num-threads", str(max(1, min(os.cpu_count() or 4, 8))))


def _driver(swiftc: str | None) -> tuple[Path, dict[str, str], str]:
    env = dict(os.environ)
    compiler = resolve_swiftc(swiftc)
    # Keep the same installation even when the driver was selected explicitly.
    swift = Path(compiler).absolute().with_name("swift")
    if not swift.is_file():
        raise FileNotFoundError(f"No swift package driver beside {compiler}")
    sdk = ""
    if sys.platform == "darwin":
        sdk = env.get("SDKROOT", "")
        if not sdk or sdk.startswith("/Library/Developer/CommandLineTools/"):
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        env["SDKROOT"] = sdk
    return swift, env, sdk


def _support_flags(flags: Sequence[str]) -> tuple[str, ...]:
    remaining = iter(flags)
    kept = []
    for flag in remaining:
        if flag in {"-num-threads", "-package-name", "-module-name"}:
            next(remaining, None)
        elif flag not in {"-parse-as-library", "-whole-module-optimization", "-enable-testing"}:
            kept.append(flag)
    return ("-parse-as-library", *WHOLE_MODULE, "-enable-testing", *kept)


def _runner_flags(flags: Sequence[str], count: int) -> tuple[str, ...]:
    base = tuple(flag for flag in flags if flag != "-whole-module-optimization")
    return base + (WHOLE_MODULE if count > 1 else ())


def _target_plan(name: str, dependencies: Sequence[str], flags: Sequence[str], *,
                 sources: Sequence[Path] = (), snapshot: Sequence[tuple[str, bytes]] = (),
                 kind: str = "target", output: Path | None = None) -> dict[str, object]:
    return {
        "name": name, "dependencies": dependencies, "flags": tuple(map(str, flags)), "kind": kind,
        "sources": ([{"path": str(path)} for path in sources]
                    + [{"name": name, "bytes": b64encode(contents).decode("ascii")} for name, contents in snapshot]),
        "publishTo": str(output) if output is not None else None,
    }


def _native_graph(swift: Path, env: dict[str, str], sdk: str, root: Path,
                  targets: Sequence[Mapping[str, object]], *, cwd: Path | None = None,
                  filter: str | None = None, diagnostic: Path | None = None,
                  capture: bool = False) -> subprocess.CompletedProcess[str]:
    payload = {
        "swift": str(swift), "sdk": sdk, "workspace": str(root), "packageName": SWIFT_PACKAGE_NAME,
        "targets": targets, "filter": filter, "diagnostic": str(diagnostic) if diagnostic is not None else None,
        "workingDirectory": str(cwd) if cwd is not None else None,
    }
    return subprocess.run([str(swift), str(ROOT / "tests/swiftpm_fixture_builder.swift")],
                          input=json.dumps(payload), env=env, text=True, check=not capture,
                          stdout=subprocess.PIPE if capture else None,
                          stderr=subprocess.STDOUT if capture else None)


@contextmanager
def _graph_root(signature: str, *, private: bool):
    if private or os.environ.get("MGT_SWIFT_TEST_CACHE", "1").strip().lower() in {"0", "false", "no", "off"}:
        with tempfile.TemporaryDirectory(prefix="mgt-offline-swiftpm-") as case:
            yield Path(case)
        return
    root = CORE_CACHE / signature
    root.mkdir(parents=True, exist_ok=True)
    # Only source staging and publishing need serialization. SwiftPM, not this
    # lock, manages compiler artifacts; the caller exits with a private binary.
    with (root / ".stage.lock").open("a") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        yield root


def _fixture_target(profile: str, slot: int = 0) -> str:
    # Distinct fixtures can use the same support target without evicting each
    # other's staged sources and compiled runner. The published names stay put.
    key = hashlib.sha256(json.dumps([profile, slot]).encode()).hexdigest()[:16]
    return RUNNER + key


def _fixture_workspace_key(swift: Path, env: dict[str, str], sdk: str, primary, flags, profile: str) -> str:
    return hashlib.sha256(json.dumps([
        str(swift), env.get("DEVELOPER_DIR", ""), sdk, sys.platform,
        primary, list(map(str, flags)), "" if primary else profile,
    ]).encode()).hexdigest()[:20]


@dataclass(frozen=True)
class OfflineExecutable:
    output: Path
    sources: Sequence[Path]
    modules: Sequence[SwiftModule] = ()
    flags: Sequence[str] = ("-parse-as-library",)


def build_offline_executables(
    profile: str, executables: Sequence[OfflineExecutable], *, swiftc: str | None = None, cwd: Path | None = None,
) -> None:
    """Build one SwiftPM graph for fixtures that already wait for all products."""
    if not executables:
        raise ValueError("Specify the offline executable products to build")
    swift, env, sdk = _driver(swiftc)

    def snapshot(sources):
        return tuple((source.name, source.read_bytes()) for source in sources)

    def fingerprint(sources):
        return [(name, hashlib.sha256(content).hexdigest()) for name, content in sources]

    libraries, runners = {}, []
    support_workspaces = set()
    private = False
    names = [_fixture_target(profile, slot=index) for index in range(1, len(executables) + 1)]
    for name, spec in zip(names, executables):
        imports = tuple(module.name for module in spec.modules)
        library_flags = tuple(map(str, _support_flags(spec.flags)))
        if spec.modules:
            primary = spec.modules[0]
            support_workspaces.add(_fixture_workspace_key(
                swift, env, sdk, [[primary.name, primary.dependencies, [p.name for p in primary.sources]]],
                library_flags, profile,
            ))
        for module in spec.modules:
            private = private or module.private
            if module.name in names:
                raise ValueError(f"fixture support name is reserved: {module.name}")
            library = (tuple(module.dependencies), snapshot(module.sources), library_flags)
            if libraries.setdefault(module.name, library) != library:
                raise ValueError(f"incompatible support module in fixture batch: {module.name}")
        sources = snapshot(spec.sources)
        runners.append((name, imports, sources, tuple(map(str, _runner_flags(spec.flags, len(sources)))), spec.output))

    # A compatible primary support target has the same staged location as a
    # standalone fixture. SwiftPM can reuse that module's compiled objects.
    if len(support_workspaces) == 1:
        key = next(iter(support_workspaces))
    else:
        # For a separate workspace, hash the exact bytes staged under its lease.
        identity = [
            profile, str(swift), env.get("DEVELOPER_DIR", ""), sdk, sys.platform,
            [(name, imports, fingerprint(sources), flags) for name, (imports, sources, flags) in libraries.items()],
            [(name, imports, fingerprint(sources), flags) for name, imports, sources, flags, _ in runners],
        ]
        key = "batch-" + hashlib.sha256(json.dumps(identity).encode()).hexdigest()[:20]
    with _graph_root(key, private=private) as root:
        targets = [_target_plan(name, imports, flags, snapshot=sources)
                   for name, (imports, sources, flags) in libraries.items()]
        targets += [_target_plan(name, imports, flags, snapshot=sources, kind="executableTarget", output=output)
                    for name, imports, sources, flags, output in runners]
        _native_graph(swift, env, sdk, root, targets, cwd=cwd)


def build_offline_fixture(
    profile: str,
    *,
    harness_sources: Sequence[Path],
    output: Path,
    games: Sequence[str] = (),
    checkout: Path = ROOT,
    modules: Sequence[SwiftModule] | None = None,
    patched: Mapping[Path, Path] | None = None,
    instrumentation: Mapping[str, Sequence[Path]] | None = None,
    diagnostic_fixture: Path | None = None,
    private: bool = False,
    flags: Sequence[str] = ("-parse-as-library",),
    support_flags: Sequence[str] | None = None,
    swiftc: str | None = None,
    cwd: Path | None = None,
) -> Path:
    """Build an offline executable and place it at the driver's original path."""
    swift, env, sdk = _driver(swiftc)
    if modules is not None and games:
        raise ValueError("explicit fixture modules replace the game layout")
    with tempfile.TemporaryDirectory(prefix="mgt-offline-swift-layout-") as tmp:
        if modules is None:
            library, resources = _harness_layout_and_resources(games, Path(tmp), checkout=checkout)
        else:
            library, resources = tuple(modules), []
        if patched or instrumentation:
            library = _patch_modules(library, patched or {}, instrumentation or {})
        # Do not retain patched support or alternate checkout contents in the
        # checkout-wide fixture cache.
        private = private or Path(checkout).resolve() != ROOT.resolve() or any(m.private for m in library)
        library_flags = _support_flags(flags if support_flags is None else support_flags)
        signature = _fixture_workspace_key(
            swift, env, sdk, [[m.name, m.dependencies, [s.name for s in m.sources]] for m in library[:1]],
            library_flags, profile,
        )
        output = Path(output)
        with _graph_root(signature, private=private) as root:
            targets = [_target_plan(module.name, module.dependencies, library_flags, sources=module.sources)
                       for module in library]
            targets.append(_target_plan(_fixture_target(profile), tuple(module.name for module in library),
                                    _runner_flags(flags, len(harness_sources)), sources=harness_sources,
                                    kind="executableTarget", output=output))
            _native_graph(swift, env, sdk, root, targets, diagnostic=diagnostic_fixture, cwd=cwd)
        for resource in resources:
            destination = output.parent / "Modules" / resource["moduleID"] / resource["destination"]
            destination.parent.mkdir(parents=True, exist_ok=True)
            source = Path(resource["source"])
            if not destination.exists() or not source.samefile(destination):
                shutil.copy2(source, destination)
    return output
