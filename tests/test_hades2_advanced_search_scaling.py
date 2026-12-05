"""Advanced search should materialize only the requested page."""
MGT_TEST_OWNER = "hades2"

import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import save_advanced
from games.hades2.save_document import LuaTable
from games.hades2.save_workspace import Hades2SaveWorkspace


def workspace_for(state):
    workspace = SimpleNamespace(
        document=SimpleNamespace(lua_state=state), profile="Profile1",
        relative_path="Profile1.sav", _native_evidence_unavailable=False,
    )
    workspace._advanced_page = lambda path, search, offset, limit, language: Hades2SaveWorkspace._advanced_page(
        workspace, path, search, offset, limit, language
    )
    return workspace


def test_advanced_page_materializes_only_matches_on_requested_page():
    target = LuaTable(0, 1500, [(f"Item{index:04d}", index) for index in range(1500)])
    state = LuaTable(0, 1, [("GameState", LuaTable(0, 1, [("UnknownFutureField", target)]))])
    workspace = workspace_for(state)
    original_entries = LuaTable.physical_entries
    original_row = save_advanced.row_from_entry
    counts = {"traversals": 0, "rows": 0}

    def counted_entries(table):
        counts["traversals"] += 1
        return original_entries(table)

    def counted_row(*args, **kwargs):
        counts["rows"] += 1
        return original_row(*args, **kwargs)

    with patch.object(LuaTable, "physical_entries", counted_entries), \
         patch.object(save_advanced, "row_from_entry", counted_row):
        result = Hades2SaveWorkspace.query(
            workspace, domain="advanced", path=["GameState", "UnknownFutureField"],
            offset=0, limit=25, language="en",
        )
    assert result["total"] == 1500
    assert len(result["items"]) == 25
    assert result["items"][0]["rawId"] == "Item0000"
    assert result["items"][-1]["rawId"] == "Item0024"
    assert counts == {"traversals": 1, "rows": 25}

    counts.update(traversals=0, rows=0)
    with patch.object(LuaTable, "physical_entries", counted_entries), \
         patch.object(save_advanced, "row_from_entry", counted_row):
        result = Hades2SaveWorkspace.query(
            workspace, domain="advanced", path=["GameState", "UnknownFutureField"],
            search="no-such-entry", offset=0, limit=25, language="en",
        )
    assert result["total"] == 0 and result["items"] == []
    assert counts == {"traversals": 1, "rows": 0}


def test_page_row_materialization_matches_existing_advanced_projection():
    target = LuaTable(0, 6, [
        ("text", "value"),
        ("number", 42),
        ("nested", LuaTable(0, 1, [("child", True)])),
        ("nonfinite", float("inf")),
        ("duplicate", "first"),
        ("duplicate", "second"),
    ])
    root = LuaTable(0, 1, [("Root", target)])
    for index, key, value, ambiguous in target.physical_entries():
        identifier = save_advanced.entry_id(["Root", key], index)
        expected = save_advanced.row(root, identifier, "en")
        actual = save_advanced.row_from_entry(root, ["Root"], index, key, value, ambiguous, "en")
        assert actual == expected, (key, index, actual, expected)


def test_advanced_page_preserves_filter_order_and_offsets():
    target = LuaTable(0, 6, [(name, index) for index, name in enumerate(
        ("Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta")
    )])
    state = LuaTable(0, 1, [("GameState", LuaTable(0, 1, [("UnknownFutureField", target)]))])
    workspace = workspace_for(state)
    result = Hades2SaveWorkspace.query(
        workspace, domain="advanced", path=["GameState", "UnknownFutureField"],
        search="a", offset=1, limit=2, language="en",
    )
    assert result["total"] == 5
    assert [row["rawId"] for row in result["items"]] == ["Beta", "Gamma"]


if __name__ == "__main__":
    test_advanced_page_materializes_only_matches_on_requested_page()
    test_page_row_materialization_matches_existing_advanced_projection()
    test_advanced_page_preserves_filter_order_and_offsets()
    print("hades2_advanced_search_scaling_ok")
