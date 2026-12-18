"""Compare complete profile replies and persisted documents to independent, captured JSON."""

from datetime import datetime
import gzip
import json


class OfflineProfileContract:
    def __init__(self, fixture, directory, *, game_version=None):
        with gzip.open(fixture, "rt", encoding="utf-8") as source:
            self.batches = iter(json.load(source)["batches"])
        self.directory = directory
        self.game_version = game_version
        self.stamps = {}

    def _expand(self, value):
        if isinstance(value, list):
            return [self._expand(item) for item in value]
        if not isinstance(value, dict):
            return value
        fields = {key: self._expand(item) for key, item in value.items()}
        if fields.get("updatedAt") == "$save-time":
            fields["updatedAt"] = self.stamps[fields["name"]]
        if fields.get("version") == "$game-version":
            fields["version"] = self.game_version
        return fields

    def check(self, requests, actual):
        batch = next(self.batches)
        for item, reply, vector in zip(requests, actual, batch["replies"], strict=True):
            if item["command"] == "save_profile" and reply["ok"]:
                name = item["params"]["name"].strip()
                stamp = next(row["updatedAt"] for row in reply["result"]["profiles"] if row["name"] == name)
                assert datetime.fromisoformat(stamp).tzinfo
                self.stamps[name] = stamp
            # The OS's free-form diagnostic isn't part of the wire contract.
            if "error" in reply:
                reply = {**reply, "error": {k: v for k, v in reply["error"].items() if k != "diagnostic"}}
            wanted = self._expand(vector)
            assert reply == wanted, (item, {k: (reply.get(k), wanted.get(k)) for k in reply.keys() | wanted.keys()
                                            if reply.get(k) != wanted.get(k)})
        files = {p.relative_to(self.directory).as_posix(): json.loads(p.read_bytes())
                 for p in self.directory.rglob("*.json")}
        assert files == self._expand(batch["documents"]), (requests[-1], files)

    def finish(self):
        assert next(self.batches, None) is None, "Unexercised profile contract batches"
