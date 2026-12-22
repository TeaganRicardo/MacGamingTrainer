"""Compile offline fixture executables in a private native SwiftPM graph.

The existing driver owns the fixture sources, resources, and runtime. Only the
build graph is shared: matching indexed libraries are staged into a stable
package, and SwiftPM owns compiler artifacts and incremental invalidation.
"""
from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
import json
import os
from pathlib import Path
import shutil
import signal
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

CORE_CACHE = ROOT / ".build" / "offline-fixtures"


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


def _fixture_command(swift: Path, *arguments: str) -> list[str]:
    linux_headers = ["-I", str(ROOT / "Native/LinuxWorker")] if sys.platform == "linux" else []
    return [str(swift), *linux_headers, str(ROOT / "tests/swiftpm_fixture_builder.swift"), *arguments]


def _module_input(module: SwiftModule) -> dict[str, object]:
    return {"name": module.name, "dependencies": module.dependencies,
            "sources": tuple(map(str, module.sources)), "isPrivate": module.private}


def fixture_cache_enabled(env: Mapping[str, str]) -> bool:
    return env.get("MGT_SWIFT_TEST_CACHE", "1").strip().lower() not in {"0", "false", "no", "off"}


def _fixture_recipe(profile: str, swift: Path, env: Mapping[str, str], sdk: str, kind: str,
                    **fields: object) -> dict[str, object]:
    return {
        "kind": kind, "profile": profile, "swift": str(swift), "sdk": sdk,
        "developerDirectory": env.get("DEVELOPER_DIR", ""), "platform": sys.platform,
        "packageName": SWIFT_PACKAGE_NAME, "cache": str(CORE_CACHE),
        "cacheEnabled": fixture_cache_enabled(env),
        "forcePrivate": False, "modules": [], "sources": [], "flags": [], "methods": [], "executables": [],
        **fields,
    }


def _run_recipe(swift: Path, env: Mapping[str, str], recipe: Mapping[str, object], *,
                capture: bool = False, timeout: float | None = None) -> subprocess.CompletedProcess[str]:
    command, request = _fixture_command(swift), json.dumps(recipe)
    stdout = subprocess.PIPE if capture else None
    stderr = subprocess.STDOUT if capture else None
    if timeout is None:
        return subprocess.run(command, input=request, env=env, text=True, check=not capture,
                              stdout=stdout, stderr=stderr)
    # The native fixture driver deliberately leaves its compiler children in
    # its group. Give a bounded build its own group so expiration retires it.
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=stdout, stderr=stderr,
                          env=env, text=True, start_new_session=True) as process:
        try:
            output, errors = process.communicate(request, timeout=timeout)
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.communicate()
            raise
        result = subprocess.CompletedProcess(command, process.returncode, output, errors)
        if not capture:
            result.check_returncode()
        return result


@dataclass(frozen=True)
class OfflineExecutable:
    output: Path
    sources: Sequence[Path]
    modules: Sequence[SwiftModule] = ()
    flags: Sequence[str] = ("-parse-as-library",)


def build_offline_executables(
    profile: str, executables: Sequence[OfflineExecutable], *, swiftc: str | None = None, cwd: Path | None = None,
    timeout: float | None = None,
) -> None:
    """Build one SwiftPM graph for fixtures that already wait for all products."""
    if not executables:
        raise ValueError("Specify the offline executable products to build")
    swift, env, sdk = _driver(swiftc)

    recipe = _fixture_recipe(profile, swift, env, sdk, "batch", workingDirectory=str(cwd) if cwd else None,
                             executables=[{"output": str(spec.output), "sources": tuple(map(str, spec.sources)),
                                           "modules": [_module_input(m) for m in spec.modules],
                                           "flags": tuple(map(str, spec.flags))} for spec in executables])
    _run_recipe(swift, env, recipe, timeout=timeout)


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
        # Do not retain alternate checkout contents in the checkout-wide fixture cache.
        output = Path(output)
        recipe = _fixture_recipe(profile, swift, env, sdk, "single", output=str(output),
                                 modules=[_module_input(module) for module in library],
                                 sources=tuple(map(str, harness_sources)), flags=tuple(map(str, flags)),
                                 supportFlags=tuple(map(str, support_flags)) if support_flags is not None else None,
                                 workingDirectory=str(cwd) if cwd else None,
                                 diagnostic=str(diagnostic_fixture) if diagnostic_fixture else None,
                                 forcePrivate=private or Path(checkout).resolve() != ROOT.resolve())
        _run_recipe(swift, env, recipe)
        for resource in resources:
            destination = output.parent / "Modules" / resource["moduleID"] / resource["destination"]
            destination.parent.mkdir(parents=True, exist_ok=True)
            source = Path(resource["source"])
            if not destination.exists() or not source.samefile(destination):
                shutil.copy2(source, destination)
    return output
