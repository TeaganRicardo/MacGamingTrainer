"""A physical gift ledger, ordered gift events, and independent current-run records."""
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import SwiftSaveCase


class GiftSaveCase(SwiftSaveCase):
    def start_gifts(self):
        self.start()
        self.saves = self.path.parent
        self.base = self.saves.parent
        self.state = {"Resources": {"GiftPoints": 20}, "Flags": {},
                      "GiftRecord": {"Hecate": {1: "GiftPoints", "GiftPoints": 7, "FutureGift": 2},
                                     "Odysseus": {"GiftPoints": 3}},
                      "GiftResourceRecord": {"GiftPoints": 11, "FutureGift": 2},
                      "GiftTextLinesOrderRecord": {"Hecate": {1: "A", 2: "B"}},
                      "TextLinesRecord": {"A": True}, "KeepUnknown": "yes"}
        self.current = {"GiftRecord": {"Hecate": {"GiftPoints": 1}}, "GiftResourceRecord": {"GiftPoints": 1}}

    def backup(self, receipt, path):
        return self.base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main" / path.name

    def query(self, **params):
        return self.call("query", **params)

    def write(self):
        self.path.write_bytes(save_bytes([{"GameState": self.state, "CurrentRun": self.current}]))

    def reload(self):
        if self.own:
            self.call("close")
            self.own = {}
        self.reopen()
