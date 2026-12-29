"""Immutable published GamePacks consumed by the current Core, not rebuilt producers."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess

PINS = Path(__file__).parent / "fixtures/pack_compatibility/releases.json"
REPOSITORY = "TeaganRicardo/MacGamingTrainer"
# Keep native pages/Workers bounded per isolated process. A full run still
# checks every pinned release, and every cohort contains distinct identities.
MAX_COINSTALLED_PACKS = 10


@dataclass(frozen=True)
class ReleasePin:
    id: str
    version: str
    tag: str
    revision: str
    asset: str
    sha256: str
    bytes: int
    build: str | None = None
    fourColumnSectionEn760: str | None = None

    def validate(self) -> None:
        section = self.fourColumnSectionEn760
        if section is not None and (self.id == "core" or not isinstance(section, str) or not section.strip()):
            raise ValueError(f"{self.id}: invalid pinned four-column section")
        if not re.fullmatch(r"[a-z][a-z0-9_]*", self.id):
            raise ValueError(f"Invalid compatibility Pack ID: {self.id}")
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", self.version):
            raise ValueError(f"{self.id}: invalid release version")
        if not re.fullmatch(r"[0-9a-f]{40}", self.revision) or not re.fullmatch(r"[0-9a-f]{64}", self.sha256):
            raise ValueError(f"{self.id}: invalid immutable release identity")
        if self.id == "core":
            if self.build is None or not re.fullmatch(r"[1-9][0-9]*", self.build):
                raise ValueError("Invalid released Core build")
            if self.tag not in (f"v{self.version}", f"v{self.version}+b{self.build}"):
                raise ValueError("Core release tag differs from pinned version/build")
            expected_asset = f"MacGamingTrainer-Core-{self.version}-b{self.build}-{self.revision[:8]}.zip"
        else:
            if self.build is not None or self.tag != f"pack-{self.id}-v{self.version}":
                raise ValueError(f"{self.id}: release tag differs from pinned version")
            expected_asset = f"MacGamingTrainer-{self.id}-{self.version}-{self.revision[:8]}.zip"
        if self.asset != expected_asset:
            raise ValueError(f"{self.id}: archive name differs from pinned source")
        if type(self.bytes) is not int or self.bytes <= 0:
            raise ValueError(f"{self.id}: invalid archive size")


def selected_releases(mode: str, pins: Path = PINS) -> tuple[ReleasePin, ...]:
    if mode not in ("representative", "all"):
        raise ValueError(f"Invalid compatibility mode: {mode}")
    raw = json.loads(pins.read_bytes())
    releases = [ReleasePin(**entry) for entry in raw["releases"]]
    for pin in releases:
        pin.validate()
    by_tag = {pin.tag: pin for pin in releases}
    representative = raw["representative"]
    if (len(by_tag) != len(releases) or any(pin.id == "core" for pin in releases)
            or not 2 <= len(representative) <= MAX_COINSTALLED_PACKS
            or not set(representative) <= by_tag.keys()
            or len({by_tag[tag].id for tag in representative}) != len(representative)):
        raise ValueError("Compatibility pins require unique releases and distinct pinned representative identities")
    return tuple(by_tag[tag] for tag in representative) if mode == "representative" else tuple(releases)


def coinstall_cohorts(pins: tuple[ReleasePin, ...]) -> list[tuple[ReleasePin, ...]]:
    if len({pin.id for pin in pins}) < 2 or len({pin.tag for pin in pins}) != len(pins):
        raise ValueError("Compatibility needs distinct released Pack identities and unique version pins")
    # A version is the pinned artifact identity, but two versions of the same
    # game cannot be installed simultaneously. Retain two fixed real peers and
    # always overlap one of them if a cohort needs a different version.
    first = pins[0]
    second = next(pin for pin in pins if pin.id != first.id)
    remaining = list(pins)
    cohorts = []
    while remaining:
        seed = remaining.pop(0)
        anchor = first if seed.id != first.id else second
        if anchor in remaining:
            remaining.remove(anchor)
        cohort = [seed, anchor]
        seen = {seed.id, anchor.id}
        for pin in tuple(remaining):
            if len(cohort) == MAX_COINSTALLED_PACKS:
                break
            if pin.id not in seen:
                cohort.append(pin)
                remaining.remove(pin)
                seen.add(pin.id)
        cohorts.append(tuple(cohort))
    return cohorts

def verify_download(pin: ReleasePin, directory: Path) -> Path:
    archive = directory / pin.asset
    sidecar = directory / (pin.asset + ".sha256")
    if any(path.is_symlink() or not path.is_file() for path in (archive, sidecar)):
        raise AssertionError(f"{pin.id}: missing regular release archive/checksum")
    with archive.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    expected_sidecar = f"{pin.sha256}  {pin.asset}\n".encode("ascii")
    if archive.stat().st_size != pin.bytes or digest != pin.sha256 or sidecar.read_bytes() != expected_sidecar:
        raise AssertionError(f"{pin.id}: published archive bytes/checksum differ from the pin")
    return archive


def verify_release_tags(pins: tuple[ReleasePin, ...]) -> None:
    """Query every selected immutable source tag in a single remote request."""
    expected = {f"{pin.revision}\trefs/tags/{pin.tag}" for pin in pins}
    actual = subprocess.check_output(
        ["git", "ls-remote", "--refs", "--exit-code", f"https://github.com/{REPOSITORY}.git",
         *(f"refs/tags/{pin.tag}" for pin in pins)], text=True,
    ).splitlines()
    if len(actual) != len(expected) or set(actual) != expected:
        raise AssertionError("A published source tag moved or is missing from the verified release corpus")


def _download_release_assets(pin: ReleasePin, directory: Path) -> Path:
    """Fail closed on missing release metadata or changed archive bytes."""
    release = json.loads(subprocess.check_output(
        ["gh", "release", "view", pin.tag, "--repo", REPOSITORY,
         "--json", "tagName,isDraft,isPrerelease,assets"],
    ))
    assets = {asset["name"]: asset for asset in release["assets"]}
    if (release["tagName"] != pin.tag or release["isDraft"] or release["isPrerelease"]
            or assets.get(pin.asset, {}).get("size") != pin.bytes
            or pin.asset + ".sha256" not in assets):
        raise AssertionError(f"{pin.id}: release metadata differs from the verified publication")
    directory.mkdir()
    subprocess.run(
        ["gh", "release", "download", pin.tag, "--repo", REPOSITORY, "--dir", str(directory),
         "--pattern", pin.asset, "--pattern", pin.asset + ".sha256"],
        check=True,
    )
    return verify_download(pin, directory)


def download_releases(pins: tuple[ReleasePin, ...], root: Path) -> dict[str, Path]:
    for pin in pins:
        pin.validate()
    verify_release_tags(pins)
    # Overlap release network I/O only. Native compilation and mounted
    # AppKit journeys remain in their single isolated execution process.
    with ThreadPoolExecutor(max_workers=4) as workers:
        pending = {pin.tag: workers.submit(_download_release_assets, pin, root / (pin.tag + "-release"))
                   for pin in pins}
        return {tag: result.result() for tag, result in pending.items()}


def verify_released_signatures(pack: Path) -> None:
    """The Core validator already proved every sealed path and file hash.

    Verify signatures of the same actual released Worker and native libraries,
    not a newly signed reconstruction from today's source module.
    """
    manifest = json.loads((pack / "pack.json").read_bytes())
    worker = manifest["worker"]["path"]
    # Match 32/64-bit, thin/fat, either-endian Mach-O headers; the
    # released file inventory is immutable and validated before reading it.
    macho = {bytes.fromhex(value) for value in (
        "feedface", "cefaedfe", "feedfacf", "cffaedfe",
        "cafebabe", "bebafeca", "cafebabf", "bfbafeca",
    )}
    for entry in manifest["files"]:
        path = pack / entry["path"]
        with path.open("rb") as stream:
            is_macho = stream.read(4) in macho
        if entry["path"] == worker or is_macho:
            subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", str(path)], check=True)
