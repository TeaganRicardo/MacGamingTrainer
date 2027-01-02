"""Passive expectations for the existing Hades catalog queries, not a search implementation."""

import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


# Ordered results frozen for the representative catalog and effect-name
# searches already covered by the retired Python lookup.
SEARCH_IDS = {
    "  ZEUS\tLightning Strike": [
        "AmmoBoltTrait",
        "PerfectDashBoltTrait",
        "ShieldLoadAmmo_ZeusRangedTrait",
        "ZeusBonusBoltTrait",
        "ZeusChargedBoltTrait",
        "ZeusRushTrait",
        "ZeusSecondaryTrait",
        "ZeusShoutTrait",
        "ZeusWeaponTrait",
    ],
    "普特洛克勒斯 patroclus": [
        "TemporaryDoorHealTrait_Patroclus",
        "TemporaryImprovedWeaponTrait_Patroclus",
        "UpgradedTemporaryLastStandHealTrait",
    ],
    "AmmoBoltTrait": ["AmmoBoltTrait"],
    "not-in-the-catalog": [],
    "宙斯 闪电攻击": ["ZeusWeaponTrait"],
    "Zeus 闪电": [
        "AmmoBoltTrait",
        "ImpactBoltTrait",
        "LightningCloudTrait",
        "ReboundingAthenaCastTrait",
        "ShieldLoadAmmo_ZeusRangedTrait",
        "ZeusBonusBoltTrait",
        "ZeusBonusBounceTrait",
        "ZeusChargedBoltTrait",
        "ZeusRangedTrait",
        "ZeusRushTrait",
        "ZeusSecondaryTrait",
        "ZeusShoutTrait",
        "ZeusWeaponTrait",
    ],
    "九头蛇轻饮·金典": ["TemporaryDoorHealTrait_Patroclus"],
    "HydraLite Gold": ["TemporaryDoorHealTrait_Patroclus"],
    "库克罗普斯肉干精选": ["TemporaryImprovedWeaponTrait_Patroclus"],
    "Cyclops Jerky Select": ["TemporaryImprovedWeaponTrait_Patroclus"],
    "冥河之抚·黑金": ["UpgradedTemporaryLastStandHealTrait"],
    "Touch of Styx Dark": ["UpgradedTemporaryLastStandHealTrait"],
}


def _read(directory, filename):
    return json.loads((directory / filename).read_text(encoding="utf-8"))


def ordered_catalog_labels(directory, language):
    rows = {
        "catalog": _read(directory, "catalog.json")["entries"],
        "resourceCatalog": _read(directory, "resource_catalog.json")["items"],
    }
    return {key: [[item["id"], item["names"][language]] for item in entries] for key, entries in rows.items()}


class HadesCatalogContract:
    def __init__(self, directory):
        data = _read(directory, "catalog.json")
        world = _read(directory, "world_catalog.json")
        self.entries = data["entries"]
        self.by_id = {item["id"]: item for item in self.entries}
        resource_text_ids = {"MetaPoints": "MetaPoint", "Gems": "Gem", "LockKeys": "LockKey",
                             "GiftPoints": "GiftPoint", "SuperGems": "SuperGem",
                             "SuperGiftPoints": "SuperGiftPoint", "SuperLockKeys": "SuperLockKey"}
        self.resources = [dict(id=row["id"], textId=resource_text_ids[row["id"]],
                               names=row["names"], descriptions=row["descriptions"])
                          for row in _read(directory, "resource_catalog.json")["items"]]
        self.common = {
            "traitNames": data["traitNames"],
            "traitDescriptions": data["traitDescriptions"],
            "worldRewards": [world["rewards"][key] for key in world["rewardOrder"]],
            "worldTerms": world["terms"],
            "worldDescriptions": world["descriptions"],
        }

    def result(self, params):
        language = params.get("language", "zh-CN")
        kind = params.get("kind", "all")
        query = params.get("query", "")
        if query:
            rows = [self.by_id[key] for key in SEARCH_IDS[query]]
        elif kind != "all":
            rows = [row for row in self.entries if row["kind"] == kind]
        else:
            rows = self.entries

        def display(row):
            fields = {"name": row["names"][language], "description": row["descriptions"][language]}
            if "sourceNames" in row:
                fields["sourceName"] = row["sourceNames"][language]
            return {**row, **fields}

        return {**self.common, "catalog": [display(row) for row in rows],
                "resourceCatalog": [display(row) for row in self.resources]}


def independent_reply(identity, request_id, result):
    return {**identity, "id": request_id, "ok": True, "type": "result",
            "targetScope": {"kind": "independent"}, "result": result}


def catalog_cases(identity, catalog, hello, detached):
    def request(rid, command="catalog", **params):
        return {"id": rid, "command": command, "params": params}

    cases = [(request("hi", "hello"), independent_reply(identity, "hi", hello))]
    queries = [{}, {"language": "en"}]
    queries.extend({"kind": kind} for kind in
                   ("boon", "hammer", "chaos", "curse", "temporary", "special", "keepsake", "companion", "aspect"))
    queries.extend({"query": query, **({"language": "en"} if query == "宙斯 闪电攻击" else {})} for query in SEARCH_IDS)
    for i, params in enumerate(queries):
        rid = str(i)
        cases.append((request(rid, **params), independent_reply(identity, rid, catalog.result(params))))
    for i, key in enumerate(("kind", "language", "query"), start=len(queries)):
        rid = str(i)
        cases.append((request(rid, **{key: None}), {
            **identity, "id": rid, "ok": False, "type": "result", "state": detached,
            "targetScope": {"kind": "observation"},
            "error": {"code": "invalid_value", "presentation": "hades.error.invalidValue"},
        }))
    cases.append(cases[1])  # The repeated large reply needs a fresh, consumable frame.
    cases.append((request("0", language="en"), {
        **identity, "id": "0", "ok": False, "type": "result",
        "error": {"code": "duplicate_conflict", "presentation": "host.backend.error.invalidRequest",
                  "diagnostic": "request id was reused with different content"},
    }))
    cases.append((request("profiles", "list_profiles"), independent_reply(identity, "profiles", {"profiles": []})))
    return cases


if __name__ == "__main__":
    # The existing macOS fixture builds the real Host and worker, then launches
    # this contract in an isolated interpreter without access to the old adapter.
    import gzip

    tests = Path(__file__).resolve().parent
    root = tests.parents[2]
    fixtures = tests / "fixtures"
    sys.path[:0] = [str(root / "Tools"), str(fixtures)]
    from hades_connected_vectors import METRIC_GATES
    from hades_storage_contract import exchange
    from manifest_contract import GameModuleManifest, HOST_PROTOCOL_VERSION, MINIMUM_HOST_PROTOCOL_VERSION

    host, worker, module = map(Path, sys.argv[1:4])
    label = sys.argv[4]
    manifest = GameModuleManifest.load(tests.parent / "module.json")
    identity = {"gameID": manifest.id, "protocolVersion": HOST_PROTOCOL_VERSION,
                "moduleProtocolVersion": manifest.module_protocol_version}
    hello = {"game": manifest.public_metadata(), "backendVersion": manifest.pack_version,
             "hostProtocolVersion": HOST_PROTOCOL_VERSION, "lifecycleEventsVersion": 1,
             "hostProtocolRange": {"minimum": MINIMUM_HOST_PROTOCOL_VERSION, "maximum": HOST_PROTOCOL_VERSION},
             "capabilities": ["file_channel_v1", "lifecycle_events_v1"]}

    # Reuse the fixed legacy detached profile projection. Before a status poll
    # the worker has not searched for an installation; the error reflects this.
    with gzip.open(fixtures / "hades_profile_contract.json.gz", "rt", encoding="utf-8") as proof:
        detached = dict(json.load(proof)["batches"][0]["replies"][0]["result"],
                        status="disconnected", releaseMetadataWarnings=[])
    detached["features"].update(dict.fromkeys(METRIC_GATES, False))
    # The archive predates these values; they start neutral.
    detached["features"].update(dict.fromkeys(
        ("chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier"), 1), infiniteCast=False)
    cases = catalog_cases(identity, HadesCatalogContract(tests.parent / "data"), hello, detached)
    if label == "moved-package":
        cases = cases[:2]
    requests, expected = zip(*cases, strict=True)
    with TemporaryDirectory(prefix="hades-catalog-") as isolated:
        home = Path(isolated)
        actual = exchange(home, host, worker, module, *requests)
        for item, observed, wanted in zip(requests, actual, expected, strict=True):
            assert observed == wanted, (label, item, [key for key in sorted(observed.keys() | wanted.keys())
                                                     if observed.get(key) != wanted.get(key)])
        assert not any((home / "Library/Application Support/MacGamingTrainer/hades").rglob("*.json"))
        print(f"Hades independent catalog: {label} {len(expected)} full Host replies match", flush=True)
    assert not {"core", "games", "debugger"}.intersection(sys.modules)
