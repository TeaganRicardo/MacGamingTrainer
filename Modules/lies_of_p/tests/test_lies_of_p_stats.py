# mgt-test: both
"""Run game-specific stat adapters against in-memory character fixtures."""

from pathlib import Path
import subprocess
import tempfile


def main():
    fixtures = Path(__file__).parent / "fixtures"
    with tempfile.TemporaryDirectory() as directory:
        for name in ("stats", "combat", "movement_policy", "durability_event_policy", "item_event_policy", "death_ergo_policy", "damage_event_policy", "abnormal_policy", "weight_event_policy"):
            binary = Path(directory) / name
            subprocess.run([
                "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2",
                fixtures / (name + ".c"), "-o", binary,
            ], check=True, timeout=60)
            subprocess.run([binary], check=True, timeout=10)


if __name__ == "__main__":
    main()
