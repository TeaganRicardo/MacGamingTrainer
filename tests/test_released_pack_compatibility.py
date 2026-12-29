"""The released compatibility consumer must bind to immutable producer bytes."""
from __future__ import annotations

from dataclasses import asdict, replace
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from released_core_compatibility import core_release_pin, completed_refresh, expected_refreshes, running_workers
from stage5_pack_parity import verified_candidates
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
                raw = {"representative": [pins[0].tag, pins[1].tag], "releases": [asdict(p) for p in pins]}
                pins_file.write_text(json.dumps(raw))
                self.assertEqual(selected_releases("representative", pins_file), pins[:2])
                cohorts = coinstall_cohorts(selected_releases("all", pins_file))
                self.assertEqual({p.tag for cohort in cohorts for p in cohort}, {p.tag for p in pins})
                self.assertTrue(all(2 <= len(cohort) <= MAX_COINSTALLED_PACKS
                                    and len({p.id for p in cohort}) == len(cohort)
                                    and (pins[0] in cohort or pins[1] in cohort) for cohort in cohorts))
                raw["representative"] = [pins[0].tag, pins[0].tag]
                pins_file.write_text(json.dumps(raw))
                with self.assertRaisesRegex(ValueError, "distinct pinned representative"):
                    selected_releases("representative", pins_file)
            first, second = self.pin("first"), self.pin("second")
            newer = replace(first, version="2.0.0", tag="pack-first-v2.0.0",
                            asset="MacGamingTrainer-first-2.0.0-aaaaaaaa.zip")
            pins_file.write_text(json.dumps({"representative": [first.tag, second.tag],
                                             "releases": [asdict(p) for p in (first, newer, second)]}))
            historic = selected_releases("all", pins_file)
            self.assertEqual(historic, (first, newer, second))
            cohorts = coinstall_cohorts(historic)
            self.assertEqual({p.tag for cohort in cohorts for p in cohort}, {p.tag for p in historic})
            self.assertTrue(all(len({p.id for p in cohort}) == len(cohort) for cohort in cohorts))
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

    def test_old_seal_is_a_consumer_not_current_producer_receipt(self) -> None:
        pin = self.pin()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidates = root / "candidates"
            candidates.mkdir()
            archive = self.write_download(pin, candidates)
            self.assertEqual(verify_download(pin, candidates), archive)
            module = root / "module"
            module.mkdir()
            (module / "module.json").write_text(json.dumps({"packVersion": pin.version}))
            receipt_file = root / "receipts"
            receipt = {"id": pin.id, "kind": "pack", "verification": "local-macos",
                       "version": pin.version, "revision": pin.revision[:8], "build": "",
                       "archive": str(archive), "sha256": pin.sha256, "bytes": pin.bytes}
            receipt_file.write_text("MGT_ARTIFACT_RESULT " + json.dumps(receipt) + "\n")
            inputs = {pin.id: (module, module / "OwnerPackParity.swift")}
            # The very same valid pinned bytes/size/sidecar and version are
            # refused as a freshly built producer from another current HEAD.
            with self.assertRaisesRegex(AssertionError, "candidate receipt identity differs"):
                verified_candidates(receipt_file, candidates, inputs, "bbbbbbbb")
            self.assertEqual(verified_candidates(receipt_file, candidates, inputs, pin.revision[:8]),
                             {pin.id: (archive, pin.version)})

    def test_released_core_pin_and_real_startup_receipt(self) -> None:
        pin = core_release_pin()
        self.assertEqual(pin.id, "core")
        self.assertIsNotNone(pin.build)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = {"capabilities": {"workbench": "workbench.json"}}
            (root / "workbench.json").write_text(json.dumps({"session": {
                "refresh": {"command": "status"}, "passiveRefresh": {"command": "live", "offline": {"command": "offline"}},
            }}))
            commands = expected_refreshes(root, manifest)
            self.assertEqual(commands, {"status", "offline"})
            log = root / "trainer-host.log"
            log.write_text('2026-12-29T00:00:00Z BACKEND RequestOutcome {"command":"wrong","outcome":"success"}\n')
            self.assertFalse(completed_refresh(root, commands))
            with log.open("a") as stream:
                stream.write('2026-12-29T00:00:01Z BACKEND RequestOutcome {"command":"status","outcome":"error"}\n')
            self.assertFalse(completed_refresh(root, commands))
            with log.open("a") as stream:
                stream.write('2026-12-29T00:00:02Z BACKEND RequestOutcome {"command":"offline","outcome":"success"}\n')
            self.assertTrue(completed_refresh(root, commands))

    def test_worker_liveness_resolves_fixture_path_alias_not_basename(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            actual = root / "private" / "var" / "Library/Application Support/fixture/worker"
            actual.mkdir(parents=True)
            worker = actual / "fixture-worker"
            worker.write_bytes(b"fixture")
            alias = root / "var"
            alias.symlink_to(root / "private/var", target_is_directory=True)
            aliased = alias / "Library/Application Support/fixture/worker/fixture-worker"
            other = root / "other/worker/fixture-worker"
            other.parent.mkdir(parents=True)
            other.write_bytes(b"not our fixture")
            process_listing = "\n".join([
                f"11 10 {aliased} /path/pack.json --game fixture",
                f"12 20 {worker} /path/pack.json --game fixture",
                f"13 10 {other} /path/pack.json --game fixture",
                f"14 10 /bin/cat {worker}",
                f"15 10 {worker}-other",
            ])
            with patch("released_core_compatibility.subprocess.check_output", return_value=process_listing):
                self.assertEqual(running_workers({"fixture": worker}, 10), {"fixture": [11]})
                self.assertEqual(running_workers({"fixture": worker}), {"fixture": [11, 12]})

    def test_download_refuses_unverified_publication(self) -> None:
        pin = self.pin()
        remote = f"{pin.revision}\trefs/tags/{pin.tag}\n"
        release = {"tagName": pin.tag, "isDraft": False, "isPrerelease": False,
                   "assets": [{"name": pin.asset, "size": pin.bytes}, {"name": pin.asset + ".sha256"}]}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            download = root / (pin.tag + "-release")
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
                    self.assertEqual(download_releases((pin,), root), {pin.tag: download / pin.asset})


if __name__ == "__main__":
    unittest.main()
