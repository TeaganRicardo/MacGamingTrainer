# mgt-test: linux
"""The released compatibility consumer must bind to immutable producer bytes."""
from __future__ import annotations

from dataclasses import asdict, replace
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from released_pack_compatibility import (
    MAX_COINSTALLED_PACKS, ReleasePin, coinstall_cohorts, download_releases, selected_releases, verify_download,
)


class ReleasedCompatibilityTests(unittest.TestCase):
    payload = b"independently recorded archive bytes"

    def pin(self, game: str = "fixture") -> ReleasePin:
        revision = "a" * 40
        return ReleasePin(game, "1.2.3", f"pack-{game}-v1.2.3", revision,
                          f"MacGamingTrainer-{game}-1.2.3-{revision[:8]}.zip",
                          hashlib.sha256(self.payload).hexdigest(), len(self.payload))

    def write_download(self, pin: ReleasePin, root: Path) -> Path:
        archive = root / pin.asset
        archive.write_bytes(self.payload)
        (root / (pin.asset + ".sha256")).write_text(f"{pin.sha256}  {pin.asset}\n")
        return archive

    def test_real_release_pins_and_bounded_coinstall(self) -> None:
        representative = selected_releases("representative")
        all_pins = selected_releases("all")
        self.assertGreaterEqual(len(representative), 2)
        self.assertLessEqual(len(representative), MAX_COINSTALLED_PACKS)
        self.assertTrue(set(representative) <= set(all_pins))
        with tempfile.TemporaryDirectory() as directory:
            pins_file = Path(directory) / "pins.json"
            for n in (10, 11, 50, 100):
                pins = tuple(self.pin(f"fixture{i}") for i in range(n))
                raw = {"representative": [pins[0].id, pins[1].id], "releases": [asdict(p) for p in pins]}
                pins_file.write_text(json.dumps(raw))
                self.assertEqual(selected_releases("representative", pins_file), pins[:2])
                cohorts = coinstall_cohorts(selected_releases("all", pins_file))
                self.assertEqual({p.id for cohort in cohorts for p in cohort}, {p.id for p in pins})
                self.assertTrue(all(2 <= len(cohort) <= MAX_COINSTALLED_PACKS and len(set(cohort)) == len(cohort)
                                    and pins[0] in cohort for cohort in cohorts))
                raw["representative"] = [pins[0].id, pins[0].id]
                pins_file.write_text(json.dumps(raw))
                with self.assertRaisesRegex(ValueError, "distinct pinned representative"):
                    selected_releases("representative", pins_file)
            for changed in (replace(self.pin(), revision="b" * 40), replace(self.pin(), asset="../archive"),
                            replace(self.pin(), tag="latest"), replace(self.pin(), sha256="bad")):
                with self.assertRaises(ValueError):
                    changed.validate()

    def test_exact_download_bytes_and_sidecar(self) -> None:
        pin = self.pin()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = self.write_download(pin, root)
            self.assertEqual(verify_download(pin, root), archive)
            sidecar = root / (pin.asset + ".sha256")
            alternate = b"x" * pin.bytes
            archive.write_bytes(alternate)
            sidecar.write_text(f"{hashlib.sha256(alternate).hexdigest()}  {pin.asset}\n")
            with self.assertRaisesRegex(AssertionError, "archive bytes/checksum"):
                verify_download(pin, root)
            archive.write_bytes(self.payload)
            with self.assertRaisesRegex(AssertionError, "archive bytes/checksum"):
                verify_download(pin, root)
            sidecar.unlink()
            with self.assertRaisesRegex(AssertionError, "missing regular release archive/checksum"):
                verify_download(pin, root)

    def test_download_refuses_unverified_publication(self) -> None:
        pin = self.pin()
        remote = f"{pin.revision}\trefs/tags/{pin.tag}\n"
        release = {"tagName": pin.tag, "isDraft": False, "isPrerelease": False,
                   "assets": [{"name": pin.asset, "size": pin.bytes}, {"name": pin.asset + ".sha256"}]}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            download = root / (pin.id + "-release")
            for ref, metadata, expected in (
                (remote.replace(pin.revision, "b" * 40), release, "source tag moved"),
                (remote, {**release, "isDraft": True}, "release metadata"),
                (remote, {**release, "assets": release["assets"][:1]}, "release metadata"),
                (remote, {**release, "assets": [{**release["assets"][0], "size": 1}, release["assets"][1]]},
                 "release metadata"),
            ):
                with patch("released_pack_compatibility.subprocess.check_output",
                           side_effect=[ref, json.dumps(metadata)]), patch("released_pack_compatibility.subprocess.run") as fetch:
                    with self.assertRaisesRegex(AssertionError, expected):
                        download_releases((pin,), root)
                    fetch.assert_not_called()
                    self.assertFalse(download.exists())

            def fetch(args, *, check):
                self.assertTrue(check)
                self.assertEqual(args[:4], ["gh", "release", "download", pin.tag])
                self.assertEqual(args[-3:], [pin.asset, "--pattern", pin.asset + ".sha256"])
                self.write_download(pin, download)

            with patch("released_pack_compatibility.subprocess.check_output", side_effect=[remote, json.dumps(release)]):
                with patch("released_pack_compatibility.subprocess.run", side_effect=fetch):
                    self.assertEqual(download_releases((pin,), root), {pin.id: download / pin.asset})


if __name__ == "__main__":
    unittest.main()
