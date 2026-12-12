"""Run the shipping Python reader and Host pipe with a recorded source, without adoption or replay."""

import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "Backend"))
from core import server
from core.adapter import AdapterError, GameAdapter, GameAdapterContext
from games.hades2.adapter import Hades2Adapter
from games.hades2.command_contract import Hades2CommandContract
from games.hades2.config import MODULE_MANIFEST
from games.hades2.reply_projection import Hades2ReplyProjection
from games.hades2.resident_session import Hades2ResidentSession


class RecordedReads:
    tainted = False

    def __init__(self, root):
        transcript = json.loads((root / "transcript.json").read_bytes())
        self.pid = transcript["pid"]
        self.frames = iter(transcript["frames"])

    def take(self, command):
        expected, data = next(self.frames)
        assert expected == command, (expected, command)
        return data

    def execute(self, source):
        if ".encodeStatus(" in source:
            revision = re.search(r",(\d+|nil)\),\d+\)$", source)[1]
            return self.take("status:" + ("0" if revision == "nil" else revision))
        if ".encodeCatalogSnapshot(" in source:
            return self.take("catalog:" + source.split('"')[1])
        offset = source.rsplit(",", 2)[-2].split("(")[-1]
        generation = source.split('"')[1] if ".readCatalogPage(" in source else ""
        return self.take(f"page:{generation}:{offset}")

    def acknowledge_result(self):
        if message := self.take("ack"):
            raise ValueError(message)


class ReadAdapter(GameAdapter):
    catalog = Hades2Adapter.catalog

    def __init__(self, root):
        super().__init__(GameAdapterContext.from_manifest(MODULE_MANIFEST, home=root))
        self.runtime = Hades2ResidentSession(RecordedReads(root), bootstrap="", game_path=root / "Fixture.app")
        self.command_contract = Hades2CommandContract(self)
        self.projection = Hades2ReplyProjection()
        self.state = {}

    def execute(self, command, params):
        assert command == "status"
        reply = self.runtime.observe_status(params)
        if reply.connection_error:
            raise reply.connection_error
        if reply.outcome_unknown:
            raise AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric",
                               diagnostic="游戏调用结果不明，未自动重试；请检查游戏并重启。")
        # Compare the full resident receipt before adding desired settings, Time Warp and lifecycle state.
        self.state = {}
        Hades2Adapter._merge_resident_reply(self, reply)
        return self.state

    def dispatch(self, command, params, request_id):
        assert command in ("status", "catalog")
        result = self.command_contract.dispatch(command, params, request_id)
        return self.projection.publish(result, self.command_contract.reply_kind(command))

    def reply_replayed(self):
        self.projection.invalidate()

    def close(self):
        pass


if __name__ == "__main__":
    server.create_adapter = lambda game_id: ReadAdapter(Path.home())
    server.main()
