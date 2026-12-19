"""Common requests for black-box Hades II Save fixtures; all files are disposable."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from fixtures.hades2_journey_setup import stage
from headless_worker import WorkerSession


def node(kind, value):
    return {"luaType": kind, "value": value}


class Refused(ValueError):
    def __init__(self, error):
        self.error = error
        super().__init__(error.get("diagnostic") or error["presentation"])


class SwiftSaveCase(unittest.TestCase):
    def start(self, kind="container", *, trace_sources=False):
        temporary = TemporaryDirectory(prefix="mgt-native-save-case-")
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name).resolve()
        stage(base, kind, Path(__file__).resolve().parents[2])
        if trace_sources:
            (base / "installed-source-reads.txt").touch()
        self.path = base / "saves/Profile1.sav"
        manifest = base / "module.json"
        session = WorkerSession([self.worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest)
        self.session = session.__enter__()
        self.addCleanup(session.__exit__, None, None, None)
        self.own = {}

    def reopen(self):
        key = {"rootId": "main", "relativePath": self.path.name}
        opened = self.call("open", source=key, target=key)
        self.own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}

    def unstage(self, entry):
        return self.call("unstage", entryId=entry)

    def call(self, command, **params):
        reply = self.session.send({"id": str(len(self.session.steps)), "command": "save_editor_" + command,
                                   "params": self.own | {"language": "en"} | params})
        if not reply["ok"]:
            raise Refused(reply["error"])
        return reply["result"]

    def stage(self, entry, operation, value=None):
        params = {"entryId": entry, "operation": operation}
        if value is not None:
            params["value"] = value
        return self.call("stage", **params)

    def apply(self, drafts=()):
        receipt = self.call("apply", draftEntryIds=list(drafts))
        assert receipt["verified"] and not receipt["runtimeReloaded"]
        self.own["baselineGeneration"] = receipt["baselineGeneration"]
        return receipt

    def review(self):
        return self.call("review")

    def cancel(self):
        return self.call("cancel")

    def detail(self, entry):
        return self.call("detail", entryId=entry)

    def rows(self, path=()):
        return self.call("query", domain="advanced", path=list(path), limit=200)["items"]
