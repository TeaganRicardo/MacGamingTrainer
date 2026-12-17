"""Portable Hades II Save behavior: history, resources, relationships and Arcana.

The retained legacy cases protect behavior not yet covered by an independent
Swift oracle, including structural scaling and owner ambiguity.
"""

from pathlib import Path
import runpy
import sys
import traceback
import unittest

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).with_name("fixtures")
sys.path.insert(0, str(ROOT / "Backend"))

# Use one interpreter and fresh case namespaces. Each case retains its own
# disposable input saves, and a failure does not suppress the other families.
CASES = (
    ("history", None),
    ("history_mutations", "HistoryMutationTests"),
    ("history_scaling", "HistoryScalingTests"),
    ("resource_mutations", "ResourceMutationTests"),
    ("relationship_transactions", "GiftTransactionTests"),
    ("arcana_equipment", None),
)


def main():
    failed = []
    for name, test_class in CASES:
        print(f"hades2_offline_save_contract:{name}", flush=True)
        try:
            case = runpy.run_path(str(FIXTURES / f"save_offline_{name}.py"))
            if test_class is not None:
                suite = unittest.defaultTestLoader.loadTestsFromTestCase(case[test_class])
                if not unittest.TextTestRunner().run(suite).wasSuccessful():
                    failed.append(name)
        except Exception:
            traceback.print_exc()
            failed.append(name)
    if failed:
        raise SystemExit("Failed Hades II offline Save contracts: " + ", ".join(failed))


if __name__ == "__main__":
    main()
