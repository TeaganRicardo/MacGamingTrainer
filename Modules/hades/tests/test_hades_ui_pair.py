"""One-off Hades workbench timing comparison. Never ship this test on main."""
MGT_PLATFORM = "macos"

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import sys
import tarfile
import tempfile

# Exact candidate heads as compiled by their respective App jobs.
PINS = {"A": "7b2a77db56cda6d6193cfb8ed2b79f4bb8585e19", "B": "a915e2ee38b767cecec98f47979e93181b8430c3"}
ORDERS = ("ABBA", "BAAB", "BAAB", "ABBA")
FEATURES = ("invincibility", "damageMultiplier", "gameSpeed")
HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FIXTURE = HERE / "fixtures" / "HadesWorkbenchPair.swift"
JOURNEY = "hades.workbench_pair"
BUDGET = {JOURNEY: 45.0}
WORKER = r'''
import json, sys, time
from pathlib import Path
root = Path(__file__).parent
for line in sys.stdin:
    req = json.loads(line)
    cmd = req["command"]
    data = {}
    if cmd == "set_feature":
        expected = json.loads((root / "edit.json").read_text())
        assert req["params"] == expected["params"], (req["params"], expected["params"])
        data = expected["reply"]
        held, release = root / "held", root / "release"
        assert not held.exists() and not release.exists()
        held.touch()
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(.001)
        assert release.exists()
        held.unlink()
        release.unlink()
        time.sleep(.020)
    else:
        assert cmd in {"hello", "status", "observe_status", "catalog", "reload_preferences"}, cmd
    print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": HOST_VERSION,
                      "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades", "ok": True,
                      "result": data}), flush=True)
'''


def git(*args, **kwargs):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, **kwargs)


def export(sha, dest):
    # CI uses a shallow checkout. Read the two exact refs, never branch tips;
    # git archive leaves the runner checkout and Git index untouched.
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("both compiled candidate SHAs must be pinned")
    try:
        git("cat-file", "-e", sha + "^{commit}", stderr=subprocess.DEVNULL)
    except subprocess.CalledProcessError:
        git("fetch", "--depth=1", "--no-tags", "--no-write-fetch-head", "origin", sha)
    actual = git("rev-parse", sha + "^{commit}", text=True, capture_output=True).stdout.strip()
    if actual != sha:
        raise ValueError("commit mismatch")
    dest.mkdir()
    with tempfile.TemporaryFile() as archive:
        git("archive", "--format=tar", sha, stdout=archive)
        archive.seek(0)
        with tarfile.open(fileobj=archive) as files:
            files.extractall(dest, filter="data")


def schedule():
    pair = 0
    for order in ORDERS:
        for i in (0, 2):
            for variant in order[i:i + 2]:
                yield pair, variant
            pair += 1


def summary(rows):
    result = {}
    expected = {(p, v, f, d) for p, v in schedule() for f in FEATURES for d in (0, 1)}
    if set(rows) != expected:
        raise ValueError("incomplete paired run")
    for feature in FEATURES:
        pairs = [(rows[p, "A", feature, d], rows[p, "B", feature, d])
                 for p in range(len(ORDERS) * 2) for d in (0, 1)]
        stats = {}
        for key in ("ui", "pending", "reply", "restore", "cpu", "probe", "raw"):
            a = [x[key] for x, _ in pairs]
            b = [y[key] for _, y in pairs]
            differences = [y - x for x, y in zip(a, b)]
            center = median(differences)
            stats[key] = [round(v, 3) for v in (
                median(a), median(b), center, median(abs(v - center) for v in differences)
            )]
        result[feature] = {"pairs": len(pairs), "ms": stats}
    return {"sha": PINS, "ack_ms": 20, "orders": ORDERS, "columns": ["A", "B", "paired_B-A", "paired_MAD"],
            "features": result}


def main():
    if sys.platform != "darwin" or len(set(PINS.values())) != 2:
        raise RuntimeError("requires two independent source builds on one Mac")
    sys.path.insert(0, str(ROOT / "tests"))
    sys.path.insert(0, str(ROOT / "Backend"))
    from core.protocol import HOST_PROTOCOL_VERSION
    from macos_fixture_policy import FixtureWorker, launch_fixture
    from swift_test_compiler import compile_swift_test
    module = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]
    with tempfile.TemporaryDirectory(prefix="mgt-hades-compare-") as directory:
        root = Path(directory)
        binaries = {}
        for variant, sha in PINS.items():
            checkout = root / ("source-" + variant)
            export(sha, checkout)
            directory = root / variant
            directory.mkdir()
            for lang in ("en", "zh-CN"):
                d = directory / (lang + ".lproj")
                d.mkdir()
                shutil.copy2(checkout / "Resources/Localization" / d.name / "Host.strings", d)
            binaries[variant] = compile_swift_test(
                checkout=checkout, games=("hades",), cwd=checkout, output=directory / "fixture",
                harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                                 ROOT / "tests/fixtures/swift/NativeAccessibility.swift", FIXTURE],
                cache_dir=directory / "cache",
            )
        script = WORKER.replace("HOST_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(module))
        print("HADES_PAIR_FIXTURE", hashlib.sha256(FIXTURE.read_bytes() + script.encode()).hexdigest(), flush=True)
        rows = {}
        for pair, variant in schedule():
            folder = root / f"run-{pair}-{variant}"
            folder.mkdir()
            worker = folder / "worker.py"
            worker.write_text(script)
            home, tmp = folder / "home", folder / "tmp"
            home.mkdir()
            tmp.mkdir()
            result = launch_fixture(
                [str(binaries[variant]), str(worker), FixtureWorker(sys.executable), str(pair)],
                journey=JOURNEY, budgets=BUDGET, capture_output=True, text=True,
                diagnostics=(folder / "fixture.log",),
                env={**os.environ, "HOME": str(home), "TMPDIR": str(tmp), "CFFIXED_USER_HOME": str(home)},
            )
            if result.returncode:
                raise AssertionError(f"{pair}/{variant}: {result.stdout[-1500:]}\n{result.stderr[-3000:]}")
            samples = [json.loads(line.removeprefix("SAMPLE ")) for line in result.stdout.splitlines()
                       if line.startswith("SAMPLE ")]
            if len(samples) != 6:
                raise AssertionError(f"{pair}/{variant}: expected six scored samples")
            for row in samples:
                key = pair, variant, row["feature"], row["up"]
                if key in rows:
                    raise ValueError("duplicate sample")
                rows[key] = row
            print("HADES_PAIR_RAW", json.dumps([pair, variant, samples], separators=(",", ":")), flush=True)
        print("HADES_PAIR_SUMMARY", json.dumps(summary(rows), separators=(",", ":")), flush=True)


if __name__ == "__main__":
    main()
