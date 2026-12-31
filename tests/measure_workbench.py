"""Opt-in macOS workbench timings. See docs/development/workbench-timing.md."""

from __future__ import annotations

import argparse
from collections import defaultdict
from contextlib import redirect_stdout
import json
from math import ceil
import os
from pathlib import Path
import platform
import shutil
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

from macos_fixture_policy import launch_fixture
from swift_build import ROOT, compile_swift, compiler, instrument_core


def build(directory: Path) -> Path:
    command = [*compiler(), "-O"]
    flags, objects = instrument_core(directory, command, [], fixture_session=False)
    fixtures = ROOT / "tests/fixtures/swift"
    binary = directory / "measure"
    compile_swift([
        *command, *flags, "-parse-as-library", fixtures / "InMemoryDefaults.swift",
        fixtures / "TrainerBackendFixture.swift", ROOT / "tests/dev/WorkbenchTiming.swift", *objects, "-o", binary,
    ])
    for language in ("en", "zh-CN"):
        folder = f"{language}.lproj"
        (directory / folder).mkdir()
        shutil.copyfile(ROOT / "Resources/Localization" / folder / "Host.strings", directory / folder / "Host.strings")
    return binary


def sample(binary: Path, language: str, packs: list[str]) -> list[dict]:
    # Never let a real pending restore, saved preference or log affect a sample.
    with TemporaryDirectory(prefix="workbench-home-") as home:
        temporary = Path(home) / "tmp"
        temporary.mkdir()
        with redirect_stdout(sys.stderr):
            result = launch_fixture(
                [str(binary), language, *packs], journey="native.workbench_timing", provisional=True,
                cwd=home, env=dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TMPDIR=str(temporary)),
                capture_output=True, text=True,
            )
        if result.stderr:
            print(result.stderr, file=sys.stderr, end="")
        if result.returncode:
            raise SystemExit(f"Workbench process exited with status {result.returncode}.")
        return json.loads(result.stdout)


def summarize(samples: list[list[dict]]) -> list[dict]:
    groups = defaultdict(list)
    for rows in samples:
        for row in rows:
            if "main_max_ms" in row:
                groups[row["id"], row["kind"]].append(row)
    summary = []
    for (module, kind), rows in groups.items():
        worst = sorted(row["main_max_ms"] for row in rows)
        result = {
            "id": module, "kind": kind, "n": len(rows),
            "sync_median_ms": median(row["sync_ms"] for row in rows),
            "main_cpu_median_ms": median(row["main_cpu_ms"] for row in rows),
            "worst_gap_median_ms": median(worst), "worst_gap_p95_ms": worst[ceil(len(worst) * 0.95) - 1],
            "worst_gap_max_ms": worst[-1],
        }
        if "selected" in rows[0]:
            result["selected_count"] = sum(row["selected"] for row in rows)
            result["scroll_gap_max_ms"] = max((row["scroll_max_ms"] for row in rows if "scroll_max_ms" in row), default=None)
        if "retained_viewport" in rows[0]:
            result["retained_count"] = sum(row["retained_viewport"] for row in rows)
        summary.append(result)
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Measure isolated workbench page transitions on macOS and write JSON to stdout.")
    parser.add_argument("packs", nargs="+", type=Path, help="Signed pack directories in page order")
    parser.add_argument("--language", choices=["en", "zh-CN", "both"], default="en")
    parser.add_argument("--samples", type=int, default=3, help="Fresh processes per language (default 3)")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("This measurement needs AppKit on macOS.")
    if args.samples < 1:
        parser.error("--samples must be positive")
    for pack in args.packs:
        if not pack.is_dir() or pack.is_symlink():
            parser.error(f"Expected a pack directory, got {pack}")
    packs = [str(pack.absolute()) for pack in args.packs]
    languages = ["en", "zh-CN"] if args.language == "both" else [args.language]
    measurements = {}
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    changes = subprocess.check_output([
        "git", "status", "--porcelain", "--", "Sources/Core", "Resources/Localization",
        "tests/fixtures/swift", "tests/dev/WorkbenchTiming.swift", "tests/swift_build.py", "tests/measure_workbench.py",
    ], cwd=ROOT)
    swift = subprocess.check_output([compiler()[0], "--version"], stderr=subprocess.PIPE, text=True).splitlines()[0]
    inventory = None
    with TemporaryDirectory(prefix="workbench-build-") as build_dir:
        binary = build(Path(build_dir))
        for language in languages:
            runs = []
            for _ in range(args.samples):
                rows = sample(binary, language, packs)
                verified = [(row["id"], row["manifest_digest"]) for row in rows if row["kind"] == "prepare"]
                if inventory is not None and inventory != verified:
                    raise SystemExit("Pack inputs changed between samples. Repeat with a fixed set of packs.")
                inventory = verified
                runs.append(rows)
            measurements[language] = {"summary": summarize(runs), "samples": runs}
    print(json.dumps({
        "revision": revision, "modified": bool(changes), "swift": swift,
        "macos": platform.mac_ver()[0], "arch": platform.machine(),
        "measurements": measurements,
    }, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
