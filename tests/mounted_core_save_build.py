"""Link the two independent Save drivers to the same real Host module."""
from pathlib import Path

from swift_build import ROOT, build_probe


def build_mounted_core_save_fixture(product: str, destination: Path) -> Path:
    name = {"MountedOfflineSaveEditor": "offline", "MountedSaveManager": "manager"}[product]
    fixtures = ROOT / "tests/fixtures"
    return build_probe(product, core=True, output=destination, harness_sources=[
        *sorted((fixtures / "swift_mounted_save" / name).glob("*.swift")),
        *([fixtures / "swift/TrainerBackendFixture.swift"] if name == "manager" else []),
        fixtures / "swift/InMemoryDefaults.swift", fixtures / "swift/NativeAccessibility.swift",
    ])
