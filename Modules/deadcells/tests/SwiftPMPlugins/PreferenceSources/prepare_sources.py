"""Stage unchanged Dead Cells worker preferences and shared numeric fixtures."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory


def main(root, output, target):
    output.mkdir(parents=True, exist_ok=True)
    if target == "TrainerCore":
        descriptor = root / "tests/fixtures/swift/GameModuleDescriptorStub.swift"
        sources = {descriptor.name: descriptor.read_bytes()}
    else:
        sys.path.insert(0, str(root / "tests"))
        from numeric_catalog_fixtures import worker_preference_sources

        with TemporaryDirectory(dir=output) as binding:
            paths = worker_preference_sources("deadcells", "DeadCells", Path(binding))
            paths.extend([
                root / "Sources/Backend/State/BackendFiles.swift",
                root / "tests/fixtures/PercentPathExpectations.swift",
                root / "tests/fixtures/swift/NumericCatalogCoverage.swift",
            ])
            sources = {path.name: path.read_bytes() for path in paths}
    for previous in output.glob("*.swift"):
        if previous.name not in sources:
            previous.unlink()
    for name, contents in sources.items():
        path = output / name
        if not path.exists() or path.read_bytes() != contents:
            path.write_bytes(contents)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
