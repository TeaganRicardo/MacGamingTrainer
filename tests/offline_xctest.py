"""Run application-owned Swift contracts as SwiftPM-discovered XCTest cases."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

from swift_fixture_layout import SWIFT_PACKAGE_NAME, SwiftModule
from swiftpm_offline_fixture import _driver, _graph_root, _stage, _support_flags, _swift_strings, _target, _write


SUITE = "FixtureContracts"
TARGET = "OfflineFixtureTests"


def _graph_signature(
    profile: str, swift: Path, sdk: str, developer_dir: str, modules: Sequence[SwiftModule],
    test_sources: Sequence[Path], support_flags: Sequence[str],
) -> str:
    def fingerprints(sources: Sequence[Path]) -> list[tuple[str, str]]:
        return [(source.name, hashlib.sha256(source.read_bytes()).hexdigest()) for source in sources]

    graph = [
        str(swift), sdk, developer_dir, sys.platform, profile,
        [(module.name, module.dependencies, fingerprints(module.sources)) for module in modules],
        fingerprints(test_sources), list(support_flags),
    ]
    return hashlib.sha256(json.dumps(graph).encode()).hexdigest()[:20]


def run_offline_xctest(
    profile: str, *, test_sources: Sequence[Path], methods: Sequence[str],
    modules: Sequence[SwiftModule] = (), inputs: Mapping[str, Path] | None = None,
    swiftc: str | None = None, cwd: Path | None = None, support_flags: Sequence[str] = (),
) -> None:
    """Stage selected sources, then run the named cases in a real test target."""
    if not methods:
        raise ValueError("Specify the XCTest methods to run")
    swift, env, sdk = _driver(swiftc)
    env.update({f"MGT_XCTEST_{key}": str(path.resolve()) for key, path in (inputs or {}).items()})
    # The lease covers staging through execution. Only the same complete
    # graph may reuse its staged directory; SwiftPM owns the build artifacts.
    signature = _graph_signature(profile, swift, sdk, env.get("DEVELOPER_DIR", ""),
                                 modules, test_sources, support_flags)
    with _graph_root("xctest-" + signature, private=any(m.private for m in modules)) as root:
        package = root / SWIFT_PACKAGE_NAME
        package.mkdir(exist_ok=True)
        names, targets = [], []
        for module in modules:
            files = _stage(package / module.name, module.sources)
            targets.append(_target(module.name, module.dependencies, files, _support_flags(support_flags)))
            names.append(module.name)
        files = _stage(package / TARGET, test_sources, names)
        targets.append(
            f'.testTarget(name: "{TARGET}", dependencies: {_swift_strings(names)}, '
            f'path: "{TARGET}", sources: {_swift_strings(files)})'
        )
        platform = ""
        if sdk:
            info = json.loads(subprocess.check_output(
                [str(swift.with_name("swiftc")), "-print-target-info"], env=env,
            ))
            match = re.search(r"apple-macosx([\d.]+)", info["target"]["triple"])
            if match:
                platform = f'platforms: [.macOS("{match[1]}")], '
        manifest = ("// swift-tools-version: 6.1\nimport PackageDescription\n"
                    f'let package = Package(name: "{SWIFT_PACKAGE_NAME}", {platform}'
                    f'targets: [{", ".join(targets)}], swiftLanguageModes: [.v5])\n')
        _write(package / "Package.swift", manifest.encode())
        selector = f"{SUITE}/(" + "|".join(re.escape(method) for method in methods) + ")$"
        command = [str(swift), "test", "--build-system", "native", "--package-path", str(package),
                   "--scratch-path", str(root / "build"), "--manifest-cache", "none",
                   "--filter", selector]
        if sdk:
            command += ["--sdk", sdk]
        result = subprocess.run(command, env=env, cwd=cwd, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        # XCTest selection can exit successfully when it discovers no cases.
        for method in methods:
            if not re.search(r"Test Case '[^'\n]*\b" + re.escape(method) + r"\]?' passed", result.stdout):
                raise RuntimeError(f"XCTest did not report a passing {SUITE}.{method}")
