"""Compare immutable module-owned profile archives with real Worker exchanges.

Only the recorded date and optional build-version placeholders are dynamic.
The caller supplies its exact request transport and saved-name convention;
game-specific records and additional assertions stay in the module.
"""

from datetime import datetime
import gzip
from hashlib import sha256
import json
from pathlib import Path


def profile_path(folder: Path, name: str, *, digest_prefix_length: int = 64) -> Path:
    return folder / (sha256(name.encode()).hexdigest()[:digest_prefix_length] + ".json")


def profile_request(command, name=None, **params):
    if name is not None:
        params["name"] = name
    return {"command": command, "params": params}


class ProfileArchiveComparator:
    def __init__(self, archive: Path, directory: Path, run, *, saved_name, game_version=None,
                 transform_reply=None, transform_documents=None):
        with gzip.open(archive, "rt", encoding="utf-8") as source:
            self.expected = iter(json.load(source)["batches"])
        self.directory = directory
        self.run = run
        self.saved_name = saved_name
        self.game_version = game_version
        self.transform_reply = transform_reply
        self.transform_documents = transform_documents
        self.stamps = {}
        self.total = 0

    def expand(self, value):
        if isinstance(value, list):
            return [self.expand(item) for item in value]
        if not isinstance(value, dict):
            return value
        fields = {key: self.expand(item) for key, item in value.items()}
        if fields.get("updatedAt") == "$save-time":
            fields["updatedAt"] = self.stamps[fields["name"]]
        if self.game_version is not None and fields.get("version") == "$game-version":
            fields["version"] = self.game_version
        return fields

    def compare(self, *batch):
        self.total += len(batch)
        for index, item in enumerate(batch):
            item.setdefault("id", str(index))
        actual = self.run(*batch)
        contract = next(self.expected)
        vectors = contract["replies"]
        # The same strict cardinality as zip(strict=True), but works with the
        # macOS system Python 3.9 used for local fixture execution as well.
        assert len(batch) == len(actual) == len(vectors), (len(batch), len(actual), len(vectors))
        for item, row, vector in zip(batch, actual, vectors):
            if item["command"] == "save_profile" and row["ok"]:
                name = self.saved_name(item, row)
                stamp = next(entry["updatedAt"] for entry in row["result"]["profiles"] if entry["name"] == name)
                assert datetime.fromisoformat(stamp).tzinfo
                self.stamps[name] = stamp
            # Stable code, presentation and arguments are compared exactly.
            # The caller may check an OS diagnostic separately in actual.
            reply = row
            if "error" in row:
                reply = {**row, "error": {key: value for key, value in row["error"].items() if key != "diagnostic"}}
            wanted = self.expand(vector)
            if self.transform_reply is not None:
                wanted = self.transform_reply(wanted)
            assert reply == wanted, (item, {key: (reply.get(key), wanted.get(key))
                                            for key in reply.keys() | wanted.keys()
                                            if reply.get(key) != wanted.get(key)})
        documents = {path.relative_to(self.directory).as_posix(): json.loads(path.read_bytes())
                     for path in self.directory.rglob("*.json")}
        expected_documents = self.expand(contract["documents"])
        if self.transform_documents is not None:
            expected_documents = self.transform_documents(expected_documents)
        assert documents == expected_documents, (batch[-1], documents)
        return actual

    def assert_exhausted(self):
        assert next(self.expected, None) is None, "Unexercised profile contract batches"
