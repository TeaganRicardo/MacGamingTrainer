"""Compile a single XCTest bundle or corelibs-xctest executable per contract suite."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from swift_build import ROOT, compiler, compile_swift, core_inputs, importing


def xctest_command(artifact: Path, selector: str) -> list[str]:
    if sys.platform == "darwin":
        return ["xcrun", "xctest", "-XCTest", selector, str(artifact)]
    return [str(artifact), selector]


def build_offline_xctest(
    profile: str, *, test_sources: Sequence[Path], output_directory: Path,
    core: bool = False, swiftc: str | None = None, cwd: Path = ROOT,
    support_flags: Sequence[str | Path] = (), test_class: str = "FixtureContracts",
) -> Path:
    """Keep the output alive for watchdogs which must own the test process."""
    started = time.monotonic()
    output_directory.mkdir(parents=True, exist_ok=True)
    command = [*compiler(swiftc), "-module-name", "OfflineFixtureTests", *support_flags]
    objects = []
    with tempfile.TemporaryDirectory(prefix="mgt-xctest-") as tmp:
        folder = Path(tmp)
        if core:
            flags, objects = core_inputs(swiftc)
            command += flags
            test_sources = importing(folder, test_sources, "TrainerCore")
        else:
            command += ["-package-name", "MacGamingTrainer"]
        if sys.platform == "darwin":
            artifact = output_directory.resolve() / "OfflineFixtureTests.xctest"
            binary = artifact / "Contents/MacOS/OfflineFixtureTests"
            binary.parent.mkdir(parents=True)
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"], text=True)
            developer = Path(sdk.strip()) / "Developer"
            frameworks, libraries = str(developer / "Library/Frameworks"), str(developer / "usr/lib")
            command += ["-parse-as-library", "-Xlinker", "-bundle", "-F", frameworks, "-I", libraries,
                        "-L", libraries, "-Xlinker", "-rpath", "-Xlinker", frameworks]
        else:
            artifact = binary = output_directory.resolve() / "OfflineFixtureTests"
            # corelibs-xctest requires an explicit XCTMain. Register the suite's
            # synchronous and async cases, including new cases absent from a filter.
            entries = []
            for source in test_sources:
                for name, asynchronous in re.findall(r"\bfunc\s+(test\w+)\s*\(\s*\)\s*(async\b)?", source.read_text()):
                    method = f"{test_class}.{name}"
                    entries.append(f'("{name}", {f"asyncTest({method})" if asynchronous else method})')
            if not entries:
                raise ValueError(f"No XCTest cases in {profile}")
            main = folder / "main.swift"
            main.write_text("import XCTest\nXCTMain([testCase([\n" + ",\n".join(entries) + "\n])])\n")
            command += [main]
        compile_swift([*command, *test_sources, *objects, "-o", binary], cwd=cwd)
    print(f"Swift XCTest build {profile} {time.monotonic() - started:.2f}s", flush=True)
    return artifact


def run_offline_xctest(
    profile: str, *, test_sources: Sequence[Path], methods: Sequence[str] | None = None,
    core: bool = False, inputs: Mapping[str, Path] | None = None,
    swiftc: str | None = None, cwd: Path = ROOT, support_flags: Sequence[str | Path] = (),
    test_class: str = "FixtureContracts",
) -> None:
    if methods is not None and not methods:
        raise ValueError("Specify the XCTest methods to run")
    env = dict(os.environ)
    env.update({f"MGT_XCTEST_{key}": str(path.resolve()) for key, path in (inputs or {}).items()})
    with tempfile.TemporaryDirectory(prefix="mgt-xctest-suite-") as temporary:
        artifact = build_offline_xctest(profile, test_sources=test_sources, output_directory=Path(temporary),
                                        core=core, swiftc=swiftc, cwd=cwd, support_flags=support_flags, test_class=test_class)
        name = f"OfflineFixtureTests.{test_class}"
        selector = ",".join(f"{name}/{m}" for m in methods) if methods else name
        result = subprocess.run(xctest_command(artifact, selector), cwd=cwd, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end="", flush=True)
        result.check_returncode()
        passed = set(re.findall(rf"Test Case '[^'\n]*\b{re.escape(test_class)}[. ](test\w+)\]?' passed", result.stdout))
        missing = set(methods or ()) - passed
        if missing or not passed:
            method = min(missing) if missing else "<any test>"
            raise RuntimeError(f"XCTest did not report a passing {test_class}.{method}")
