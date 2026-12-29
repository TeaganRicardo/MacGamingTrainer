# mgt-test: both
"""Native match ownership and exact Worker wire-provider fixture."""
from pathlib import Path
import json
import os
import subprocess
import sys
from tempfile import TemporaryDirectory

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from build_swift_worker import worker_inputs, FLAGS

with TemporaryDirectory(prefix="mgt-mahjong-match-") as directory:
    base = Path(directory)
    for name in ("MatchObservation", "VitalsState", "SpeedState", "GuardSemantics", "EconomyState", "TileState", "ScoreMath", "ShopStockPolicy"):
        binary = base / name
        subprocess.run([
            os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-Wno-unused-function", "-I", str(MODULE / "native"),
            "-I", str(ROOT / "Native" / "CommandMailbox"),
            str(MODULE / "tests" / "fixtures" / (name + ".c")),
            "-lm", "-o", str(binary),
        ], check=True)
        subprocess.run([str(binary)], check=True)

    # Same source and generated binding as the product; only replace its
    # standard stdin entry point with a focused receipt test executable.
    sources, binding = worker_inputs("demonic_mahjong")
    sources = [p for p in sources if p.name != "WorkerMain.swift"]
    generated = base / "WorkerBinding.swift"
    generated.write_text(binding)
    main = base / "MatchFixtureMain.swift"
    main.write_text(
        "import Foundation\n"
        "@main struct MatchFixtureMain { static func main() throws { try MatchWireFixture.run() } }\n"
    )
    fixture = base / "wire-match"
    compiler = os.environ.get("SWIFTC", "swiftc")
    subprocess.run([
        compiler, *FLAGS, "-module-name", "MGTMatchWireFixture", "-j", "2",
        *map(str, sources), str(generated),
        str(MODULE / "tests" / "fixtures" / "MatchWireFixture.swift"),
        str(MODULE / "tests" / "fixtures" / "EconomyWireFixture.swift"),
        str(MODULE / "tests" / "fixtures" / "ShopWireFixture.swift"),
        str(MODULE / "tests" / "fixtures" / "KeepOfferingsWireFixture.swift"),
        str(MODULE / "tests" / "fixtures" / "TileWireFixture.swift"), str(main),
        "-o", str(fixture),
    ], check=True)
    env = dict(os.environ, MGT_WORKER_LOCALIZATION_FILES=json.dumps(
        [str(MODULE / "demonic_mahjong.en.json"), str(MODULE / "demonic_mahjong.zh-CN.json")]))
    subprocess.run([str(fixture), str(MODULE / "module.json")], check=True, env=env)
