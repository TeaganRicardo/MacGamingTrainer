# mgt-test: macos
"""Exercise the macOS task bridge against an owned queue and synthetic UE objects."""

from pathlib import Path
import subprocess
import tempfile



def main():
    fixtures = Path(__file__).parent / "fixtures"
    with tempfile.TemporaryDirectory() as directory:
        for name in ("unreal_runtime", "unreal_direct"):
            binary = Path(directory) / name
            subprocess.run([
                "xcrun", "clang", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Os",
                "-I", Path(__file__).resolve().parents[3] / "Native/CommandMailbox",
                fixtures / (name + ".m"), "-framework", "Foundation", "-o", binary,
            ], check=True, timeout=60)
            subprocess.run([binary], check=True, timeout=10)
        for name in ("damage_native_adapter", "damage_event_policy", "movement_hooks", "attack_speed_hooks", "weight_native_adapter", "perception_hooks", "death_ergo_hooks", "light_dash_native_adapter", "durability_bp_adapter", "stock_components", "abnormal_hooks", "groggy_hooks", "critical_hooks", "enemy_anim_hooks", "flight_hooks", "invulnerability_native_adapter", "abnormal_invulnerability_native_adapter", "invulnerability_death_native_adapter", "invincible_status", "selected_item", "acquisition_policy", "reinforcement_hooks", "grindstone_hooks"):
            binary = Path(directory) / name
            subprocess.run(["xcrun", "clang", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Os", fixtures / (name + ".c"), "-o", binary], check=True, timeout=60)
            subprocess.run([binary], check=True, timeout=10)


if __name__ == "__main__":
    main()
