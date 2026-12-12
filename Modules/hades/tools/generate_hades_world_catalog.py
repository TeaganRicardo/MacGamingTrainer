#!/usr/bin/env python3
"""Freeze supported Hades room rewards and native bilingual world terms."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
MODULE_ROOT = Path(__file__).resolve().parents[1]
_TOOLS_DIR = Path(__file__).resolve().parent
if str(_TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(_TOOLS_DIR))

from generate_hades_catalog import render_description, render_text, text_records
OUTPUT = MODULE_ROOT / 'backend/world_catalog.json'
OLYMPIANS = ('ZeusUpgrade', 'PoseidonUpgrade', 'AthenaUpgrade', 'AphroditeUpgrade',
             'AresUpgrade', 'ArtemisUpgrade', 'DionysusUpgrade', 'DemeterUpgrade')
LOOT = (*OLYMPIANS, 'HermesUpgrade', 'WeaponUpgrade', 'StackUpgrade', 'TrialUpgrade')
META_DROPS = ('RoomRewardMetaPointDrop', 'GemDrop', 'LockKeyDrop', 'GiftDrop',
              'SuperGemDrop', 'SuperLockKeyDrop', 'SuperGiftDrop')
CONSUMABLES = (*META_DROPS, 'RoomRewardMaxHealthDrop', 'RoomRewardMoneyDrop')
# Generate-reward rows follow the Hades II resident catalog's classification:
# Olympian gods and Hermes are Olympian boon loot; Hammer, Pom, Centaur Heart
# and Obol are standard pickups, permanent resources are meta pickups; Chaos is
# a character reward grouped under its native NPC. Sections without a native
# title take a Trainer-owned bilingual label from the frontend.
GROUPS = {
    **{identifier: ('olympian', 'olympians') for identifier in (*OLYMPIANS, 'HermesUpgrade')},
    **{identifier: ('pickup', 'standardDrops') for identifier in
       ('WeaponUpgrade', 'StackUpgrade', 'RoomRewardMaxHealthDrop', 'RoomRewardMoneyDrop')},
    **{identifier: ('pickup', 'metaResources') for identifier in META_DROPS},
    'TrialUpgrade': ('special', 'chaos'),
}
SECTION_TEXT_IDS = {'chaos': 'NPC_Chaos_01'}
TERMS = {'trove': 'ChallengeSwitch', 'well': 'Store_Title', 'purge': 'SellTrait_Title',
         'fishing': 'FishingPoint', 'chaos': 'HealthGate'}
# The door reward IDs are distinct from their official resource-help IDs.
# ConsumableData.lua ties these IDs to the resource or health they actually grant.
REWARD_DESCRIPTION_IDS = {
    'RoomRewardMetaPointDrop': 'MetaPoint', 'GemDrop': 'Gem', 'LockKeyDrop': 'LockKey',
    'GiftDrop': 'GiftPoint', 'SuperGemDrop': 'SuperGem', 'SuperLockKeyDrop': 'SuperLockKey',
    'SuperGiftDrop': 'SuperGiftPoint', 'RoomRewardMaxHealthDrop': 'HealthUp_Small',
    'RoomRewardMoneyDrop': 'Currency',
}
OCCURRENCE_DESCRIPTION_IDS = {
    'npc:Sisyphus': 'NPC_Sisyphus_01', 'npc:Eurydice': 'NPC_Eurydice_01',
    'npc:Patroclus': 'NPC_Patroclus_01', 'npc:Thanatos': 'NPC_Thanatos_01',
    'shop:Charon': 'NPC_Charon_01',
}
SCRIPTS = ('RoomManager.lua', 'RunManager.lua', 'RoomEvents.lua', 'RoomPresentation.lua',
           'FishingScripts.lua', 'Interactables.lua', 'LootData.lua', 'ConsumableData.lua',
           'RoomData.lua', 'RoomDataTartarus.lua', 'RoomDataAsphodel.lua',
           'RoomDataElysium.lua', 'RoomDataStyx.lua', 'RoomDataSecrets.lua',
           'EncounterSets.lua', 'EncounterData.lua', 'ObstacleData.lua', 'SellTraitScripts.lua')


def generate(content):
    paths, localized = [], {}
    for language in ('zh-CN', 'en'):
        records = {}
        for name in ('HelpText', 'MiscText'):
            path = content / 'Game/Text' / language / f'{name}.{language}.sjson'
            paths.append(path)
            records.update(text_records(path))
        localized[language] = records

    def names(identifier):
        result = {language: render_text(records, identifier, 'DisplayName')
                  for language, records in localized.items()}
        if not all(result.values()):
            raise ValueError(f'Missing native bilingual name: {identifier}')
        return result

    def reward(identifier):
        group, section = GROUPS[identifier]
        row = {
            'id': identifier, 'kind': 'loot' if identifier in LOOT else 'consumable',
            'names': names(identifier),
            'rewardType': 'Boon' if identifier in OLYMPIANS else identifier,
            'doorAllowed': identifier != 'TrialUpgrade',
            'group': group, 'section': section,
        }
        if section in SECTION_TEXT_IDS:
            row['sectionNames'] = names(SECTION_TEXT_IDS[section])
        return row

    rewards = {identifier: reward(identifier) for identifier in (*LOOT, *CONSUMABLES)}
    description_ids = {
        **{key: REWARD_DESCRIPTION_IDS.get(key, key) for key in rewards},
        **TERMS,
        **OCCURRENCE_DESCRIPTION_IDS,
        'Money': 'Currency',
        'RoomRewardMetaPointDropRunProgress': 'RoomRewardMetaPointDropRunProgress',
        'GemDropRunProgress': 'GemDropRunProgress',
    }
    descriptions = {}
    for key, text_id in description_ids.items():
        localized_descriptions = {
            language: render_description(records, text_id, language) for language, records in localized.items()
        }
        if any(localized_descriptions.values()):
            descriptions[key] = {language: value for language, value in localized_descriptions.items() if value}
    paths.extend(content / 'Scripts' / name for name in SCRIPTS)
    return {
        'schemaVersion': 1, 'rewards': rewards, 'rewardOrder': list(rewards),
        'terms': {key: names(identifier) for key, identifier in TERMS.items()},
        'descriptions': descriptions,
        'sourceEvidence': {
            'method': 'Supported-build native room/door, loot, consumable and fishing owners; '
                      'same-ID official bilingual HelpText/MiscText. Native entrypoints and '
                      'limitations are mapped in Modules/hades/evidence/rooms_resources.md.',
            'files': {str(path.relative_to(content)): hashlib.sha256(path.read_bytes()).hexdigest()
                      for path in paths},
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--content', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=OUTPUT)
    args = parser.parse_args()
    args.output.write_text(json.dumps(generate(args.content), ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
