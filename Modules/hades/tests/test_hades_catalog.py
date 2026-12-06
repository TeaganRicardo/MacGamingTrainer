"""Hades native reward identity, bilingual search and generated pool boundaries."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'Modules' / 'hades' / 'tools'))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades.catalog import catalog, get_entry, resource_catalog, data, trait_names, trait_description
from generate_hades_catalog import generate, render_description, RESOURCE_TEXT_IDS, EVIDENCE_SCRIPTS
from lua_runtime_support import require_lua52

zeus = get_entry('ZeusWeaponTrait')
assert zeus['names'] == {'zh-CN': '闪电攻击', 'en': 'Lightning Strike'}
assert 'ZeusUpgrade' in zeus['sources'] and zeus['kind'] == 'boon'
assert zeus['rarities'] == ['Common', 'Rare', 'Epic', 'Heroic']
assert get_entry('ZeusChargedBoltTrait')['rarities'] == ['Legendary']
assert get_entry('LightningCloudTrait')['isDuo']
assert get_entry('HermesWeaponTrait')['supportsLevel']
assert get_entry('SwordTwoComboTrait')['kind'] == 'hammer'
assert get_entry('ChaosBlessingMeleeTrait')['kind'] == 'chaos'
assert get_entry('MaxHealthKeepsakeTrait')['kind'] == 'keepsake'
assert get_entry('FuryAssistTrait')['kind'] == 'companion'
assert get_entry('ShopTier1Trait') is None
assert catalog(language='en', query='宙斯 闪电攻击')[0]['name'] == 'Lightning Strike'
ammo_duo = get_entry('AmmoBoltTrait')
assert ammo_duo['sourceNames'] == {'zh-CN': '阿尔忒弥斯 / 宙斯', 'en': 'Artemis / Zeus'}
assert ammo_duo['sourceGroupNames'] == {'zh-CN': '双重祝福', 'en': 'Duo'}
assert any(row['id'] == 'AmmoBoltTrait' for row in catalog(query='Zeus 闪电'))
assert any(row['id'] == 'ZeusWeaponTrait' and row['name'] == '闪电攻击'
           for row in catalog(language='zh-CN', query='zeus lightning strike'))
assert all(row['kind'] == 'hammer' for row in catalog(kind='hammer'))
assert not catalog(query='nonexistent trait name')
resources = {row['id']: row for row in resource_catalog('en')}
assert resources['MetaPoints']['name'] == 'Darkness'
assert resources['SuperLockKeys']['names']['zh-CN'] == '泰坦之血'
assert len(resources) == 7
assert get_entry('ChaosCurseNoMoneyTrait')['kind'] == 'curse'
assert get_entry('ChaosCurseNoMoneyTrait')['acquirable'] is False
assert get_entry('TemporaryImprovedWeaponTrait')['kind'] == 'temporary'
assert get_entry('BouldyBlessing_Attack')['kind'] == 'special'
well_entries = [row for row in data()['entries'] if row['source'] == 'RoomShop']
assert len(well_entries) == 18
assert all(row['sources'] == ['RoomShop'] for row in well_entries)
assert all(row['sourceNames'] == {'zh-CN': '卡戎之井', 'en': 'Well of Charon'} for row in well_entries)
bouldy_entries = [row for row in data()['entries'] if row['source'] == 'NPC_Bouldy_01']
assert len(bouldy_entries) == 7
assert all(row['sourceNames'] == {'zh-CN': '巨石', 'en': 'Bouldy'} for row in bouldy_entries)
duo_entries = [row for row in data()['entries'] if row['isDuo']]
assert len(duo_entries) == 28
assert all(row['sourceGroupNames'] == {'zh-CN': '双重祝福', 'en': 'Duo'} for row in duo_entries)
assert all(row['sourceNames'] != row['sourceGroupNames'] for row in duo_entries)
assert all(' / ' in row['sourceNames']['en'] for row in duo_entries)
keepsake_entries = [row for row in data()['entries'] if row['kind'] == 'keepsake']
companion_entries = [row for row in data()['entries'] if row['kind'] == 'companion']
assert all(row['sourceNames'] == row['sourceGroupNames'] == {'zh-CN': '信物', 'en': 'Keepsakes'} for row in keepsake_entries)
assert all(row['sourceNames'] == row['sourceGroupNames'] == {'zh-CN': '召唤', 'en': 'Summon'} for row in companion_entries)
patroclus_traits = {'TemporaryDoorHealTrait_Patroclus', 'TemporaryImprovedWeaponTrait_Patroclus',
                    'UpgradedTemporaryLastStandHealTrait'}
for identifier in patroclus_traits:
    entry = get_entry(identifier)
    assert entry['kind'] == 'special' and entry['sources'] == ['NPC_Patroclus_01']
    assert entry['sourceNames'] == {'zh-CN': '普特洛克勒斯', 'en': 'Patroclus'}
    assert entry['rarities'] == ['Common'] and entry['supportsLevel'] is False
    assert identifier in {row['id'] for row in catalog(query='普特洛克勒斯 patroclus')}
    assert trait_names()[identifier] == entry['names']
assert 'Scripts/NPCData.lua' in data()['sourceEvidence']['files']
assert all(len(value) == 64 for value in data()['sourceEvidence']['files'].values())
assert all('{' not in row['name'] and '{' not in row['description'] for row in catalog())
assert trait_names()['GodModeTrait'] == {'zh-CN': '天外飞仙', 'en': 'Deus Ex Machina'}
assert all(all(row['descriptions'].get(language) for language in ('en', 'zh-CN'))
           for row in data()['entries'] + data()['resources'])
assert 'Bloodstone' in trait_description('AmmoBoltTrait')['en']
assert '血石' in trait_description('AmmoBoltTrait')['zh-CN']
assert '…%' in trait_description('PoisonCritVulnerabilityTrait')['en']
assert not trait_description('missing_native_trait')
aspects = json.loads((ROOT / 'Modules/hades/backend/save_catalog.json').read_text())['weapons']
assert all(all(trait_description(aspect['trait']).get(language) for language in ('en', 'zh-CN'))
           for weapon_aspects in aspects.values() for aspect in weapon_aspects)
typing_text = {
    'Base': {'Description': '{@Style}Gain {!Icons.Ammo} at +{$TooltipData.Value:P}.\\Column 380\n\n{!Icons.Bullet}2'},
    'Inherited': {'InheritFrom': 'Base'},
    'Ammo': {'DisplayName': '{!Icons.Ammo} Bloodstone'},
    'CycleOne': {'InheritFrom': 'CycleTwo'},
    'CycleTwo': {'InheritFrom': 'CycleOne'},
}
assert render_description(typing_text, 'Inherited', 'en') == 'Gain Bloodstone at +…%.\n\n• 2'
assert render_description(typing_text, 'CycleOne', 'en') == ''
assert render_description(typing_text, 'Missing', 'zh-CN') == ''

with tempfile.TemporaryDirectory(prefix='mgt-hades-catalog-') as directory:
    content = Path(directory)
    scripts = content / 'Scripts'
    scripts.mkdir()
    (scripts / 'WeaponSets.lua').write_text('WeaponSets = {}\n')
    (scripts / 'TraitData.lua').write_text('''TraitData = {
      Base = { RarityLevels = { Common = {}, Heroic = {} } },
      NativeBoon = { InheritFrom = { "Base" } }, NativeDuo = { InheritFrom = { "Base" }, IsDuoBoon = true },
      NativeHammer = {}, NativeBlessing = {}, NativeGift = { Slot = "Keepsake" },
      NativeCompanion = { Slot = "Assist" }, EnemyOnlyTrait = {}, NativeCurse = {},
      BouldyBlessing = {}, NativeBouldy = { InheritFrom = { "BouldyBlessing" } },
      NativeRuntimeTrait = { CustomTitle = "NativeRuntimeTitle" }, NativePatroclus = {},
      NativeStoreTrait = {},
    }''')
    (scripts / 'LootData.lua').write_text('''LootData = {
      ZeusUpgrade = { Traits = { "NativeBoon", "NativeDuo" }, LinkedUpgrades = { NativeBoon = {} } },
      PoseidonUpgrade={}, AthenaUpgrade={ Traits = { "NativeDuo" } }, AphroditeUpgrade={}, AresUpgrade={},
      ArtemisUpgrade={}, DionysusUpgrade={}, DemeterUpgrade={}, HermesUpgrade={},
      WeaponUpgrade={ Traits={"NativeHammer"} },
      TrialUpgrade={PermanentTraits={"NativeBlessing"}, TemporaryTraits={"NativeCurse"}},
    }''')
    (scripts / 'StoreData.lua').write_text('StoreData = { RoomShop = { Traits = { "NativeStoreTrait" } } }')
    (scripts / 'NPCData.lua').write_text('''PresetEventArgs = { PatroclusBenefitChoices = {
      { { PostLineThreadedFunctionName="PatroclusBuff", PostLineFunctionArgs={ TraitName="NativePatroclus" } } },
      { { PostLineThreadedFunctionName="PatroclusBuff", PostLineFunctionArgs={ LastStand={Count=100} } } },
      { { PostLineThreadedFunctionName="UnrelatedOwner", PostLineFunctionArgs={ TraitName="EnemyOnlyTrait" } } },
    } }
UnitSetData.NPCs = error("NPC actor initialization must not execute during extraction")''')
    (scripts / 'GiftData.lua').write_text('GiftOrdering = { "NativeGift", "NativeCompanion" }')
    for name in EVIDENCE_SCRIPTS:
        (scripts / name).write_text('-- provenance-only native source\n')
    for language in ('zh-CN', 'en'):
        text = content / 'Game/Text' / language
        text.mkdir(parents=True)
        names = ['NativeBoon', 'NativeDuo', 'NativeHammer', 'NativeBlessing', 'NativeGift', 'NativeCompanion',
                 'NativeBouldy', 'NativeCurse', 'ZeusUpgrade', 'WeaponUpgrade', 'TrialUpgrade',
                 'NativeRuntimeTitle', 'NativePatroclus', 'NPC_Patroclus_01', 'NPC_Bouldy_01',
                 'NativeStoreTrait', 'Store_Title', 'Duo', 'AthenaUpgrade', 'Keepsakes', 'Assist', *RESOURCE_TEXT_IDS.values()]
        records = '\n'.join('{ Id = ' + json.dumps(name) + ' DisplayName = ' + json.dumps(language + ':' + name)
                            + ' Description = "Native {#BoldFormat}description{#PreviousFormat} {$TooltipData.Value}" }'
                            for name in names)
        (text / f'HelpText.{language}.sjson').write_text(records)
        (text / f'MiscText.{language}.sjson').write_text('{ Texts = [] }')
    result = generate(content, require_lua52('Hades catalog generation'))
    entries = {row['id']: row for row in result['entries']}
    assert set(entries) == {'NativeBoon', 'NativeDuo', 'NativeHammer', 'NativeBlessing', 'NativeCurse',
                             'NativeGift', 'NativeCompanion', 'NativeBouldy', 'NativePatroclus', 'NativeStoreTrait'}
    assert entries['NativeStoreTrait']['sources'] == ['RoomShop']
    assert entries['NativeStoreTrait']['sourceNames'] == {
        'zh-CN': 'zh-CN:Store_Title', 'en': 'en:Store_Title'
    }
    assert entries['NativePatroclus']['sourceNames']['zh-CN'] == 'zh-CN:NPC_Patroclus_01'
    assert entries['NativeBouldy']['sources'] == ['NPC_Bouldy_01']
    assert entries['NativeBouldy']['sourceNames'] == {
        'zh-CN': 'zh-CN:NPC_Bouldy_01', 'en': 'en:NPC_Bouldy_01'
    }
    assert entries['NativeDuo']['isDuo'] is True
    assert entries['NativeDuo']['sourceNames'] == {
        'zh-CN': 'zh-CN:AthenaUpgrade / zh-CN:ZeusUpgrade',
        'en': 'en:AthenaUpgrade / en:ZeusUpgrade'
    }
    assert entries['NativeDuo']['sourceGroupNames'] == {'zh-CN': 'zh-CN:Duo', 'en': 'en:Duo'}
    assert entries['NativeGift']['sourceNames'] == {'zh-CN': 'zh-CN:Keepsakes', 'en': 'en:Keepsakes'}
    assert entries['NativeCompanion']['sourceNames'] == {'zh-CN': 'zh-CN:Assist', 'en': 'en:Assist'}
    assert entries['NativeBoon']['rarities'] == ['Common', 'Heroic']
    assert entries['NativeCompanion']['kind'] == 'companion'
    assert entries['NativeBoon']['descriptions']['en'] == 'Native description …'
    assert entries['NativeBoon']['names']['zh-CN'] == 'zh-CN:NativeBoon'
    assert result['traitNames']['NativeRuntimeTrait']['en'] == 'en:NativeRuntimeTitle'
    assert 'NativeRuntimeTrait' not in entries, 'presentation identity must not grant acquisition capability'

print('hades_catalog_ok')
