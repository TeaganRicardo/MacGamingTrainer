"""The released compatibility consumer must bind to immutable producer bytes."""
from __future__ import annotations

from dataclasses import asdict, replace
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from released_core_compatibility import (
    CandidateAdmission, classify_candidate_admission, completed_refresh, core_release_profile,
    expected_refreshes, missing_required_capabilities, publish_admission_receipt, running_workers,
)
from stage5_pack_parity import verified_candidates
from released_pack_compatibility import (
    MAX_COINSTALLED_PACKS, ReleasePin, coinstall_cohorts, download_releases, selected_releases, verify_download,
)


class ReleasedCompatibilityTests(unittest.TestCase):
    payload = b"independently recorded archive bytes"

    def test_direct_mounts_require_python_assertions(self):
        # This step runs after the Mac test driver in its own process.
        script = Path(__file__).with_name("stage5_pack_parity.py")
        for flag in ("-O", "-OO"):
            with self.subTest(flag=flag):
                result = subprocess.run([sys.executable, flag, script, "--help"], capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("requires Python assertions", result.stderr)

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
        self.assertTrue(any(pin.fourColumnSectionEn760 for pin in representative))
        for section in ("", " ", False, ["section"]):
            with self.assertRaisesRegex(ValueError, "invalid pinned four-column section"):
                replace(self.pin(), fourColumnSectionEn760=section).validate()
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
        profile = core_release_profile()
        pin = profile.pin
        self.assertEqual(pin.id, "core")
        self.assertIsNotNone(pin.build)
        self.assertTrue(profile.capabilities)
        if pin.revision == "08a3592265e31c77092fa8a05056f74409f2fc6e":
            self.assertEqual(profile.capabilities,
                             {"file_channel_v1", "lifecycle_events_v1", "outcome_recovery_v1", "workbench_v1"})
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
                stream.write(
                    '2026-12-29T00:00:01Z BACKEND RequestOutcome {"code":"operation_failed","command":"status","outcome":"error"}\n'
                )
                stream.write(
                    '2026-12-29T00:00:01Z BACKEND RequestOutcome {"code":"not_installed","command":"status","outcome":"unknown"}\n'
                )
                stream.write(
                    '2026-12-29T00:00:01Z BACKEND RequestOutcome {"code":"not_installed","command":"status","earlier_action":"true","outcome":"error"}\n'
                )
            self.assertFalse(completed_refresh(root, commands))
            with log.open("a") as stream:
                stream.write('2026-12-29T00:00:02Z BACKEND RequestOutcome {"command":"offline","outcome":"success"}\n')
            self.assertTrue(completed_refresh(root, commands))
            with log.open("a") as stream:
                stream.write("2026-12-29T00:00:03Z HOST Unreadable workbench state: keyNotFound\n")
            with self.assertRaisesRegex(AssertionError, "rejected candidate workbench state"):
                completed_refresh(root, commands)

            absent = root / "absent"
            absent.mkdir()
            absent_log = absent / "trainer-host.log"
            absent_log.write_text(
                '2026-12-29T00:00:02Z BACKEND RequestOutcome {"code":"not_installed","command":"offline","outcome":"error"}\n'
            )
            self.assertTrue(completed_refresh(absent, commands))
            with absent_log.open("a") as stream:
                stream.write("2026-12-29T00:00:03Z HOST Workbench command offline returned no state.\n")
            with self.assertRaisesRegex(AssertionError, "rejected candidate workbench state"):
                completed_refresh(absent, commands)

    def test_exact_declared_requires_new_core_refusal(self) -> None:
        # Preserve the historical 0.7.0 vocabulary as the negative control
        # even when the latest released Core pin gains these capabilities.
        core = replace(core_release_profile(), capabilities=frozenset(
            ("file_channel_v1", "lifecycle_events_v1", "outcome_recovery_v1", "workbench_v1")))
        required = {"requiredCoreCapabilities": ["file_channel_v1", "owner_retained_choice_v1",
                                                "editor_subject_settings_v1", "workbench_v1"]}
        missing = missing_required_capabilities(required, core)
        self.assertEqual(missing, ("owner_retained_choice_v1", "editor_subject_settings_v1"))

        def classify(missing_caps, log, record=False, count=0, accepted=False):
            return classify_candidate_admission("fixture.pack", missing_caps, log,
                                                has_active_record=record, live_worker_count=count,
                                                admitted_and_refreshed=accepted)

        prefix = "2026-12-29 00:00:00.000 MGT[1:2] Game pack fixture.pack refused: "
        refusal = prefix + "Core does not support required pack capability: owner_retained_choice_v1\n"
        self.assertEqual(classify(missing, refusal), CandidateAdmission(missing))
        self.assertEqual(classify((), "", record=True, count=1, accepted=True), CandidateAdmission(()))
        # No refusal or partial log: still unproven, never a release verdict.
        self.assertIsNone(classify(missing, ""))
        self.assertIsNone(classify(missing, refusal.removesuffix("\n")))
        self.assertIsNone(classify((), "", record=True, count=1))
        # An unrelated GamePack's expected log cannot satisfy this candidate.
        self.assertIsNone(classify(missing, refusal.replace("fixture.pack", "other.pack")))
        for wrong in (prefix + "Malformed pack manifest JSON: fixture\n",
                      prefix + "Pack hostProtocolRange is incompatible\n",
                      prefix + "Core does not support required pack capability: editor_subject_settings_v1\n",
                      refusal + prefix + "Declared pack file missing\n"):
            with self.assertRaisesRegex(AssertionError, "unexpected released Core refusal"):
                classify(missing, wrong)
        with self.assertRaisesRegex(AssertionError, "unexpected released Core refusal"):
            classify((), refusal)
        for record, count in ((True, 0), (False, 1)):
            with self.assertRaisesRegex(AssertionError, "unexpectedly activated"):
                classify(missing, refusal, record, count)

    def test_reverse_receipt_binds_every_exact_candidate_and_source(self) -> None:
        core = core_release_profile()
        first, second = self.pin("first"), self.pin("second")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            paths = {pin.id: (self.write_download(pin, root), pin.version) for pin in (first, second)}
            digests = {pin.id: pin.sha256 for pin in (first, second)}
            outcomes = {"first": CandidateAdmission(()), "second": CandidateAdmission(("owner_retained_choice_v1",))}
            receipt = root / "reverse-core-admission.json"
            with self.assertRaisesRegex(AssertionError, "missing a selected"):
                publish_admission_receipt(root, "b" * 40, core, paths, digests, {"first": outcomes["first"]})
            self.assertFalse(receipt.exists())
            original = paths["second"][0].read_bytes()
            archive = paths["second"][0]
            archive.write_bytes(b"x" * len(original))
            with self.assertRaisesRegex(AssertionError, "candidate bytes/checksum changed"):
                publish_admission_receipt(root, "b" * 40, core, paths, digests, outcomes)
            self.assertFalse(receipt.exists())
            archive.write_bytes(original)
            publish_admission_receipt(root, "b" * 40, core, paths, digests, outcomes)
            self.assertEqual(json.loads(receipt.read_bytes()), {
                "schemaVersion": 1, "sourceRevision": "b" * 40,
                "core": {"tag": core.pin.tag, "revision": core.pin.revision, "sha256": core.pin.sha256},
                "candidates": {
                    "first": {"archive": first.asset, "sha256": first.sha256, "outcome": "admitted",
                              "missingCapabilities": []},
                    "second": {"archive": second.asset, "sha256": second.sha256, "outcome": "requires-new-core",
                               "missingCapabilities": ["owner_retained_choice_v1"]},
                },
            })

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
