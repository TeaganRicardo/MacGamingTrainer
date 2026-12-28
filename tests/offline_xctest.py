"""Run or build application-owned Swift contracts as SwiftPM-discovered XCTest cases."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from pathlib import Path

from swift_fixture_layout import SwiftModule
from swiftpm_offline_fixture import _driver, _fixture_recipe, _module_input, _run_recipe


def run_offline_xctest(
    profile: str, *, test_sources: Sequence[Path], methods: Sequence[str],
    modules: Sequence[SwiftModule] = (), inputs: Mapping[str, Path] | None = None,
    swiftc: str | None = None, cwd: Path | None = None, support_flags: Sequence[str] = (),
    test_class: str = "FixtureContracts",
) -> None:
    """Stage selected sources, then run the named cases in a real test target."""
    if not methods:
        raise ValueError("Specify the XCTest methods to run")
    swift, env, sdk = _driver(swiftc)
    env.update({f"MGT_XCTEST_{key}": str(path.resolve()) for key, path in (inputs or {}).items()})
    extra: dict[str, object] = {}
    if test_class != "FixtureContracts":
        extra["testClass"] = test_class
    recipe = _fixture_recipe(profile, swift, env, sdk, "xctest", sources=tuple(map(str, test_sources)),
                             modules=[_module_input(module) for module in modules], methods=methods,
                             flags=tuple(map(str, support_flags)), workingDirectory=str(cwd) if cwd else None,
                             **extra)
    result = _run_recipe(swift, env, recipe, capture=True)
    print(result.stdout, end="", flush=True)
    if result.returncode == 86:
        summary = result.stdout.rstrip().split("\n")[-1]
        if summary.startswith(f"XCTest did not report a passing {test_class}."):
            raise RuntimeError(summary)
    result.check_returncode()


def build_offline_xctest(
    profile: str, *, test_sources: Sequence[Path],
    modules: Sequence[SwiftModule] = (),
    swiftc: str | None = None, cwd: Path | None = None, support_flags: Sequence[str] = (),
) -> Path:
    """Build a cached SwiftPM XCTest bundle or executable for watchdog-owned execution."""
    swift, env, sdk = _driver(swiftc)
    recipe = _fixture_recipe(profile, swift, env, sdk, "xctest-build", sources=tuple(map(str, test_sources)),
                             modules=[_module_input(module) for module in modules],
                             flags=tuple(map(str, support_flags)), workingDirectory=str(cwd) if cwd else None)
    result = _run_recipe(swift, env, recipe, capture=True)
    if result.returncode != 0:
        print(result.stdout, end="", flush=True)
        result.check_returncode()
    lines = [line for line in result.stdout.splitlines() if line.strip()]
    if not lines:
        raise RuntimeError(f"Offline XCTest build did not return a test artifact path for {profile}")
    return Path(lines[-1])
