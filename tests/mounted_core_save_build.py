"""Link the two independent Save drivers to the same real Host module."""
from pathlib import Path

from swift_build import ROOT, build_probe


def build_mounted_core_save_fixture(product: str, destination: Path) -> Path:
    name = {"MountedOfflineSaveEditor": "offline", "MountedSaveManager": "manager"}[product]
    # Save UI journeys belong to Core. Only the reusable inputs below are
    # shared with the mounted Pack harness.
    journeys = ROOT / "tests/core_journeys/save" / name
    fixtures = ROOT / "tests/fixtures/swift"
    return build_probe(product, core=True, output=destination, harness_sources=[
        *sorted(journeys.glob("*.swift")),
        *([fixtures / "TrainerBackendFixture.swift"] if name == "manager" else []),
        fixtures / "InMemoryDefaults.swift", fixtures / "NativeAccessibility.swift",
    ])
