"""Integrity-only Hades Pack for existing portable and localization proofs."""

import json
from pathlib import Path
import shutil
import subprocess

from build_support_fixture import compile_build_tool


def seal_hades_pack(module: Path, pack: Path) -> dict:
    manifest = module / "module.json"
    raw = json.loads(manifest.read_bytes())
    for resource in raw["appResources"]:
        destination = pack / resource["destination"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(module / resource["source"], destination)
    # These tests never load the Worker or the native injection library.
    worker = pack / "worker/hades-worker"
    worker.parent.mkdir(parents=True)
    worker.write_text("#!/bin/sh\nexit 0\n")
    worker.chmod(0o755)
    for library in raw["nativeLibraries"]:
        target = pack / "native" / library["filename"]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(b"inert native integrity fixture")
    native = compile_build_tool(pack.parent / "mgt-build-tool")
    subprocess.run([native, "emit-pack-manifest", "--manifest", manifest, "--pack-dir", pack,
                    "--worker", "worker/hades-worker"], check=True)
    subprocess.run([native, "verify-pack", pack], check=True)
    return json.loads((pack / "pack.json").read_bytes())
