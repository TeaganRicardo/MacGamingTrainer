"""Generate versioned Hades II Save Editor identities from installed Lua.

Usage: python3 Modules/hades2/tools/generate_hades2_save_ids.py PATH/TO/Content/Scripts
Prints the native identity catalog as JSON. Re-run against the supported build,
inspect the diff, and replace data/save_native_ids.json. Then render Swift's
resource catalog from it with `--swift-resources`. Other Swift modes also use
the checked-in `data/save_editor_metadata.json` catalog. None imports the legacy Backend.
"""

import argparse
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
import re
from collections import defaultdict
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

MODULE = Path(__file__).resolve().parents[1]
DATA = MODULE / "data"


def read(path):
    data = path.read_bytes()
    # Parse every native Lua file with the same line boundaries regardless of
    # its on-disk newline convention. Provenance still hashes the original bytes.
    source = data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    return source, hashlib.sha256(data).hexdigest()


def quest_ids(source):
    match = re.search(r"(?ms)^QuestOrderData\s*=\s*\{(.*?)^\}", source)
    if not match:
        raise ValueError("QuestOrderData not found")
    return re.findall(r'(?m)^\s*"(Quest[A-Za-z0-9_]+)"\s*,?', match.group(1))


def resource_ids(source):
    marker = re.search(r"(?m)^ResourceDisplayOrderData\s*=", source)
    if marker is None:
        raise ValueError("ResourceData boundary not found")
    # Run-only resources (for example Money) are cleared at the native
    # death/reset boundary and must not appear as persisted inventory.
    scope = source[:marker.start()]
    entries = list(re.finditer(
        r"(?m)^\t([A-Za-z][A-Za-z0-9_]*)\s*=\s*\n\s*\{",
        scope,
    ))
    persistent = []
    for index, entry in enumerate(entries):
        name = entry.group(1)
        if name.startswith("Base"):
            continue
        end = entries[index + 1].start() if index + 1 < len(entries) else len(scope)
        body = scope[entry.end():end]
        if re.search(r"(?m)^\t\tRunResource\s*=\s*true\b", body):
            continue
        persistent.append(name)
    return persistent


def objective_ids(source):
    section = source.split("ObjectiveSetData =", 1)[0]
    direct = re.findall(r"(?m)^\t([A-Za-z_][A-Za-z0-9_]*)\s*=", section)
    arrays = re.findall(
        r"(?ms)^\t\tObjectives\s*=\s*\n\t\t\{(.*?)^\t\t\},",
        source,
    )
    referenced = [
        name for body in arrays
        for name in re.findall(
            r'(?m)^\s*"([A-Za-z][A-Za-z0-9_]*)"\s*[,;]?\s*$',
            body,
        )
    ]
    return sorted(set(direct) | set(referenced))


def story_reset_text_ids(source):
    section = re.search(r"(?ms)^\s*TextLines\s*=\s*\{(.*?)^\s*\},", source)
    if section is None:
        raise ValueError("StoryResetData.TextLines not found")
    # Lua long comments can contain disabled entries; support --[[...]]
    # and --[=[...]=] without treating their contents as active IDs.
    active = re.sub(r"--\[(=*)\[[\s\S]*?\]\1\]", "", section.group(1))
    return sorted(set(re.findall(
        r'(?m)^[ \t]*"([A-Za-z0-9_]+)"[ \t]*,?[ \t]*(?:--[^\r\n]*)?$',
        active,
    )))


def npc_ids(scripts):
    keys = set()
    source_hash = hashlib.sha256()
    files = sorted(scripts.glob("NPCData*.lua"))
    if not files:
        raise ValueError("Native NPCData files not found")
    for path in files:
        source, _ = read(path)
        source_hash.update(path.name.encode("utf-8"))
        source_hash.update(b"\0")
        source_hash.update(path.read_bytes())
        source_hash.update(b"\0")
        keys.update(re.findall(
            r"(?m)^\t(NPC_[A-Za-z0-9_]+)\s*=\s*\n\s*\{", source
        ))
    templates = {"NPC_3DGhostAlt", "NPC_Giftable", "NPC_Neutral", "NPC_LightRanged"}
    return sorted(keys - templates), source_hash.hexdigest()


def field_meanings(scripts):
    path = MODULE / "data_tools/source_tables.py"
    spec = spec_from_file_location("hades2_source_tables", path)
    if spec is None or spec.loader is None:
        raise ImportError(f"Cannot load Hades II source table reader: {path}")
    tables = module_from_spec(spec)
    spec.loader.exec_module(tables)

    interactions, objectives, hashes, inheritance = defaultdict(set), {}, {}, {}
    direct_interactions = set()
    for path in sorted(scripts.glob("*Data*.lua")):
        source, digest = read(path)
        if "SpecialInteractFunctionName" not in source and path.name != "ObjectiveData.lua":
            continue
        hashes[path.name] = digest
        masked = tables.mask_source(source, lua=True)
        parents = {}
        pairs = tables.brace_pairs(masked, parents)
        keys = {match.start(2): match.group(1) for match in tables.ASSIGN.finditer(masked)}
        properties = defaultdict(dict)
        def container(position):
            return max((start for start, end in pairs.items() if start < position < end), default=None)

        for match in re.finditer(r'\bInheritFrom\s*=\s*\{([^{}]*)\}', source):
            if masked[match.start():match.start() + 11] != "InheritFrom":
                continue
            key = keys.get(container(match.start()), "")
            if key.startswith("NPC_") or key.endswith("Familiar"):
                inheritance[key] = re.findall(r'"([^"]+)"', match.group(1))
        for match in re.finditer(r'\b(Name|SpecialInteractFunctionName|Description)\s*=\s*"([^"\n]+)"', source):
            if masked[match.start():match.start() + len(match.group(1))] != match.group(1):
                continue
            opening = container(match.start())
            if opening is not None:
                properties[opening][match.group(1)] = match.group(2)
        for opening, fields in properties.items():
            if path.name == "ObjectiveData.lua" and "Description" in fields:
                key = keys.get(opening)
                if key in objective_ids(source):
                    objectives[key] = fields["Description"]
            handler = fields.get("SpecialInteractFunctionName")
            if handler is None:
                continue
            cursor = opening
            while cursor is not None:
                name = properties.get(cursor, {}).get("Name")
                key = keys.get(cursor, "")
                if name or key.startswith("NPC_") or key.endswith("Familiar"):
                    identity = name or key
                    interactions[identity].add(handler)
                    if cursor == opening:
                        direct_interactions.add(identity)
                    break
                if cursor == opening and key and key not in ("Args", "OverwriteSelf", "SingingOverwriteSelf", "InspectPoint"):
                    interactions[key].add(handler)
                    break
                cursor = parents[cursor]
    def inherited(key, active):
        if key in active:
            raise ValueError("Cyclic native interaction inheritance: " + key)
        handlers = set(interactions.get(key, ()))
        if key not in direct_interactions:
            for parent in inheritance.get(key, ()):
                handlers.update(inherited(parent, active | {key}))
        return handlers

    for key in inheritance:
        handlers = inherited(key, set())
        if handlers:
            interactions[key].update(handlers)
    return {key: tuple(sorted(value)) for key, value in sorted(interactions.items())}, dict(sorted(objectives.items())), hashes


def render(items):
    lines = []
    for start in range(0, len(items), 5):
        lines.append("    " + ", ".join(json.dumps(name) for name in items[start:start + 5]) + ",")
    return "\n".join(lines)


def render_words(items):
    return "\n".join(" ".join(items[start:start + 8]) for start in range(0, len(items), 8))


def read_catalog():
    return json.loads((DATA / "save_native_ids.json").read_text(encoding="utf-8"))


def read_metadata(family):
    return json.loads((DATA / "save_editor_metadata.json").read_text(encoding="utf-8"))[family]


def swift_resources():
    catalog = read_catalog()
    print("// Generated by generate_hades2_save_ids.py --swift-resources from save_native_ids.")
    print("extension Hades2SaveCodec {")
    for name, ids in (("resourceIDs", catalog["resourceIDs"]), ("questIDs", catalog["questIDs"])):
        print(f"    static let {name} = [")
        for row in render(sorted(ids)).splitlines():
            print("    " + row)
        print("    ]")
    print("}")


_worker_localizations = {"en": {}, "zh-CN": {}}


def localized_pair(identity, chinese, english, *, english_first=False):
    key = "hades2.worker.generated." + identity
    for language, value in (("zh-CN", chinese), ("en", english)):
        values = _worker_localizations[language]
        assert key not in values or values[key] == value, key
        values[key] = value
    languages = ("en", "zh-CN") if english_first else ("zh-CN", "en")
    return ", ".join(f'BackendFiles.localizedText("{key}", "{language}")' for language in languages)


def worker_localizations():
    with redirect_stdout(StringIO()):
        swift_history()
        swift_arcana()
        swift_relationships()
        swift_narrative()
    print(json.dumps(_worker_localizations, ensure_ascii=False, indent=2))


def swift_history():
    catalog = read_catalog()
    metadata = read_metadata("history")
    objective_names = catalog["objectiveLocalizationIDs"]

    def pair(identity, labels):
        return "(" + localized_pair("history." + identity, *labels) + ")"

    print("// Generated by generate_hades2_save_ids.py --swift-history from save_history.")
    print("extension Hades2SaveHistory {")
    print("    static let objectiveKeys: [(String, String)] = [")
    for key in sorted(catalog["objectiveIDs"]):
        print(f'        ("{key}", "{objective_names.get(key, "Objective_" + key)}"),')
    print("    ]")
    print("    static let outcomes: [Int: Label] = [")
    for value, labels in metadata["outcomes"].items():
        print(f"        {value}: {pair('outcome.' + str(value), labels)},")
    print("    ]")
    print("    static let lifetime: [(String, Label)] = [")
    for key, labels in metadata["lifetime"].items():
        print(f'        ("{key}", {pair("lifetime." + key, labels)}),')
    print("    ]")
    print("    static let gathering: [(String, Label, [(String, Label)])] = [")
    for group, (title, fields) in metadata["gathering"].items():
        print(f'        ("{group}", {pair("gathering." + group, title)}, [')
        for key, labels in fields.items():
            print(f'            ("{key}", {pair("gathering." + group + "." + key, labels)}),')
        print("        ]),")
    print("    ]\n}")


def swift_arcana():
    metadata = read_metadata("arcana")

    print("// Generated by generate_hades2_save_ids.py --swift-arcana from save_arcana.")
    print("extension Hades2SaveArcana {")
    print("    static let cards: [(name: String, cost: Int, rule: Rule?)] = [")
    for row in metadata["layout"]:
        for name in row:
            cost, rule = metadata["cards"][name]
            kind = "." + rule if rule else "nil"
            print(f'        ("{name}", {cost}, {kind}),')
    print("    ]")
    print("    static let caches: [(key: String, en: String, zh: String)] = [")
    for key, (en, zh) in metadata["caches"].items():
        print(f'        ("{key}", {localized_pair("arcana." + key, zh, en, english_first=True)}),')
    print("    ]\n}")


def swift_equipment():
    metadata = read_metadata("equipment")

    print("// Generated by generate_hades2_save_ids.py --swift-equipment from save_equipment.")
    print("extension Hades2SaveEquipment {")
    print("    static let weapons: [(name: String, aspects: [String])] = [")
    for key, aspects in metadata["weapons"].items():
        print(f'        ("{key}", {json.dumps(aspects)}),')
    print("    ]")
    print("    static let tools = " + json.dumps(metadata["tools"]))
    print("    static let familiars: [(name: String, tool: String, tooltip: String, upgrades: [String])] = [")
    for key in metadata["familiars"]:
        tool = metadata["familiarTools"][key]
        tooltip = metadata["familiarDescriptions"][key]
        print(f'        ("{key}", "{tool}", "{tooltip}", {json.dumps(metadata["familiarUpgrades"][key])}),')
    print("    ]\n}")


def swift_relationships():
    metadata = read_metadata("relationships")
    catalog = read_catalog()
    npc_ids = set(catalog["npcInteractionIDs"])
    conversations = npc_ids - set(metadata["nonConversationHosts"])

    print("// Generated by generate_hades2_save_ids.py --swift-relationships from save_long_term.")
    print("extension Hades2SaveRelationshipLabels {")
    print("    static let conversations: Set<String> = [")
    for key in sorted(conversations):
        print(f'        "{key}",')
    print("    ]")
    only = sorted(npc_ids - conversations)
    print("    static let storedOnly: Set<String> = " + json.dumps(only))
    print("    static let special: [String: [String]] = [")
    for key, names in sorted(catalog["specialInteractionFunctions"].items()):
        print(f'        "{key}": {json.dumps(names)},')
    print("    ]")
    for name, key in (("actions", "actionLabels"), ("contexts", "contextLabels"), ("owners", "ownerLabels")):
        items = metadata[key]
        print(f"    static let {name}: [String: Title] = [")
        for key, (identity, cn, en) in sorted(items.items()):
            source_id = json.dumps(identity) if identity else "nil"
            print(f'        "{key}": ({source_id}, {localized_pair("relationships." + name + "." + key, cn, en)}),')
        print("    ]")
    print("}")


def swift_narrative():
    metadata = read_metadata("narrative")

    print("// Generated by generate_hades2_save_ids.py --swift-narrative from save_narrative.")
    print("import Foundation")
    print("extension Hades2SaveNarrative {")
    print("    // Supported TextLines identities. Reset also requires current source membership and valid saved owners.")
    print('    static let storyIDs = Set("""')
    print(render_words(sorted(read_catalog()["storyResetTextIDs"])))
    print('""".split(whereSeparator: { $0.isWhitespace }).map { Data($0.utf8) })')
    print("    static let flagNames: [Data: Flag] = [")
    for key, (group, cn, en) in sorted(metadata["flagDescriptors"].items()):
        fields = localized_pair("narrative.flag." + key, cn, en) + ", " + localized_pair("narrative.group." + group, *metadata["groupLabels"][group])
        print(f'        Data("{key}".utf8): ({fields}),')
    print("    ]")
    print("}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scripts", type=Path, nargs="?", help="Installed Content/Scripts directory")
    swift = parser.add_mutually_exclusive_group()
    swift.add_argument("--swift-resources", action="store_true", help="Print Hades2SaveResources.generated.swift")
    swift.add_argument("--swift-history", action="store_true", help="Print Hades2SaveHistory.generated.swift")
    swift.add_argument("--swift-arcana", action="store_true", help="Print Hades2SaveArcana.generated.swift")
    swift.add_argument("--swift-equipment", action="store_true", help="Print Hades2SaveEquipment.generated.swift")
    swift.add_argument("--swift-relationships", action="store_true", help="Print Hades2SaveRelationships.generated.swift")
    swift.add_argument("--swift-narrative", action="store_true", help="Print Hades2SaveNarrative.generated.swift")
    swift.add_argument("--worker-localizations", action="store_true", help="Print generated Worker localization entries")
    args = parser.parse_args()
    if args.worker_localizations:
        return worker_localizations()
    if args.swift_resources:
        return swift_resources()
    if args.swift_history:
        return swift_history()
    if args.swift_arcana:
        return swift_arcana()
    if args.swift_equipment:
        return swift_equipment()
    if args.swift_relationships:
        return swift_relationships()
    if args.swift_narrative:
        return swift_narrative()
    if args.scripts is None:
        parser.error("pass a scripts directory, --swift-resources, --swift-history, --swift-arcana, --swift-equipment, --swift-relationships or --swift-narrative")

    quests_source, quest_hash = read(args.scripts / "QuestData.lua")
    resources_source, resource_hash = read(args.scripts / "ResourceData.lua")
    objectives_source, objective_hash = read(args.scripts / "ObjectiveData.lua")
    reset_source, _ = read(args.scripts / "StoryResetData.lua")
    quests = quest_ids(quests_source)
    resources = resource_ids(resources_source)
    objectives = objective_ids(objectives_source)
    reset_text = story_reset_text_ids(reset_source)
    npcs, npc_hash = npc_ids(args.scripts)
    interactions, objective_names, meaning_hashes = field_meanings(args.scripts)

    for label, values in (
        ("quests", quests), ("resources", resources),
        ("objectives", objectives), ("NPCs", npcs),
        ("story-reset dialogue", reset_text),
    ):
        if not values or len(values) != len(set(values)):
            raise ValueError("Missing or duplicated native " + label + " identity")

    print(json.dumps({
        "sourceSHA256": {
            "QuestData.lua": quest_hash,
            "ResourceData.lua": resource_hash,
            "ObjectiveData.lua": objective_hash,
            "NPCData*.lua": npc_hash,
        },
        "fieldSourceSHA256": meaning_hashes,
        "questIDs": sorted(quests),
        "resourceIDs": sorted(resources),
        "npcInteractionIDs": npcs,
        "objectiveIDs": objectives,
        "storyResetTextIDs": reset_text,
        "specialInteractionFunctions": interactions,
        "objectiveLocalizationIDs": objective_names,
    }, indent=2))


if __name__ == "__main__":
    main()
