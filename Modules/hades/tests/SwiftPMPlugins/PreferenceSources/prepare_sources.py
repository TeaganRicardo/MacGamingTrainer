"""Stage the unchanged worker preference and independent numeric fixture inputs."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory


def main(root, output):
    sys.path.insert(0, str(root / "tests"))
    from numeric_catalog_fixtures import worker_preference_sources

    output.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output) as binding:
        paths = worker_preference_sources("hades", "Hades", Path(binding))
        paths.extend(root / "Sources/Backend/State" / f"{name}.swift" for name in (
            "BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
        ))
        paths.extend([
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
    main(Path(sys.argv[1]), Path(sys.argv[2]))
