"""Opt-in Reference worker timing, never a CI threshold. See docs/development/worker-loop.md."""

import argparse
import json
from math import ceil
import os
from pathlib import Path
import platform
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

from reference_module_project import ROOT, create_swift_project
from headless_backend_fixture import run as headless
from swift_worker_cache_fixture import native_tool, exercise, with_gold_increment, with_reply_probe


def summary(values):
    return {
        "n": len(values),
        "first": values[0],
        "p50": median(values),
        "p95": sorted(values)[ceil(0.95 * len(values)) - 1],
        "samples": values,
    }


def measure(project, samples, clean_samples):
    module = create_swift_project(project)
    worker = project / "reference-worker"
    adapter = module / "worker/ReferenceWorker.swift"
    wire = project / "Sources/Core/Runtime/BackendWire.swift"
    original, interface = adapter.read_text(), wire.read_text()
    # Make an accidental Host or sibling compile observable.
    (project / "Sources/App.swift").write_text('#error("Host compiled")')
    sibling = project / "Modules/other/worker"
    sibling.mkdir(parents=True)
    (sibling / "Unused.swift").write_text('#error("sibling compiled")')
    groups = {}
    for label in ("bootstrap_cold", "bootstrap_warm"):
        start = perf_counter()
        result = subprocess.check_output(["bash", project / "Tools/BuildSupport/run.sh", "--tool-path"], text=True)
        groups[label] = [{"cli_wall": perf_counter() - start}]
        assert Path(result.strip()).is_file()

    def build(group, *, clean=False):
        start = perf_counter()
        report = json.loads(native_tool(project, "build-fixture-worker", worker, clean=clean).stdout)
        elapsed = perf_counter() - start
        names = sorted(Path(name).name for name in report["compiled"])
        assert report["linked"] == (group != "noop")
        assert report["action"] == {"clean": "cold", "noop": "no-op"}.get(group, "incremental")
        if group == "clean":
            assert {adapter.name, wire.name, "WorkerRouter.swift"} <= set(names)
        elif group == "noop":
            assert not names
        elif group == "module":
            assert names == [adapter.name]
        else:
            assert {wire.name, "WorkerRouter.swift"} <= set(names)
        groups.setdefault(group, []).append(
            {
                "compiled": names,
                "compile": report["compile_seconds"],
                "link": report["link_seconds"],
                "published": report["runnable_seconds"],
                "cli_wall": elapsed,
            }
        )

    for _ in range(clean_samples):
        build("clean", clean=True)
    for _ in range(samples):
        result = headless(
            project.parent, "--implementation", "swift", "--worker", str(worker), "--scenario", "reference-smoke"
        )
        assert result["cleanShutdown"] and result["steps"][-1]["reply"]["result"]["gold"] == 42
        groups.setdefault("offline", []).append(
            {
                # Preserve the benchmark's existing report schema.
                "startup_through_hello": result["startupThroughHelloMs"] / 1000,
                "hello_exchange": result["steps"][0]["elapsedMs"] / 1000,
                "warm_case": result["warmMs"] / 1000,
            }
        )
    for _ in range(clean_samples):
        start = perf_counter()
        native_tool(project, "build-swift-worker", project / "optimized")
        groups.setdefault("optimized", []).append({"cli_wall": perf_counter() - start})
        assert exercise(project, "optimized") == exercise(project)
    for _ in range(samples):
        build("noop")
    for n in range(1, samples + 1):
        adapter.write_text(with_gold_increment(original, n))
        build("module")
        assert exercise(project)[-1]["result"]["gold"] == 17 + n
    for n in range(1, samples + 1):
        # Give each field a new defaulted label so callers have to recompile.
        wire.write_text(with_reply_probe(interface, n))
        build("shared")
        assert all(row["workerBuildProbe"] == n for row in exercise(project))
    return {
        group: {
            field: [row[field] for row in rows] if field == "compiled" else summary([row[field] for row in rows])
            for field in rows[0]
        }
        for group, rows in groups.items()
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--clean-samples", type=int, default=3)
    args = parser.parse_args()
    if min(args.samples, args.clean_samples) < 1 or not __debug__:
        parser.error("use positive counts and enable Python assertions")
    with TemporaryDirectory(prefix="mgt-loop-") as temp:
        print(
            json.dumps(
                {
                    "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                    "platform": platform.platform(),
                    "cpus": os.cpu_count(),
                    "python": sys.version,
                    "swift": subprocess.check_output(["swiftc", "--version"], text=True).strip(),
                    "seconds": measure(Path(temp).resolve() / "project", args.samples, args.clean_samples),
                },
                indent=2,
            )
        )


if __name__ == "__main__":
    main()
