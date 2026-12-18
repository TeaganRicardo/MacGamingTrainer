"""Replay isolated SGB1 byte-oracle cases through the shared native Swift probe."""

from pathlib import Path
import shutil
import sys
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS / "fixtures")]
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_save_provider_contract import cases
from macos_fixture_policy import launch_fixture


def verify_oracle(mode, root, output):
    independent = root / "oracle"
    independent.mkdir()
    for name in ("hades_save.py", "hades_save_provider_contract.py"):
        shutil.copy2(TESTS / "fixtures" / name, independent)
    (root / "results.json").write_bytes(output)
    launch_fixture([sys.executable, "-I", "-S", str(independent / "hades_save_provider_contract.py"), mode, root],
                   cwd=independent, journey="hades.save_provider", budgets=JOURNEY_BUDGETS, check=True)


def exercise(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades-codec-") as folder:
        root = Path(folder)
        documents = root / "documents"
        documents.mkdir()
        for index, (data, _) in enumerate(cases()):
            (documents / f"{index:02}").write_bytes(data)
        result = launch_fixture([binary, root, "codec"], journey="hades.save_provider",
                                budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
        verify_oracle("codec", root, result.stdout)
