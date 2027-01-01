"""Independent Hades I Save receipts and checkpoint inventories for offline fixtures."""

import gzip
from hashlib import sha256
import json
from pathlib import Path


def captured_results(name):
    with gzip.open(Path(__file__).with_name(name), "rt", encoding="utf-8") as stream:
        return json.load(stream)["results"]


DOMAIN_TITLES = {
    "en": dict(zip(("all", "resources", "progression", "equipment", "relationships", "narrative",
                    "statistics", "history", "advanced"),
                   ("All Content", "Permanent Resources", "Player Progression", "Weapons & Equipment",
                    "Relationships", "Story & Dialogue", "Statistics", "Run History", "Advanced"))),
    "zh-CN": dict(zip(("all", "resources", "progression", "equipment", "relationships", "narrative",
                       "statistics", "history", "advanced"),
                      ("全部内容", "永久资源", "角色成长", "武器与装备", "人物关系", "剧情与对话",
                       "统计", "历次逃脱记录", "高级"))),
}


# #2466 gave these Save Editor captions and warnings the game's own terms. Only
# the display text changed, so the frozen receipts are translated, not rewritten.
RENAMED_CAPTIONS = {
    "Encounter occurrence count cache": "Encounters started", "遭遇发生次数缓存": "遭遇战发生次数",
    "Encounter completion count cache": "Encounters completed", "遭遇完成次数缓存": "遭遇战完成次数",
    "Heat reward records by weapon and boss chamber": "Bounty records by weapon and boss chamber",
    "各兵器与首领的热度奖励记录": "各武器与首领的悬赏记录",
    "Heat reward record": "Bounty record", "热度奖励记录": "悬赏记录",
    "Target Heat threshold": "Target Heat", "挑战目标热度": "目标热度",
    "Ending Obol": "Ending Charon’s Obol", "结束时金币": "结束时卡戎金币",
    "宝典解锁页": "手稿解锁页", "冥界宝典记录": "冥界手稿记录", "当前宝典章节": "当前手稿章节",
    "各章当前宝典条目": "各章当前手稿条目", "宝典累计进度": "手稿累计进度",
    "兵器形态选择": "武器形态选择", "已解锁兵器": "已解锁武器", "兵器形态等级": "武器形态等级", "兵器": "武器",
    "已装备兵器": "已装备武器", "兵器记录": "武器记录", "各兵器成功逃脱次数": "各武器成功逃脱次数",
    "各兵器最快逃脱时间": "各武器最快逃脱时间", "各兵器最高热度": "各武器最高热度",
    "各兵器与首领的热度纪录": "各武器与首领的热度纪录",
    "下次装备的伙伴": "下次装备的伴偶", "伙伴解锁": "伴偶解锁", "信物遭遇计数": "信物遭遇战计数",
    "拳套解锁剧情标志": "双子之拳解锁剧情标志", "坚炮解锁剧情标志": "狮鹫坚炮解锁剧情标志",
    "房屋修整": "圣殿翻新", "已购房屋修整": "已购圣殿翻新",
}
RENAMED_WARNINGS = {
    "The complete gameplay impact is unknown. This writes the selected type and physical occurrence.":
        "The full effect on the game is unknown. This changes the selected saved value directly.",
    "此字段的完整游戏影响尚未确认；将按所选类型和物理位置写入。": "此字段对游戏的完整影响尚未确认；将直接修改所选的存档数值。",
    "Edits the stored value directly. A later native cache recalculation may replace it.":
        "Edits the saved value directly. The game may recalculate it later and replace it.",
    "直接修改保存的数值；游戏之后重新计算缓存时可能覆盖此值。": "直接修改保存的数值；游戏之后可能重新计算并覆盖此值。",
    "修改下次装备使用的形态记录；当前挑战角色的兵器和效果可在下方单独编辑。":
        "修改下次装备使用的形态记录；当前挑战角色的武器和效果可在下方单独编辑。",
}


def shipped_caption(text):
    """Translate every part of an owner path, keeping a part's own key or number suffix."""
    def part(name):
        base, mark, number = name.partition(" #")
        if not mark:
            base, mark, number = name.partition(" · ")
        return RENAMED_CAPTIONS.get(base, base) + mark + number
    return " › ".join(part(name) for name in text.split(" › "))


def editor_value(value):
    """Translate historical plain Lua scalars; preserve opaque authored tags verbatim."""
    if isinstance(value, dict) and "encoding" not in value:
        if value.get("luaType") == "nil":
            return None
        if value.get("luaType") in ("boolean", "number", "string") and "value" in value:
            return value["value"]
    return value


def stage_value(value):
    # Normal scalar edits speak the generic Pack wire. Invalid tags must stay
    # invalid, and encoded scalars/pair trees carry intentional raw evidence.
    if isinstance(value, dict) and set(value) == {"key", "value"}:
        return {key: stage_value(item) for key, item in value.items()}
    if isinstance(value, dict):
        kind = value.get("luaType")
        if kind == "nil" and set(value) == {"luaType"}:
            return None
        if set(value) == {"luaType", "value"}:
            scalar = value["value"]
            if ((kind == "boolean" and type(scalar) is bool)
                or (kind == "number" and (type(scalar) is float or
                    (type(scalar) is int and abs(scalar) <= 2**53)))
                or (kind == "string" and type(scalar) is str)):
                return scalar
    return value


def same_wire(actual, expected):
    # Python considers True == 1; the JSON wire does not.
    if isinstance(actual, bool) or isinstance(expected, bool):
        return actual is expected
    if isinstance(actual, dict) and isinstance(expected, dict):
        return actual.keys() == expected.keys() and all(same_wire(actual[k], expected[k]) for k in expected)
    if isinstance(actual, list) and isinstance(expected, list):
        return len(actual) == len(expected) and all(same_wire(a, e) for a, e in zip(actual, expected))
    return actual == expected


def pack_receipt(recorded, *, domain=None, language="en", row_domain=None):
    """Translate frozen historical expectations to the shipped wire, never from the current Worker."""
    if isinstance(recorded, list):
        return [pack_receipt(item, domain=domain, language=language, row_domain=row_domain) for item in recorded]
    if not isinstance(recorded, dict):
        return recorded
    result = dict(recorded)
    editing_row = "id" in recorded and "editable" in recorded and "operations" in recorded
    action = "id" in recorded and "operation" in recorded
    if editing_row or action:
        # #2445 renamed the localized MaxHealth caption, not the physical
        # Save field. Translate those exact historical display labels (including
        # its advanced key/owner captions), never raw values or game descriptions.
        if recorded["id"].startswith("p:"):
            renamed = {
                "Maximum life": "Max Life", "生命上限": "生命值上限",
                "生命上限 · 键": "生命值上限 · 键", "生命上限 · 3": "生命值上限 · 3",
            }
            for field in ("name", "englishName", "owner"):
                if result.get(field) in renamed:
                    result[field] = renamed[result[field]]
        for field in ("name", "englishName", "owner", "group"):
            if isinstance(result.get(field), str):
                result[field] = shipped_caption(result[field])
        if result.get("warning") in RENAMED_WARNINGS:
            result["warning"] = RENAMED_WARNINGS[result["warning"]]
        if "effects" in result:
            result["effects"] = [{**effect, "name": shipped_caption(effect["name"])} for effect in result["effects"]]
        if "typedValue" in result:
            value = editor_value(result.pop("typedValue"))
            if "typedKey" in result:
                value = {"key": editor_value(result.pop("typedKey")), "value": value}
            result["value"] = value
            if isinstance(value, dict):
                result["valueType"] = "object"
        if editing_row:
            if row_domain is not None:
                result["domain"] = row_domain
            elif domain is None:
                # Detail can be a semantic row or a physical occurrence.
                prefix = result["id"].split(":")[0]
                semantic = {"resource": "resources", "mirror": "progression", "traitTaken": "progression",
                            "aspectSelection": "equipment", "aspectRank": "equipment", "companionLevel": "equipment",
                            "prophecyStatus": "narrative", "prophecyViewed": "narrative", "questClaim": "narrative"}
                if prefix == "record":
                    result["domain"] = "resources" if result["id"].startswith("record:CaughtFish:") else "statistics"
                else:
                    result["domain"] = semantic.get(prefix, "advanced")
            else:
                result["domain"] = domain
            result["choices"] = [
                {**choice, **({"value": editor_value(choice["value"])} if "value" in choice else {})}
                for choice in result.get("choices", [])
            ]
            if "append" in recorded["operations"]:
                result["appendDefaults"] = {"key": "", "value": ""}
            if domain == "advanced" and recorded.get("hasChildren") is True:
                result["navigation"] = recorded["id"]
        return result
    if "domains" in result:
        result["domains"] = [{"id": item, "title": DOMAIN_TITLES[language][item]} for item in result["domains"]]
    if "breadcrumbs" in result:
        result["breadcrumbs"] = [{**crumb, "name": shipped_caption(crumb["name"])} for crumb in result["breadcrumbs"]]
    if "rows" in result:
        # An advanced query presents the root and navigation in addition to exact
        # physical breadcrumbs, unlike an ordinary semantic owner page.
        if domain == "advanced":
            result["breadcrumbs"] = [{"title": DOMAIN_TITLES[language]["advanced"]}] + [
                {"title": crumb["name"], "navigation": crumb["id"]} for crumb in result["breadcrumbs"]]
            if isinstance(recorded["parentId"], str):
                result["navigation"] = recorded["parentId"]
        result["rows"] = pack_receipt(recorded["rows"], domain=domain, language=language, row_domain=domain or "advanced")
    if "row" in result:
        result["row"] = pack_receipt(recorded["row"], domain=domain, language=language)
    if "actions" in result:
        result["actions"] = pack_receipt(recorded["actions"], domain=domain, language=language)
    if "review" in result:
        result["review"] = pack_receipt(recorded["review"], domain=domain, language=language)
    return result


def check_receipt(actual, recorded, *, domain=None, language="en", label="receipt"):
    expected = pack_receipt(recorded, domain=domain, language=language)
    assert same_wire(actual, expected), (label, actual, expected)


def check_results(opened, actual, expected, requests=()):
    parameters = {item["id"]: item["params"] for item in requests}
    for label, saved in expected.items():
        reply = actual[label]
        assert reply["ok"], (label, reply)
        result = json.dumps(reply["result"]).replace(opened["baselineGeneration"], "$generation").replace(
            opened["workspaceId"], "$workspace")
        params = parameters.get(label, {})
        check_receipt(json.loads(result), saved, domain=params.get("domain"),
                      language=params.get("language", "en"), label=label)


def verified_checkpoint(snapshots, snapshot_id):
    checkpoint = snapshots / snapshot_id
    inventory = json.loads((checkpoint / "manifest.json").read_bytes())
    assert (inventory["schemaVersion"], inventory["gameId"], inventory["snapshotId"]) == (1, "hades", snapshot_id)
    files = checkpoint / "files"
    listed = {files / row["rootId"] / row["relativePath"]: row for row in inventory["files"]}
    assert len(listed) == len(inventory["files"])
    assert {path for path in files.rglob("*") if path.is_file()} == listed.keys()
    for path, row in listed.items():
        data = path.read_bytes()
        assert (len(data), sha256(data).hexdigest()) == (row["size"], row["sha256"])
    return files


def typed_counter(value):
    if isinstance(value, bool):
        return {"luaType": "boolean", "value": value}
    return {"luaType": "number", "value": float(value)}
