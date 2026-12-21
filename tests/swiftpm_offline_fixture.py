"""Compile offline fixture executables in a private native SwiftPM graph.

The existing driver owns the fixture sources, resources, and runtime. Only the
build graph is shared: matching indexed libraries are staged into a stable
package, and SwiftPM owns compiler artifacts and incremental invalidation.
"""
from __future__ import annotations

from collections.abc import Iterable, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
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


def _swift_strings(strings: Sequence[str]) -> str:
    # These values are source names, Swift arguments, or module identifiers,
    # never shell snippets. Escape Swift interpolation and control characters.
    def quote(value: str) -> str:
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t") + '"'
    return "[" + ", ".join(quote(s) for s in strings) + "]"


def _target(name: str, dependencies: Sequence[str], files: Sequence[str], flags: Sequence[str], *,
            executable: bool = False) -> str:
    settings = []
    linker = []
    arguments = iter(str(flag) for flag in flags)
    for argument in arguments:
        if argument == "-Xlinker":
            linker.append(next(arguments))
        else:
            settings.append(argument)
    link_settings = f", linkerSettings: [.unsafeFlags({_swift_strings(linker)})]" if linker else ""
    kind = "executableTarget" if executable else "target"
    target_name = _swift_strings([name])[1:-1]
    return (
        f".{kind}(name: {target_name}, dependencies: {_swift_strings(dependencies)}, "
        f"path: {target_name}, sources: {_swift_strings(files)}, "
        f"swiftSettings: [.unsafeFlags({_swift_strings(settings)})]{link_settings})"
    )


def _write(path: Path, data: bytes) -> None:
    # Retain input mtimes when another fixture has exactly the same module.
    if not path.is_file() or path.read_bytes() != data:
        path.write_bytes(data)


def _stage(folder: Path, sources: Sequence[Path], imports: Sequence[str] = ()) -> list[str]:
    return _stage_contents(folder, ((source.name, source.read_bytes()) for source in sources), imports)


def _stage_contents(folder: Path, sources: Iterable[tuple[str, bytes]], imports: Sequence[str] = ()) -> list[str]:
    folder.mkdir(exist_ok=True)
    prelude = "".join(f"@testable import {module}\n" for module in imports).encode()
    names = []
    for basename, contents in sources:
        name = basename
        count = 0
        while name in names:
            count += 1
            name = f"{count}_{basename}"
        names.append(name)
        _write(folder / name, prelude + contents)
    for obsolete in folder.glob("*.swift"):
        if obsolete.name not in names:
            obsolete.unlink()
    return names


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


def _package_platform(swift: Path, env: dict[str, str], sdk: str) -> str:
    if sdk:
        # Match the host deployment of the original standalone compiler.
        info = json.loads(subprocess.check_output([str(swift.with_name("swiftc")), "-print-target-info"], env=env))
        match = re.search(r"apple-macosx([\d.]+)", info["target"]["triple"])
        if match:
            return f'platforms: [.macOS("{match[1]}")], '
    return ""


def _fixture_target(profile: str, slot: int = 0) -> str:
    # Distinct fixtures can use the same support target without evicting each
    # other's staged sources and compiled runner. The published names stay put.
    key = hashlib.sha256(json.dumps([profile, slot]).encode()).hexdigest()[:16]
    return RUNNER + key


def _build_graph(
    swift: Path, env: dict[str, str], sdk: str, package: Path, scratch: Path,
    targets: Sequence[str], products: Sequence[str], *, cwd: Path | None,
) -> Path:
    platform = _package_platform(swift, env, sdk)
    declarations = ", ".join(f'.executable(name: "{name}", targets: ["{name}"])' for name in products)
    manifest = ("// swift-tools-version: 6.1\nimport PackageDescription\n"
                f'let package = Package(name: "{SWIFT_PACKAGE_NAME}", {platform}'
                f'products: [{declarations}], targets: [{", ".join(targets)}], swiftLanguageModes: [.v5])\n')
    _write(package / "Package.swift", manifest.encode())
    # Keep WMO on the native builder, which does not require per-file .d outputs.
    # This generated manifest is static; all graph changes change its bytes.
    command = [str(swift), "build", "--build-system", "native", "--package-path", str(package),
               "--scratch-path", str(scratch), "--manifest-cache", "local",
               "--configuration", "debug", "--disable-index-store"]
    if sdk:
        command += ["--sdk", sdk]
    selection = ["--product", products[0]] if len(products) == 1 else []
    subprocess.run([*command, *selection], check=True, env=env, cwd=cwd)
    return Path(subprocess.check_output([*command, "--show-bin-path"], env=env, cwd=cwd, text=True).strip())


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
        package = root / SWIFT_PACKAGE_NAME
        package.mkdir(exist_ok=True)
        targets = [
            _target(name, imports, _stage_contents(package / name, sources), flags)
            for name, (imports, sources, flags) in libraries.items()
        ]
        targets += [
            _target(name, imports, _stage_contents(package / name, sources, imports), flags, executable=True)
            for name, imports, sources, flags, _ in runners
        ]
        output_root = _build_graph(swift, env, sdk, package, root / "build", targets, names, cwd=cwd)
        for name, _, _, _, output in runners:
            shutil.copy2(output_root / name, output)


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
        with _graph_root(signature, private=private) as root:
            package = root / SWIFT_PACKAGE_NAME
            package.mkdir(exist_ok=True)
            names = []
            targets = []
            for module in library:
                staged = _stage(package / module.name, module.sources)
                targets.append(_target(module.name, module.dependencies, staged, library_flags))
                names.append(module.name)
            runner = _fixture_target(profile)
            staged = _stage(package / runner, harness_sources, names)
            targets.append(_target(runner, names, staged, _runner_flags(flags, len(staged)), executable=True))
            output_root = _build_graph(swift, env, sdk, package, root / "build", targets, [runner], cwd=cwd)
            if diagnostic_fixture is not None:
                # A deliberately rejected Swift call is not an executable
                # target. Check it against the exact SwiftPM-built API.
                verifier_flags = ["-Xfrontend", "-verify"]
                if sdk:
                    # The mounted macOS API produces external declaration notes.
                    verifier_flags += ["-Xfrontend", "-verify-ignore-unrelated"]
                # SwiftPM derives the package identity from the lowercased
                # package directory, not the display name in the manifest.
                subprocess.run([
                    str(swift.with_name("swiftc")), *(["-sdk", sdk] if sdk else ()),
                    "-package-name", package.name.lower(), "-typecheck", *verifier_flags,
                    "-I", str(output_root / "Modules"), str(diagnostic_fixture),
                ], check=True, env=env, cwd=cwd)
            output = Path(output)
            shutil.copy2(output_root / runner, output)
        for resource in resources:
            destination = output.parent / "Modules" / resource["moduleID"] / resource["destination"]
            destination.parent.mkdir(parents=True, exist_ok=True)
            source = Path(resource["source"])
            if not destination.exists() or not source.samefile(destination):
                shutil.copy2(source, destination)
    return output
