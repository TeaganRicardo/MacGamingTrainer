"""Verify native pilot inputs and select the exact checked archive without extracting or running it."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
from zipfile import ZipFile

import bundled_lldb_runtime as runtime
from module_support import load_product_declaration

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parent
LOCK = TOOLS / "native_lldb_sources.json"
WORKER = ROOT / "tests/fixtures/lldb_worker/worker.cpp"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_artifact(path, expected):
    if not path.is_file() or digest(path) != expected:
        raise ValueError(f"missing or mismatched artifact: {path.name}")


def inputs(archives=None):
    lock = json.loads(LOCK.read_text())
    if archives is not None:
        for source in lock["archives"].values():
            verify_artifact(archives / Path(source["url"]).name, source["sha256"])
    for path, sha in lock["patches"].items():
        verify_artifact(ROOT / path, sha)
    return dict(
        runtime=runtime.RUNTIME_ID,
        minimumMacOS=load_product_declaration()["minimumMacOS"],
        sourceLock=lock,
        workerSourceSHA256=digest(WORKER),
        toolchainSHA256=digest(TOOLS / "lldb_deployment.cmake"),
    )


def export_candidate(destination, archive, payload, verified_inputs, versions, compiler):
    """Persist the original checked ZIP, not a repack of its extracted files."""
    if destination.exists() or destination.is_symlink():
        raise ValueError(f"candidate destination already exists: {destination}")
    images = {"bin/worker", *(f"lib/{n}" for n in runtime.LIBRARIES if "Python" not in n)}
    if set(versions) != images:
        raise ValueError("missing or unexpected native debugger images")
    for name, sha in verified_inputs["sourceLock"]["licenses"].items():
        verify_artifact(payload / "licenses" / name, sha)
    record = dict(
        inputs=verified_inputs,
        compiler=compiler,
        images={
            name: dict(sha256=digest(payload / name), minimumMacOS=minimum, sdk=sdk)
            for name, (minimum, sdk) in versions.items()
        },
        archiveSHA256=digest(archive),
    )
    # Bind the receipt to the same bytes that passed relocation checks, not
    # merely a ZIP present at the same location when the export was requested.
    expected = {name: info["sha256"] for name, info in record["images"].items()}
    expected.update({f"licenses/{name}": sha for name, sha in verified_inputs["sourceLock"]["licenses"].items()})
    with ZipFile(archive) as zipped:
        names = zipped.namelist()
        for name, sha in expected.items():
            if names.count(name) != 1:
                raise ValueError(f"missing or repeated candidate member: {name}")
            with zipped.open(name) as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() != sha:
                    raise ValueError(f"candidate differs from extracted file: {name}")
    with tempfile.TemporaryDirectory(dir=destination.parent) as scratch:
        stage = Path(scratch) / "candidate"
        stage.mkdir()
        shutil.copyfile(archive, stage / "worker.zip")
        verify_artifact(stage / "worker.zip", record["archiveSHA256"])
        receipt = stage / "candidate.json"
        receipt.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
        selector = digest(receipt)
        stage.rename(destination)
    return selector


def select(directory, expected):
    # The caller pins this digest independently; never trust a checksum from the download.
    data = (directory / "candidate.json").read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("native candidate receipt digest mismatch")
    record = json.loads(data)
    if record["inputs"] != inputs():
        raise ValueError("native candidate does not match product or source inputs")
    archive = directory / "worker.zip"
    verify_artifact(archive, record["archiveSHA256"])
    return archive


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sources = sub.add_parser("sources", help="Check upstream archives and repository patches before building")
    sources.add_argument("archives", type=Path)
    candidate = sub.add_parser("select", help="Print the verified archive path, or fail without fallback")
    candidate.add_argument("directory", type=Path)
    candidate.add_argument("--receipt-sha256", required=True)
    args = parser.parse_args()
    try:
        if args.command == "sources":
            print(json.dumps(inputs(args.archives), sort_keys=True))
        else:
            print(select(args.directory, args.receipt_sha256))
    except (OSError, KeyError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
