#!/usr/bin/env python3
"""Match an inner App ZIP to the tested Build 2 commit and checksum, without extracting it."""
import argparse
import hashlib
import json
import plistlib
import re
import subprocess
from pathlib import Path
from xml.parsers.expat import ExpatError
from zipfile import BadZipFile, ZipFile


def verify(archive, revision, sha256):
    if not re.fullmatch("[0-9a-f]{40}|[0-9a-f]{64}", revision):
        raise ValueError("use the full candidate commit SHA")

    def source(path):
        return subprocess.check_output(["git", "cat-file", "blob", f"{revision}:{path}"])

    product = json.loads(source("app.json"))
    version = plistlib.loads(source("Info.plist"))
    contents = product["app"]["displayName"] + ".app/Contents"
    with archive.open("rb") as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        if digest.hexdigest() != sha256:
            raise ValueError(f"inner ZIP SHA-256 mismatch: got {digest.hexdigest()}")
        with ZipFile(stream) as package:
            info = plistlib.loads(package.read(f"{contents}/Info.plist"))
            modules = json.loads(package.read(f"{contents}/Resources/GAME_MODULES.json"))

    expected = {
        "CFBundleShortVersionString": version["CFBundleShortVersionString"],
        "CFBundleVersion": version["CFBundleVersion"],
        "CFBundleIdentifier": product["app"]["bundleIdentifier"],
        "LSMinimumSystemVersion": product["minimumMacOS"],
        "LSArchitecturePriority": product["architectures"],
    }
    identity = {
        "sourceRevision": revision, "sourceState": "clean", "origin": "ci",
        "productSelection": "all", "moduleIDs": product["modules"],
    }
    for actual, required in [(info, expected), (info["MGTBuildIdentity"], identity)]:
        for key, value in required.items():
            if actual[key] != value:
                raise ValueError(f"{key}: expected {value!r}, got {actual[key]!r}")
    if modules != product["modules"]:
        raise ValueError("GAME_MODULES.json differs from app.json")
    return {
        "revision": revision, "sha256": sha256, "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"], "architectures": info["LSArchitecturePriority"],
        "minimumMacOS": info["LSMinimumSystemVersion"], "modules": modules,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="inner App ZIP, possibly renamed")
    parser.add_argument("--revision", required=True, help="full tested Git commit SHA")
    parser.add_argument("--sha256", required=True, help="inner ZIP SHA-256 recorded during smoke testing")
    args = parser.parse_args()
    try:
        receipt = verify(args.archive, args.revision, args.sha256)
    except (OSError, ValueError, KeyError, BadZipFile, plistlib.InvalidFileException,
            ExpatError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    print(json.dumps(receipt))


if __name__ == "__main__":
    main()
