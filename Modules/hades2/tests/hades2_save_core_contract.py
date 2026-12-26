"""Core's own Save Editor shapes, answered by the Hades II Worker for workspaces that ask for them."""
import json
import struct
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase

ROW = {"id": str, "baselineGeneration": str, "domain": str, "name": str, "englishName": str, "group": str,
       "groupId": str, "owner": str, "ownerId": str, "valueType": str, "displayValue": str, "editable": bool,
       "operations": list, "choices": list}
ACTION = {"id": str, "name": str, "before": str, "after": str, "operation": str, "valueType": str, "effects": list}
VALUE_TYPES = {"integer", "number", "string", "boolean", "enum", "typedText"}
GIFT = "gift:Hecate:GiftPoints"
TYPED_ERROR = "hades2.saveEditor.error.typedText"
TYPE_ERROR = "hades2.saveEditor.error.typedLuaMutation"


def typed(kind, value, **tags):
    """The canonical text, written out independently of the Worker's renderer."""
    fields = {"luaType": kind, **tags, "value": value}
    return json.dumps(fields, ensure_ascii=False, separators=(",", ":"))


class CoreContract(SwiftSaveCase):
    def setUp(self):
        self.start("record")
        self.original = self.path.read_bytes()
        self.target = self.path.with_name("Profile2.sav")

    def open(self, name="Profile1.sav", target="Profile2.sav", **params):
        key = {"rootId": "main", "relativePath": name}
        opened = self.call("open", source=key, target=dict(key, relativePath=target), **{"contract": 1} | params)
        self.own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
        return opened

    def refused(self, call, *args, **params):
        with self.assertRaises(Refused) as failure:
            call(*args, **params)
        return failure.exception.error

    def page(self, domain, query="", **params):
        page = self.call("query", domain=domain, query=query, **params)
        assert page["baselineGeneration"] == self.own["baselineGeneration"]
        for row in page["rows"]:
            self.check(row, ROW)
            assert row["domain"] == domain and row["baselineGeneration"] == page["baselineGeneration"], row
            assert row["valueType"] in VALUE_TYPES and set(row["operations"]) <= {"set", "unset", "append"}, row
            assert bool(row["operations"]) == row["editable"], row
            assert all(set(choice) == {"value", "name"} for choice in row["choices"]), row
            # Only a detail reply carries a raw value: a table can be arbitrarily large.
            assert row["valueType"] != "typedText" or row["value"] is None, row
        return page

    def check(self, row, shape):
        for field, kind in shape.items():
            assert type(row.get(field)) is kind, (field, row)

    def checked(self, review):
        assert review["baselineGeneration"] == self.own["baselineGeneration"]
        assert review["count"] == len(review["actions"])
        assert review["effectCount"] == sum(len(action["effects"]) for action in review["actions"])
        for action in review["actions"]:
            self.check(action, ACTION)
            for effect in action["effects"]:
                self.check(effect, {"id": str, "name": str, "before": str, "after": str})
        return {action["id"]: action for action in review["actions"]}

    def raw(self, key):
        row, = [row for row in self.page("discover", key)["rows"]
                if row["valueType"] == "typedText" and row["name"] == key]
        return row

    def test_unsupported_contracts_are_refused_and_other_workspaces_keep_their_shapes(self):
        for contract in (0, 2, 1.0, "1", True, None):
            error = self.refused(self.open, contract=contract)
            assert (error["code"], error["presentation"]) == (
                "save_editor_contract_unsupported", "host.saveEditor.unsupportedContract"), (contract, error)
        core = self.open()
        assert [set(domain) for domain in core["domains"]] == [{"id", "title"}] * len(core["domains"])
        assert core["review"]["actions"] == [] and core["review"]["count"] == 0
        mine = dict(self.own)
        key = {"rootId": "main", "relativePath": self.path.name}
        shipped = self.call("open", source=key, target=key)
        assert "review" not in shipped and all(isinstance(domain, str) for domain in shipped["domains"])
        self.own = {k: shipped[k] for k in ("workspaceId", "baselineGeneration")}
        assert "items" in self.call("query", domain="resources") and "changes" in self.review()
        self.own = mine
        assert self.page("resources")["rows"] and "changes" not in self.review()

    def test_every_domain_pages_whole_owners_in_both_languages(self):
        domains = [domain["id"] for domain in self.open()["domains"]]
        for language in ("en", "zh-CN"):
            for domain in domains:
                offset, seen, owners = 0, [], []
                while True:
                    page = self.page(domain, offset=offset, limit=7, language=language)
                    seen += [row["id"] for row in page["rows"]]
                    owners.append({row["ownerId"] for row in page["rows"]})
                    assert len(owners[-1]) <= 7, (domain, "the page ignores its limit")
                    offset = page["nextOffset"]
                    if offset >= page["total"]:
                        break
                assert len(seen) == len(set(seen)) == page["total"], (domain, language)
                assert sum(map(len, owners)) == len(set().union(*owners)), (domain, "an owner was split")
        # Values keep the shape their control needs, and text is ready to show.
        rows = {row["id"]: row for row in self.page("entities", limit=200)["rows"]}
        result = rows["history:run:1:RunResult"]
        assert result["valueType"] == "enum" and result["value"] == "2"
        assert result["displayValue"] == next(c["name"] for c in result["choices"] if c["value"] == "2")
        assert result["owner"] and rows["history:run:1:GameplayTime"]["ownerId"] == result["ownerId"]
        assert rows[GIFT]["value"] == 7 and rows[GIFT]["constraints"] == {"min": 0, "max": 2**53 - 1}
        assert self.page("advanced")["breadcrumbs"]
        self.refused(self.call, "query", domain="resources", limit=201)

    def test_advanced_navigation_and_typed_append_are_owned_by_the_baseline(self):
        self.open()
        root = self.page("advanced")
        state, = [row for row in root["rows"] if row["name"] == "GameState"]
        assert state["navigation"] and state["value"] is None
        state_page = self.page("advanced", navigation=state["navigation"], limit=200)
        assert state_page["breadcrumbs"][-1]["navigation"] == state["navigation"]
        advance, = [row for row in state_page["rows"] if row["name"] == "AdvancedFixture"]
        parent_page = self.page("advanced", navigation=advance["navigation"], limit=200)
        members, = [row for row in parent_page["rows"] if row["name"] == "Members"]
        assert members["appendDefaults"] == {"key": {"luaType": "string", "value": ""}, "value": {"luaType": "string", "value": ""}}
        assert "append" in members["operations"] and members["value"] is None
        detail = self.call("detail", entryId=members["id"])["row"]
        assert "append" in detail["operations"] and json.loads(detail["value"])["luaType"] == "table"
        child_page = self.page("advanced", navigation=members["navigation"], limit=200)
        assert [crumb["navigation"] for crumb in child_page["breadcrumbs"][1:]] == [
            state["navigation"], advance["navigation"], members["navigation"]
        ]
        assert len(child_page["rows"]) == 4
        key = {"luaType": "string", "encoding": "base64", "value": "/gA="}
        value = {"luaType": "number", "encoding": "ieee754", "value": "0000000000000080"}
        self.checked(self.stage(members["id"], "append", {"key": key, "value": value}))
        self.apply()
        saved = read_save(self.target).roots[0]["GameState"]["AdvancedFixture"]["Members"]
        added = [entry for entry in saved.pairs if entry[0] == "\udcfe\x00"]
        assert len(added) == 1 and struct.pack("<d", added[0][1]).hex() == "0000000000000080"
        assert self.path.read_bytes() == self.original
        self.refused(self.call, "query", domain="advanced", navigation=members["navigation"])
        self.refused(self.call, "query", domain="resources", navigation=state["navigation"])
        self.open()
        self.refused(self.call, "query", domain="advanced", navigation=members["navigation"])

    def test_semantic_entity_scopes_keep_exact_actor_identity(self):
        self.open()
        for scope in ("records", "resources", "story", "growth"):
            page = self.page(scope, limit=200)
            assert page["rows"] and all(row["ownerId"] for row in page["rows"])
        records = {row["id"]: row for row in self.page("records", limit=200)["rows"]}
        assert "history:run:1:RunResult" in records
        assert records["history:run:1:RunResult"]["ownerId"] == records["history:run:1:GameplayTime"]["ownerId"]

    def test_typed_text_survives_what_a_json_number_cannot_hold(self):
        self.open()
        edits = {
            "Number": typed("number", "0000000000000080", encoding="ieee754"),       # -0.0
            "LargeScalar": typed("number", "020000000000f07f", encoding="ieee754"),  # signaling NaN payload
            "NumericOne": typed("number", 2**101),
            "NumericZero": typed("number", "-inf", encoding="nonfinite"),
            "Binary": typed("string", "AP4=", encoding="base64"),
            "Text": typed("string", " \u00e9 e\u0301 \"/\n"),
            "Nil": typed("boolean", False),
        }
        for key, text in edits.items():
            row = self.raw(key)
            assert row["editable"] and row["warning"] and row["group"].endswith("AdvancedFixture"), row
            action = self.checked(self.stage(row["id"], "set", text))[row["id"]]
            assert (action["valueType"], action["value"]) == ("typedText", text), action
            assert action["name"].endswith("AdvancedFixture › " + key) and action["before"] != action["after"]
        actions = self.checked(self.review())
        shown = {action["name"].rsplit(" ", 1)[1]: (action["before"], action["after"]) for action in actions.values()}
        assert shown["Number"] == ("4.5", "-0") and shown["NumericZero"] == ("0", "-inf")
        assert shown["LargeScalar"] == (str(2**100), "NaN (0x7ff0000000000002)")
        assert shown["NumericOne"] == ("1", str(2**101)) and shown["Binary"] == ("base64:/wA=", "base64:AP4=")
        assert shown["Nil"] == ("nil", "false")
        self.apply()
        saved = read_save(self.target).roots[0]["GameState"]["AdvancedFixture"]
        bits = {key: struct.pack("<d", saved[key]).hex() for key in ("Number", "LargeScalar", "NumericZero")}
        assert bits == {"Number": "0000000000000080", "LargeScalar": "020000000000f07f", "NumericZero": "000000000000f0ff"}
        assert saved["NumericOne"] == 2**101 and saved["Nil"] is False and saved["Text"] == " \u00e9 e\u0301 \"/\n"
        assert saved["Binary"].encode("utf-8", "surrogateescape") == b"\x00\xfe"
        assert self.path.read_bytes() == self.original

    def test_a_whole_table_is_editable_text_with_one_canonical_spelling(self):
        self.open()
        row = self.raw("Precision")
        detail = self.call("detail", entryId=row["id"])["row"]
        self.check(detail, ROW)
        text = detail["value"]
        # The original large integers, NaN bits and signed zero are all in the text.
        for exact in (str(2**100), str(2**1023), "010000000000f8ff", "020000000000f07f", "0000000000000080"):
            assert exact in text, exact
        # Submitting the unchanged text is not an edit, however it is laid out.
        assert self.checked(self.stage(row["id"], "set", text)) == {}
        assert self.checked(self.stage(row["id"], "set", json.dumps(json.loads(text), indent=3))) == {}
        changed = text.replace('"original"', '"changed"')
        action = self.checked(self.stage(row["id"], "set", changed.replace("\n", " ")))[row["id"]]
        assert action["value"] == changed and "changed" in action["after"] and "original" in action["before"]
        self.checked(self.stage(self.raw("Removed")["id"], "unset"))
        removed = self.checked(self.review())[self.raw("Removed")["id"]]
        assert removed["operation"] == "unset" and removed["value"] is None and removed["after"] == "Field removed"
        self.apply()
        saved = read_save(self.target).roots[0]["GameState"]["AdvancedFixture"]
        assert saved["Precision"]["Sibling"] == "changed" and "Removed" not in saved
        assert struct.pack("<d", saved["Precision"]["FloatBits"]["SignalingNaN"]).hex() == "020000000000f07f"

    def test_duplicate_records_stay_visible_and_read_only(self):
        twice = [(1.0, 5.0), (1.0, 6.0), ("Twin", "\udcff"), ("Twin", "second"), ("Alone", True)]
        self.path.write_bytes(save_bytes([{"GameState": {"TextLinesRecord": twice, "Raw": twice}, "CurrentRun": {}}]))
        self.original = self.path.read_bytes()
        self.open()
        for rows in (self.page("dialogue")["rows"], self.page("discover", "Twin")["rows"]):
            twins = [row for row in rows if not row["editable"]]
            assert twins and all(row["warning"] and row["operations"] == [] for row in twins), rows
        shown = [row["displayValue"] for row in self.page("discover", "Twin")["rows"] if row["valueType"] == "typedText"]
        assert sorted(shown) == ['"second"', "base64:/w=="], shown

    def test_invalid_typed_text_is_refused_by_reason_and_leaves_the_draft(self):
        self.open()
        entry = self.raw("Number")["id"]
        kept = self.checked(self.stage(entry, "set", typed("number", 8.25)))
        for text, reason in (
            ("8.25", TYPED_ERROR), ("", TYPED_ERROR), ("{\"luaType\":\"number\",\"value\":1,}", TYPED_ERROR),
            ("{\"luaType\":\"number\",\"value\":9007199254740993}", TYPED_ERROR),
            ("{\"luaType\":\"number\",\"value\":1e-999}", TYPED_ERROR),
            ("{\"luaType\":\"number\",\"luaType\":\"string\",\"value\":\"1\"}", TYPED_ERROR), (8.25, TYPED_ERROR),
            (typed("number", "8.25"), TYPE_ERROR), (typed("table", 1), TYPE_ERROR),
            (typed("string", "AP4", encoding="base64"), TYPE_ERROR),
        ):
            error = self.refused(self.stage, entry, "set", text)
            assert (error["code"], error["presentation"]) == ("invalid_request", reason), (text, error)
            assert self.checked(self.review()) == kept

    def test_unclear_selections_are_refused_and_change_nothing(self):
        opened = self.open()
        kept = self.checked(self.stage(GIFT, "set", 10))
        mine, key, other = dict(self.own), opened["source"], dict(opened["target"], relativePath="Profile3.sav")
        for command, params in (
            ("open", {"source": None}), ("open", {"source": key, "target": None}),
            ("open", {"source": key, "target": key, "snapshotId": None}),
            ("target", {"target": None}), ("target", {"target": other, "source": None}),
            ("target", {"target": other, "source": key}), ("target", {"target": other, "snapshotId": "earlier"}),
        ):
            error = self.refused(self.call, command, **({"contract": 1} if command == "open" else {}) | params)
            assert (error["code"], error["presentation"]) == (
                "invalid_request", "hades2.saveEditor.error.invalidQuery"), (command, params, error)
            assert self.own == mine and self.checked(self.review()) == kept, (command, params)
        # Only the target the workspace already had is written.
        self.apply()
        assert self.target.exists() and not self.path.with_name("Profile3.sav").exists()
        assert self.path.read_bytes() == self.original

    def test_only_operations_a_row_offers_are_staged(self):
        self.open()
        quest, raw = "quest:QuestHelpDora", self.raw("Number")["id"]
        assert self.call("detail", entryId=quest)["row"]["operations"] == ["set"]
        kept = self.checked(self.stage(GIFT, "set", 10))
        for entry, operation, value in (
            (quest, "setEnum", "Complete"), (quest, "unset", None), (GIFT, "setEnum", 11), (GIFT, "append", 11),
            (GIFT, "setMembership", True), (raw, "append", typed("number", 1)), (GIFT, None, 11), (GIFT, 1, 11),
            ("quest:NoSuchQuest", "set", "Complete"), ("", "set", 1),
        ):
            error = self.refused(self.stage, entry, operation, value)
            assert error["code"] == "invalid_request", (entry, operation, error)
            assert self.checked(self.review()) == kept, (entry, operation)

    def test_semantic_edit_reviews_its_linked_effect_and_keeps_it_across_a_new_target(self):
        opened = self.open()
        review = self.checked(self.stage(GIFT, "set", 10))
        action, = review.values()
        assert (action["valueType"], action["value"], action["before"], action["after"]) == ("integer", 10, "7", "10")
        assert [(e["before"], e["after"]) for e in action["effects"]] == [("11", "14")]
        # A choice crosses as a plain set; the module maps it to its own operation.
        choice = self.checked(self.stage("quest:QuestHelpDora", "set", "Complete"))["quest:QuestHelpDora"]
        assert choice["operation"] == "set" and choice["value"] == "Complete" and choice["after"] == "Complete"
        assert [(e["before"], e["after"]) for e in choice["effects"]] == [("No", "Yes")]
        target = {"rootId": "main", "relativePath": self.path.name}
        retargeted = self.call("target", target=target)
        assert retargeted["target"] == target and retargeted["domains"] == opened["domains"]
        assert self.checked(retargeted["review"]) == self.checked(self.review())
        chinese = self.checked(self.call("review", language="zh-CN"))
        assert chinese["quest:QuestHelpDora"]["after"] == "已完成" and chinese[GIFT]["value"] == 10
        stale = dict(self.own, baselineGeneration="earlier")
        for command in ("stage", "unstage", "cancel", "target", "apply"):
            error = self.refused(self.call, command, **stale, entryId=GIFT, operation="set", value=1, target=target)
            assert (error["code"], error["presentation"]) == ("stale_baseline", "host.saveEditor.staleBaseline"), command
        assert len(self.checked(self.call("unstage", entryId=GIFT))) == 1
        assert self.checked(self.cancel()) == {} and self.path.read_bytes() == self.original


def exercise(worker):
    CoreContract.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(CoreContract))
    if not result.wasSuccessful():
        raise SystemExit("Hades II Core Save Editor contract failed")
