# mgt-portable: isolated
"""Linux Save regression suite: real Swift file transactions and independent Hades II bytes."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys
import traceback
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from hades2_save_advanced_contract import exercise as advanced
from hades2_save_core_contract import exercise as core_contract
from hades2_save_edit_transactions import exercise as transactions
from hades2_save_fixture_build import compile_journey_worker
from hades2_save_history_scaling import exercise as history_scaling
from hades2_save_investigation import exercise as investigation
from hades2_save_provider import exercise as provider
from hades2_save_staged_actions import exercise as staged
from hades2_save_workspace import exercise as workspace


CASES = (
    ("advanced_contract", advanced), ("core_contract", core_contract), ("edit_transactions", transactions),
    ("history_scaling", history_scaling), ("investigation", investigation),
    ("save_provider", provider), ("staged_actions", staged), ("workspace", workspace),
)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="mgt-hades2-offline-save-") as tmp:
        binary = Path(tmp) / "hades2-save-worker"
        compile_journey_worker(binary)

        def run_case(entry):
            name, case = entry
            try:
                case(binary)
            except (Exception, SystemExit) as error:
                print(f"FAILED Hades II Save: {name}: {error}", file=sys.stderr, flush=True)
                traceback.print_exc()
                return name
            return None

        # Each case creates its own temporary save tree and worker process.
        with ThreadPoolExecutor(max_workers=2) as pool:
            failures = [failed for failed in pool.map(run_case, CASES) if failed is not None]
        if failures:
            raise SystemExit("Failed Hades II Save cases: " + ", ".join(failures))
