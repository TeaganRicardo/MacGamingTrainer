"""Hades I Generate-reward rows group rewards as Hades II's resident catalog does (#706)."""
import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'Modules' / 'hades' / 'tools'))

from games.hades.world import reward_catalog, runtime_definitions, world_descriptions
import generate_hades_world_catalog as generator

rows = reward_catalog()

# Every reward names its Generate row and a section that belongs to that row only.
section_groups = {}
for row in rows:
    assert row['group'] in ('olympian', 'pickup', 'special'), row
    assert section_groups.setdefault(row['section'], row['group']) == row['group'], row
assert {row['group'] for row in rows} == {'olympian', 'pickup', 'special'}

# Shared reward identities keep canonical Hades-series grouping (Olympian gods
# and Hermes in 'olympian', pickups/gift in 'pickup', Chaos in 'special').
expected_shared_groups = {
    'ZeusUpgrade': 'olympian',
    'HermesUpgrade': 'olympian',
    'WeaponUpgrade': 'pickup',
    'StackUpgrade': 'pickup',
    'TrialUpgrade': 'special',
    'GiftDrop': 'pickup',
}
actual_by_id = {row['id']: row['group'] for row in rows}
for identifier, group in expected_shared_groups.items():
    assert actual_by_id[identifier] == group, (identifier, actual_by_id.get(identifier), group)
# Hades I's other gods are the same native Olympian loot as Zeus.
assert ({row['id'] for row in rows if row['group'] == 'olympian'}
        == {row['id'] for row in rows if row['rewardType'] == 'Boon'} | {'HermesUpgrade'})

# A native section title is the same-ID official pair (Chaos's NPC); every
# other section has a Trainer-owned bilingual label in the frontend.
chaos = next(row for row in rows if row['id'] == 'TrialUpgrade')
assert chaos['section'] == 'chaos' and chaos['sectionNames'] == {'zh-CN': '卡俄斯', 'en': 'Chaos'}
hades_zh = json.loads((ROOT / 'Modules/hades/frontend/Presentation/Localization/hades.zh-CN.json').read_text())['entries']
hades_en = json.loads((ROOT / 'Modules/hades/frontend/Presentation/Localization/hades.en.json').read_text())['entries']
for section in {row['section'] for row in rows if 'sectionNames' not in row}:
    assert f'hades.rewardSection.{section}' in hades_zh and f'hades.rewardSection.{section}' in hades_en, section

# The generator owns the committed grouping and reads native section titles
# from the official text of the section's identity.
with tempfile.TemporaryDirectory(prefix='mgt-hades-world-groups-') as directory:
    content = Path(directory)
    (content / 'Scripts').mkdir()
    for name in generator.SCRIPTS:
        (content / 'Scripts' / name).write_text('-- provenance-only native source\n')
    identifiers = list(dict.fromkeys([*generator.LOOT, *generator.CONSUMABLES, *generator.TERMS.values(),
                                      *generator.SECTION_TEXT_IDS.values(), *generator.REWARD_DESCRIPTION_IDS.values()]))
    for language in ('zh-CN', 'en'):
        text = content / 'Game/Text' / language
        text.mkdir(parents=True)
        (text / f'HelpText.{language}.sjson').write_text('\n'.join(
            '{ Id = ' + json.dumps(name) + ' DisplayName = ' + json.dumps(f'{language}:{name}') + (' Description = ' + json.dumps(f'{language} native resource help') if name in ('Gem', 'Currency') else '')
            + ' }'
            for name in identifiers))
        (text / f'MiscText.{language}.sjson').write_text('{ Texts = [] }')
    generated = generator.generate(content)


def grouping(rewards):
    return [(row['id'], row['group'], row['section'], 'sectionNames' in row) for row in rewards]


committed = json.loads((ROOT / 'Modules/hades/backend/world_catalog.json').read_text())
assert generated['rewardOrder'] == committed['rewardOrder'] == list(committed['rewards'])
assert grouping(generated['rewards'].values()) == grouping(committed['rewards'].values())
assert generated['rewards']['TrialUpgrade']['sectionNames'] == {
    'zh-CN': 'zh-CN:NPC_Chaos_01', 'en': 'en:NPC_Chaos_01'}

assert generated['descriptions']['GemDrop'] == {'en': 'en native resource help', 'zh-CN': 'zh-CN native resource help'}
assert generated['descriptions']['Money'] == generated['descriptions']['RoomRewardMoneyDrop']
assert 'StackUpgrade' not in world_descriptions() and 'WeaponUpgrade' not in world_descriptions()
assert world_descriptions()['RoomRewardMoneyDrop'] == world_descriptions()['Money']
assert all('descriptions' not in definition for definition in runtime_definitions().values())

print('hades_world_reward_groups_ok')
