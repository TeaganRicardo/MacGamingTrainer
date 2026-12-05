"""Installed-source freshness metadata is shared only within one request."""
MGT_TEST_OWNER = "hades2"

import sys
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import save_investigation


def test_source_signature_is_shared_inside_a_request_and_invalidated_between_requests():
    calls = []

    def compute(game_path):
        calls.append(game_path)
        return (str(game_path), len(calls))

    @save_investigation.request_scoped_native_source
    def request():
        first = save_investigation._source_signature("/fixture/Game.app")
        second = save_investigation._source_signature("/fixture/Game.app")
        assert first == second
        return first

    with patch.object(save_investigation, "_compute_source_signature", side_effect=compute):
        first_request = request()
        second_request = request()

    assert first_request != second_request
    assert calls == ["/fixture/Game.app", "/fixture/Game.app"]


if __name__ == "__main__":
    test_source_signature_is_shared_inside_a_request_and_invalidated_between_requests()
    print("hades2_source_signature_scope_ok")
