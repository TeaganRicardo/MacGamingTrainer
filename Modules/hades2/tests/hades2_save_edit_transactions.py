"""Hades II typed Apply and filesystem failure recovery through real, disposable Swift Save transactions."""
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import plistlib
import struct
from tempfile import TemporaryDirectory
import unittest

from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import lua_roots
from hades2_raw_corpus import _check_lua_edit, literal_lz4, named_header, unpack_lz4, with_checksum
from headless_worker import WorkerSession


def field(text):
    data = text.encode()
    return struct.pack("<I", len(data)) + data


HEADER = (struct.pack("<HHQ", 18, 3, 0x0102030405060708) + field("Crossroads")
          + struct.pack("<IIIIIBBI", 42, 314, 9, 30, 17, 0, 1, 2)
          + field("GameState") + field("CurrentRun") + field("Hub_Main") + field("F_Opening01"))


def lua(amount):
    return lua_roots([{"GameState": {"MetaPoints": amount, "UnknownFutureField": {"KeepMe": "yes"}},
                       "CurrentRun": {"RunDepthCache": 7}}])


def authored(amount, version=18):
    data = literal_lz4(lua(amount))
    return with_checksum(named_header(version) + struct.pack("<I", len(data)) + data)


class SaveTransactions(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory(prefix="mgt-hades2-transaction-")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        stage(self.base, "editor", Path(__file__).resolve().parents[1])
        self.path = self.base / "saves/Profile1.sav"
        self.sibling = self.path.with_name("Profile2.sav")
        self.untouched = self.sibling.read_bytes()
        self.original = authored(123)
        self.path.write_bytes(self.original)
        (self.base / "transaction-original.sav").write_bytes(self.original)
        (self.base / "transaction-newer.sav").write_bytes(authored(501))

    def tearDown(self):
        assert self.sibling.read_bytes() == self.untouched

    @contextmanager
    def run_worker(self, mode=None):
        config = self.base / "transaction-mode"
        if mode is not None:
            config.write_text(mode)
        else:
            config.unlink(missing_ok=True)
        manifest = self.base / "module.json"
        with WorkerSession([self.worker, manifest, "--game", "hades2"], home=self.base / "home", manifest=manifest) as self.session:
            self.own = {}
            key = {"rootId": "main", "relativePath": self.path.name}
            opened = self.send("open", source=key, target=key)
            self.own = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
            rows = self.send("query", domain="advanced", path=["GameState"], limit=200)["items"]
            self.entry = next(row["id"] for row in rows if row["rawId"] == "MetaPoints")
            yield opened

    def send(self, cmd, refused=None, **params):
        if cmd == "list":
            verb, params = "core.save.list", {}
        else:
            verb = "save_editor_" + cmd
            params = self.own | {"language": "en"} | params
        reply = self.session.send({"id": str(len(self.session.steps)), "command": verb, "params": params})
        if refused:
            assert not reply["ok"] and reply["error"]["code"] == refused, (cmd, reply)
            return reply["error"]
        assert reply["ok"], (cmd, reply)
        return reply["result"]

    def stage(self, n):
        return self.send("stage", entryId=self.entry, operation="set", value=n)

    def checkpoint(self, identity):
        return (self.base / "data/saves/snapshots" / identity / "files/main/Profile1.sav").read_bytes()

    def installed(self, amount):
        _check_lua_edit(self.path.read_bytes(), HEADER, lua(amount), decompress=unpack_lz4)

    def test_typed_success_and_no_raw_write_surface(self):
        with self.run_worker():
            # JSONL admits a typed operation, not an arbitrary object with bytes.
            self.send("apply", refused="invalid_request", bytes=list(authored(777)))
            self.send("stage", refused="invalid_request", entryId=self.entry, operation="set",
                      value={"to_bytes": list(authored(777))})
            assert self.send("list")["snapshots"] == [] and self.path.read_bytes() == self.original
            self.stage(999)
            receipt = self.send("apply")
            assert receipt["applied"] and receipt["verified"] and receipt["replaced"] and not receipt["hot"]
            assert not receipt["runtimeReloaded"] and receipt["relativePath"] == self.path.name
            assert hashlib.sha256(self.path.read_bytes()).hexdigest() == receipt["installedSHA256"]
            assert self.checkpoint(receipt["previousSnapshotId"]) == self.original
            self.installed(999)
            self.own["baselineGeneration"] = receipt["baselineGeneration"]
            self.send("apply", refused="invalid_request")
            assert len(self.send("list")["snapshots"]) == 1

    def test_busy_provider_veto_then_hot_retry(self):
        (self.base / ".target-running").touch()
        with self.run_worker("busy"):
            previous = self.stage(201)
            self.send("apply", refused="save_busy", allowRunning=True)
            assert (self.base / "transaction-event").read_text() == "busy 0"
            assert self.send("review") == previous and self.path.read_bytes() == self.original
            assert self.send("list")["snapshots"] == []
            result = self.send("apply", allowRunning=True)
            assert result["hot"] and result["verified"] and result["replaced"] and not result["runtimeReloaded"]
            assert self.checkpoint(result["previousSnapshotId"]) == self.original
            self.installed(201)

    def test_prewrite_snapshot_is_exactly_what_was_displaced(self):
        with self.run_worker():
            self.stage(300)
            external = authored(301)
            self.path.write_bytes(external)
            result = self.send("apply")
            assert self.checkpoint(result["previousSnapshotId"]) == external
            self.installed(300)

    def test_lost_acknowledgement_rolls_back_original_and_retains_action(self):
        with self.run_worker("lost-ack"):
            previous = self.stage(400)
            self.send("apply", refused="restore_failed")
            assert (self.base / "transaction-event").read_text() == "lost-ack 1"
            state = self.send("list")
            assert len(state["snapshots"]) == 1 and state["recoveryPaths"] == []
            assert self.checkpoint(state["snapshots"][0]["id"]) == self.original
            assert self.send("review") == previous and self.path.read_bytes() == self.original
            assert self.send("apply")["verified"]
            self.installed(400)

    def test_historical_installation_and_layout_acknowledgement(self):
        target = json.loads((self.base / "module.json").read_bytes())["targetApplication"]
        name = target["processName"]
        installed = (self.base / "Library/Application Support/Steam/steamapps/common" /
                     name / (name + ".app"))
        for bundle, label in ((installed, "Ashes"), (self.base / "Running.app", "Running copy")):
            executable = bundle / "Contents/MacOS" / name
            executable.parent.mkdir(parents=True)
            executable.touch()  # Inert files, never executed.
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleExecutable": name, "CFBundleIdentifier": target["bundleIdentifier"],
            }))
            text = bundle / "Contents/Resources/Content/Game/Text/en/HelpText.sjson"
            text.parent.mkdir(parents=True)
            text.write_text(f'{{ Id = "MetaCurrency" DisplayName = "{label}" }}')
        (self.base / "historical-installation").touch()
        (self.base / ".target-running").touch()

        # Both source layouts have nonzero independently authored header fields.
        # The external target can change layout between open and Apply. An
        # interrupted install must restore those exact bytes, not the source.
        for version, displaced_version in ((17, 18), (18, 17)):
            with self.subTest(version=version):
                source = authored(123, version)
                displaced = authored(321, displaced_version)
                self.path.write_bytes(source)
                (self.base / "transaction-original.sav").write_bytes(source)
                (self.base / "transaction-displaced.sav").write_bytes(displaced)
                with self.run_worker("lost-ack"):
                    previous = self.stage(456)
                    self.path.write_bytes(displaced)
                    self.send("apply", refused="restore_failed", allowRunning=True)
                    candidate = (self.base / "interrupted-candidate.sav").read_bytes()
                    _check_lua_edit(candidate, named_header(version), lua(456), decompress=unpack_lz4)
                    assert self.path.read_bytes() == displaced and self.send("review") == previous
                    state = self.send("list")
                    assert not state["recoveryPaths"]
                    receipt = self.send("apply", allowRunning=True)
                    assert receipt["verified"] and receipt["hot"]
                    assert self.path.read_bytes() == candidate
                    assert self.checkpoint(receipt["previousSnapshotId"]) == displaced

    def test_newer_writer_after_codec_reopen_is_preserved(self):
        (self.base / ".target-running").touch()
        with self.run_worker("after-reopen"):
            previous = self.stage(500)
            self.send("apply", refused="save_target_changed", allowRunning=True)
            assert (self.base / "transaction-event").read_text() == "after-reopen 2"
            assert self.path.read_bytes() == authored(501) and self.send("review") == previous
            state = self.send("list")
            assert not state["recoveryPaths"] and len(state["snapshots"]) == 1
            assert self.checkpoint(state["snapshots"][0]["id"]) == self.original

    def verify_recovery(self, path):
        path = Path(path)
        assert path.is_dir() and (path / "files/main/Profile1.sav").read_bytes() == self.original
        marker = json.loads((path / "unresolved-targets.json").read_text())
        assert len(marker["targets"]) == 1
        state = self.send("list")
        assert state["pendingRestore"] is None and state["pendingRestoreSnapshotIds"] == []
        assert state["recoveryPaths"] == [str(path)]
        assert len(state["snapshots"]) == 1 and self.checkpoint(state["snapshots"][0]["id"]) == self.original

    def test_failed_rollback_blocks_retry_across_restarts(self):
        with self.run_worker("failed-rollback"):
            previous = self.stage(600)
            failure = self.send("apply", refused="rollback_failed")
            assert (self.base / "transaction-event").read_text() == "failed-rollback 1"
            recovery = failure["recoveryPath"]
            assert self.send("review") == previous
            assert self.send("apply", refused="rollback_failed")["recoveryPath"] == recovery
            self.verify_recovery(recovery)
            self.installed(600)
        with self.run_worker() as reopened:
            assert reopened["recoveryUnresolved"] and reopened["recoveryPaths"] == [recovery]
            self.stage(601)
            assert self.send("apply", refused="rollback_failed")["recoveryPath"] == recovery
            self.verify_recovery(recovery)
            self.installed(600)

    def test_process_loss_never_replays_uncertain_install(self):
        self.verify_interruption("exit-after-install", 1)

    def test_process_loss_during_rollback_retains_recovery(self):
        self.verify_interruption("exit-during-rollback", 2)

    def verify_interruption(self, mode, write_point):
        with self.assertRaisesRegex(RuntimeError, "worker closed stdout"):
            with self.run_worker(mode):
                self.stage(700)
                self.send("apply")
        assert self.session.process.returncode == 73
        assert (self.base / "transaction-event").read_text() == f"{mode} {write_point}"
        self.installed(700)
        after_loss = self.path.read_bytes()
        with self.run_worker() as reopened:
            recovery = reopened["recoveryPath"]
            assert reopened["recoveryUnresolved"] and reopened["recoveryPaths"] == [recovery]
            self.verify_recovery(recovery)
            assert self.send("review")["actionCount"] == 0
            assert self.path.read_bytes() == after_loss
            self.stage(701)
            assert self.send("apply", refused="rollback_failed")["recoveryPath"] == recovery
            assert self.path.read_bytes() == after_loss


def exercise(worker):
    SaveTransactions.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(SaveTransactions))
    assert result.wasSuccessful()
    print("hades2_native_filesystem_transactions_and_restart_ok", flush=True)
