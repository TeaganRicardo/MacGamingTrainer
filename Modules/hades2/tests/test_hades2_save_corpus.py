"""Replay the offline Hades II save corpus in one interpreter.

Keep each old script's __main__, temporary saves, and oracle intact while
reusing Python's loaded save codec, catalog and workspace modules when safe.
The command contract, entity workspace, field meanings, adoption/eviction,
hot/cold Apply and dialogue reset ownership use the shipping Save codec in
test_hades2_save_journeys_macos.py. The portable Swift Save provider fixture
verifies entity field pagination independently.
"""

from pathlib import Path
import runpy
import subprocess
import sys
import traceback
from unittest.mock import patch


CASES = (
    "container_edits",
    "dialogue_presentation",
    "discovery",
    "edit_transaction",
    "investigation",
    "narrative_editing",
    "native_source_refresh",
    "progression_workflows",
    "quest_rewards",
    "quest_workflow",
    "staged_actions",
    "workspace",
)
TESTS = Path(__file__).resolve().parent
LOCALIZATION_OVERRIDE_CASES = {"staged_actions", "workspace"}


def run_case(case, path):
    if case == "native_source_refresh":
        # The cold/refresh test must start with the real process's empty cache.
        subprocess.run([sys.executable, str(path)], check=True)
        return

    sys.argv[:] = [str(path)]
    if case in LOCALIZATION_OVERRIDE_CASES:
        # These fixture scripts assign GAME_APP. Keep their overrides and
        # subsequent localization reads local to that script, even on failure.
        sys.path.insert(0, str(TESTS.parents[2] / "Backend"))
        from games.hades2 import localization

        with patch.multiple(localization, GAME_APP=localization.GAME_APP,
                            _RESOLVED_GAME_APP=None, _OFFICIAL_TEXT_CACHE={}):
            runpy.run_path(str(path), run_name="__main__")
    else:
        runpy.run_path(str(path), run_name="__main__")


def main(cases=CASES):
    failures = []
    for case in cases:
        path = TESTS / f"save_case_{case}.py"
        print(f"==> Hades II offline Save: {case}", flush=True)
        original_path, original_argv = sys.path[:], sys.argv[:]
        outcome = "PASS"
        try:
            run_case(case, path)
        except SystemExit as error:
            if error.code not in (None, 0):
                traceback.print_exc()
                outcome = "FAIL"
        except Exception:
            traceback.print_exc()
            outcome = "FAIL"
        finally:
            sys.path[:] = original_path
            sys.argv[:] = original_argv
        print(f"{outcome}: Hades II offline Save: {case}", flush=True)
        if outcome == "FAIL":
            failures.append(case)
    if failures:
        raise SystemExit("Failed Hades II offline Save: " + ", ".join(failures))


if __name__ == "__main__":
    main()
