"""Generate versioned Hades II Save Editor identities from installed Lua.

Usage: python3 Modules/hades2/tools/generate_hades2_save_ids.py PATH/TO/Content/Scripts
Prints the native identity module to stdout. Re-run against the supported game
build, inspect the diff, then replace save_native_ids.py and format it with
`python3 Tools/python_static_checks.py --format`. Then render Swift's resource
catalog from those same generated IDs with `--swift-resources` (no scripts path).
The --swift-history option emits objective and history metadata from the same catalogs.
"""

import argparse
import hashlib
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
from pprint import pformat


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
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2.save_investigation import _ASSIGN, _braces, _masked

    interactions, objectives, hashes, inheritance = defaultdict(set), {}, {}, {}
    direct_interactions = set()
    for path in sorted(scripts.glob("*Data*.lua")):
        source, digest = read(path)
        if "SpecialInteractFunctionName" not in source and path.name != "ObjectiveData.lua":
            continue
        hashes[path.name] = digest
        masked = _masked(source, lua=True)
        parents = {}
        pairs = _braces(masked, parents)
        keys = {match.start(2): match.group(1) for match in _ASSIGN.finditer(masked)}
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


def swift_resources():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2.save_native_ids import QUEST_IDS, RESOURCE_IDS

    print("// Generated by generate_hades2_save_ids.py --swift-resources from save_native_ids.")
    print("extension Hades2SaveCodec {")
    for name, ids in (("resourceIDs", RESOURCE_IDS), ("questIDs", QUEST_IDS)):
        print(f"    static let {name} = [")
        for row in render(sorted(ids)).splitlines():
            print("    " + row)
        print("    ]")
    print("}")


def swift_history():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2.save_history import _GATHERING, _RESULTS, _TRAIT_MEASURES
    from games.hades2.save_native_ids import OBJECTIVE_IDS, OBJECTIVE_LOCALIZATION_IDS

    def pair(labels):
        return "(" + ", ".join(json.dumps(label, ensure_ascii=False) for label in labels) + ")"

    print("// Generated by generate_hades2_save_ids.py --swift-history from save_history.")
    print("extension Hades2SaveHistory {")
    print("    static let objectiveKeys: [(String, String)] = [")
    for key in sorted(OBJECTIVE_IDS):
        print(f'        ("{key}", "{OBJECTIVE_LOCALIZATION_IDS.get(key, "Objective_" + key)}"),')
    print("    ]")
    print("    static let outcomes: [Int: Label] = [")
    for value, labels in _RESULTS.items():
        print(f"        {value}: {pair(labels)},")
    print("    ]")
    print("    static let lifetime: [(String, Label)] = [")
    for key, labels in _TRAIT_MEASURES.items():
        print(f'        ("{key}", {pair(labels)}),')
    print("    ]")
    print("    static let gathering: [(String, Label, [(String, Label)])] = [")
    for group, (title, fields) in _GATHERING.items():
        print(f'        ("{group}", {pair(title)}, [')
        for key, labels in fields.items():
            print(f'            ("{key}", {pair(labels)}),')
        print("        ]),")
    print("    ]\n}")


def swift_arcana():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2.save_arcana import CARDS, LAYOUT, _CACHE_LABELS

    print("// Generated by generate_hades2_save_ids.py --swift-arcana from save_arcana.")
    print("extension Hades2SaveArcana {")
    print("    static let cards: [(name: String, cost: Int, rule: Rule?)] = [")
    for row in LAYOUT:
        for name in row:
            cost, rule = CARDS[name]
            kind = "." + rule if rule else "nil"
            print(f'        ("{name}", {cost}, {kind}),')
    print("    ]")
    print("    static let caches: [(key: String, en: String, zh: String)] = [")
    for key, (en, zh) in _CACHE_LABELS.items():
        print(f'        ("{key}", "{en}", "{zh}"),')
    print("    ]\n}")


def swift_equipment():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2 import save_equipment as source

    print("// Generated by generate_hades2_save_ids.py --swift-equipment from save_equipment.")
    print("extension Hades2SaveEquipment {")
    print("    static let weapons: [(name: String, aspects: [String])] = [")
    for key, aspects in source._WEAPONS.items():
        print(f'        ("{key}", {json.dumps(aspects)}),')
    print("    ]")
    print("    static let tools = " + json.dumps(source._TOOLS))
    print("    static let familiars: [(name: String, tool: String, tooltip: String, upgrades: [String])] = [")
    for key in source._FAMILIARS:
        tool = source._FAMILIAR_TOOLS[key]
        tooltip = source._FAMILIAR_DESCRIPTION_IDS[key]
        print(f'        ("{key}", "{tool}", "{tooltip}", {json.dumps(source._FAMILIAR_UPGRADES[key])}),')
    print("    ]\n}")


def swift_relationships():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2 import save_long_term as source

    print("// Generated by generate_hades2_save_ids.py --swift-relationships from save_long_term.")
    print("extension Hades2SaveRelationships {")
    print("    static let conversations: Set<String> = [")
    for key in sorted(source._CONVERSATION_HOSTS):
        print(f'        "{key}",')
    print("    ]")
    only = sorted(source.NPC_INTERACTION_IDS - source._CONVERSATION_HOSTS)
    print("    static let storedOnly: Set<String> = " + json.dumps(only))
    print("    static let special: [String: [String]] = [")
    for key, names in sorted(source.SPECIAL_INTERACTION_FUNCTIONS.items()):
        print(f'        "{key}": {json.dumps(names)},')
    print("    ]")
    for name, items in (("actions", source._SPECIAL_ACTIONS), ("contexts", source._INTERACTION_CONTEXTS),
                        ("owners", source._INTERACTION_OWNERS)):
        print(f"    static let {name}: [String: Title] = [")
        for key, (identity, cn, en) in sorted(items.items()):
            source_id = json.dumps(identity) if identity else "nil"
            print(f'        "{key}": ({source_id}, {json.dumps(cn, ensure_ascii=False)}, {json.dumps(en, ensure_ascii=False)}),')
        print("    ]")
    print("}")


def swift_narrative():
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "Backend"))
    from games.hades2 import save_narrative as source

    print("// Generated by generate_hades2_save_ids.py --swift-narrative from save_narrative.")
    print("import Foundation")
    print("extension Hades2SaveNarrative {")
    print("    // Authored playback identities for read-only scene investigation.")
    print('    static let storyIDs = Set("""')
    print(render_words(sorted(source.STORY_RESET_TEXT_IDS)))
    print('""".split(whereSeparator: { $0.isWhitespace }).map { Data($0.utf8) })')
    print("    static let flagNames: [Data: Flag] = [")
    for key, (group, cn, en) in sorted(source._FLAG_DESCRIPTORS.items()):
        values = (cn, en, *source._GROUP_NAMES[group])
        fields = ", ".join(json.dumps(item, ensure_ascii=False) for item in values)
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
    supported = json.loads((Path(__file__).resolve().parents[1] / "module.json").read_text(encoding="utf-8"))["supportedBuild"]
    parser.add_argument("--version", default="1." + supported["bundleVersion"])
    parser.add_argument("--steam-build", default=supported["steamBuildID"])
    args = parser.parse_args()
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

    print(
        f'"""Native Save Editor identities, generated from Hades II {args.version} / Steam {args.steam_build}.\n\n'
        f'QuestData.lua SHA-256 {quest_hash}\n'
        f'ResourceData.lua SHA-256 {resource_hash}\n'
        f'ObjectiveData.lua SHA-256 {objective_hash}\n'
        f'NPCData*.lua bundle SHA-256 {npc_hash}\n'
        'Quest IDs come from QuestOrderData; resources are top-level ResourceData entries\n'
        'excluding abstract Base* templates. Recheck these IDs on target-build changes.\n'
        '"""\n\n'
        f'QUEST_IDS = frozenset((\n{render(quests)}\n))\n\n'
        f'RESOURCE_IDS = frozenset((\n{render(resources)}\n))'
    )
    print(
        f'\nNPC_INTERACTION_IDS = frozenset((\n{render(npcs)}\n))\n\n'
        f'OBJECTIVE_IDS = frozenset((\n{render(objectives)}\n))'
    )
    print("\n# Native handler/description references; display text stays in official localization.")
    for name, value in (("SAVE_FIELD_SOURCE_SHA256", meaning_hashes),
                        ("SPECIAL_INTERACTION_FUNCTIONS", interactions),
                        ("OBJECTIVE_LOCALIZATION_IDS", objective_names)):
        print("\n" + name + " = " + pformat(value, width=110, sort_dicts=True))

    print(
        "\n# Native StoryResetData.TextLines from target "
        f"{args.version} / Steam {args.steam_build}.\n"
        "# The snapshot's installed_source_hashes.json owns the verified source digest.\n"
        "# A native-authored reset target is necessary, not sufficient, to authorize an\n"
        "# individual edit: companion narrative/gift/run owners are validated separately.\n"
        f'STORY_RESET_TEXT_IDS = frozenset("""\n{render_words(reset_text)}\n""".split())'
    )


if __name__ == "__main__":
    main()
