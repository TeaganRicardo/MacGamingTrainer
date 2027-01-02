#!/usr/bin/env python3
"""Freeze Hades I's native reward pools and bilingual presentation."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[3]
MODULE_ROOT = Path(__file__).resolve().parents[1]
OUTPUT = MODULE_ROOT / 'data/catalog.json'
SCRIPTS = ('WeaponSets.lua', 'TraitData.lua', 'LootData.lua', 'GiftData.lua', 'StoreData.lua', 'WeaponUpgradeData.lua', 'NPCData.lua')
RESOURCE_TEXT_IDS = {
    'MetaPoints': 'MetaPoint', 'Gems': 'Gem', 'LockKeys': 'LockKey',
    'GiftPoints': 'GiftPoint', 'SuperGems': 'SuperGem',
    'SuperGiftPoints': 'SuperGiftPoint', 'SuperLockKeys': 'SuperLockKey',
}
EVIDENCE_SCRIPTS = ('RunManager.lua', 'RoomManager.lua', 'TraitScripts.lua', 'UIScripts.lua',
                    'KeepsakeScripts.lua', 'AwardMenuScripts.lua', 'ShoutScripts.lua',
                    'Main.lua', 'Combat.lua', 'Powers.lua', 'UpgradeChoice.lua',
                    'Interactables.lua', 'MetaUpgrades.lua', 'TraitTrayScripts.lua',
                    'StoreScripts.lua', 'SellTraitScripts.lua', 'AssistScripts.lua')

EXTRACT = r'''
GlobalVoiceLines = {}; HeroVoiceLines = {}; Color = {}; GameData = {}; ConstantsData = {}
for index = 1, #arg do
  local path = arg[index]
  if path:match('NPCData%.lua$') then
    local file = assert(io.open(path, 'r'))
    local source = file:read('*a'); file:close()
    local presets = assert(source:match('^(.-)\nUnitSetData%.NPCs%s*='), 'NPC preset data boundary missing')
    assert(load(presets, '@' .. path))()
  else assert(loadfile(path))() end
end
local function quote(value)
  return '"' .. value:gsub('[%z\1-\31\\"]', function(character)
    return string.format('\\u%04x', string.byte(character))
  end) .. '"'
end
local function encode(value)
  if type(value) == 'string' then return quote(value) end
  if type(value) ~= 'table' then return tostring(value) end
  local keys = {}; for key in pairs(value) do keys[#keys+1] = key end
  table.sort(keys)
  local rows = {}
  for _, key in ipairs(keys) do rows[#rows+1] = quote(key) .. ':' .. encode(value[key]) end
  return '{' .. table.concat(rows, ',') .. '}'
end
local function inherited(name, property, seen)
  local data = TraitData[name]
  if not data then return nil end
  if data[property] ~= nil then return data[property] end
  seen = seen or {}; if seen[name] then return nil end; seen[name] = true
  for _, parent in ipairs(data.InheritFrom or {}) do
    local value = inherited(parent, property, seen)
    if value ~= nil then return value end
  end
end
local entries = {}
local function add(name, kind, source)
  if type(name) ~= 'string' or not TraitData[name] then return end
  if not entries[name] then
    local rarities = {}; for rarity in pairs(inherited(name, 'RarityLevels') or {}) do rarities[rarity] = true end
    entries[name] = {id=name, kind=kind, sources={}, rarities=rarities,
      textId=inherited(name, 'CustomTitle') or name,
      isDuo=inherited(name, 'IsDuoBoon') == true,
      slot=inherited(name, 'Slot') or '',
      supportsLevel=kind == 'boon'}
  end
  entries[name].sources[source] = true
end
local gods = {'ZeusUpgrade','PoseidonUpgrade','AthenaUpgrade','AphroditeUpgrade',
  'AresUpgrade','ArtemisUpgrade','DionysusUpgrade','DemeterUpgrade','HermesUpgrade','WeaponUpgrade'}
for _, source in ipairs(gods) do
  local data = assert(LootData[source], source)
  local kind = source == 'WeaponUpgrade' and 'hammer' or 'boon'
  for _, property in ipairs({'PriorityUpgrades','WeaponUpgrades','Traits'}) do
    for _, name in ipairs(data[property] or {}) do add(name, kind, source) end
  end
  for name in pairs(data.LinkedUpgrades or {}) do add(name, kind, source) end
end
for _, name in ipairs(LootData.TrialUpgrade.PermanentTraits or {}) do add(name, 'chaos', 'TrialUpgrade') end
for _, name in ipairs(LootData.TrialUpgrade.TemporaryTraits or {}) do add(name, 'curse', 'TrialUpgrade') end
local function shopTraits(value, source)
  if type(value) ~= 'table' then return end
  if value.Type == 'Trait' then add(value.Name, 'temporary', source) end
  for _, name in ipairs(value.Traits or {}) do add(name, 'temporary', source) end
  for key, child in pairs(value) do
    if type(child) == 'table' then shopTraits(child, source or key) end
  end
end
for source, data in pairs(StoreData) do shopTraits(data, source) end
for _, choice in ipairs(PresetEventArgs.PatroclusBenefitChoices) do
  for _, action in ipairs(choice) do
    if action.PostLineThreadedFunctionName == 'PatroclusBuff' then
      add(action.PostLineFunctionArgs.TraitName, 'special', 'NPC_Patroclus_01')
    end
  end
end
for name, trait in pairs(TraitData) do
  for _, parent in ipairs(trait.InheritFrom or {}) do
    if parent == 'BouldyBlessing' then add(name, 'special', 'NPC_Bouldy_01') end
  end
end
for _, name in ipairs(GiftOrdering) do
  add(name, inherited(name, 'Slot') == 'Assist' and 'companion' or 'keepsake', 'GiftOrdering')
end
-- GetWeaponUpgradeTrait reads the same two fields. IsGameStateEligible reads
-- the four trait requirements, so those name what the game never pairs.
local function contains(list, value)
  for _, item in ipairs(list or {}) do if item == value then return true end end
end
local allAspects, unsuited = {}, {}
for weapon, upgrades in pairs(WeaponUpgradeData) do
  for _, upgrade in ipairs(upgrades) do
    local name = upgrade.TraitName or upgrade.RequiredInvestmentTraitName
    allAspects[name] = weapon
    unsuited[name] = {}
  end
end
for name, entry in pairs(entries) do
  if entry.kind == 'boon' or entry.kind == 'hammer' then
    local excluded, excludedList = inherited(name, 'RequiredFalseTrait'), inherited(name, 'RequiredFalseTraits')
    local needs = {}
    local required = inherited(name, 'RequiredTrait')
    if required then needs[#needs + 1] = { required } end
    needs[#needs + 1] = inherited(name, 'RequiredOneOfTraits')
    for aspect, weapon in pairs(allAspects) do
      local bad = excluded == aspect or contains(excludedList, aspect)
      for _, list in ipairs(needs) do
        -- Only a need that another Aspect of this weapon meets is lost by a change.
        local same, others = false, false
        for _, item in ipairs(list) do
          if allAspects[item] == weapon then same = true elseif not allAspects[item] then others = true end
        end
        if same and not others and not contains(list, aspect) then bad = true end
      end
      if bad then unsuited[aspect][name] = true end
    end
  end
end
for name, weapon in pairs(allAspects) do
  add(name, 'aspect', weapon)
  entries[name].unsuited = unsuited[name]
end
local traitTextIds = {}
for name, trait in pairs(TraitData) do
  if type(trait) == 'table' then traitTextIds[name] = inherited(name, 'CustomTitle') or name end
end
print(encode({entries=entries, traitTextIds=traitTextIds}))
'''


def text_records(path):
    source = path.read_text(encoding='utf-8-sig')
    source = re.sub(r'/\*.*?\*/', '', source, flags=re.DOTALL)
    ids = list(re.finditer(r'\bId\s*=\s*"((?:\\.|[^"\\])*)"', source))
    result = {}
    for index, match in enumerate(ids):
        end = ids[index + 1].start() if index + 1 < len(ids) else len(source)
        body = source[match.end():end]
        fields = {}
        for field in ('DisplayName', 'Description', 'InheritFrom'):
            value = re.search(r'\b' + field + r'\s*=\s*"((?:\\.|[^"\\])*)"', body)
            if value:
                fields[field] = re.sub(r'\\([nrt"\\])', lambda m: {
                    'n': '\n', 'r': '\r', 't': '\t', '"': '"', '\\': '\\',
                }[m[1]], value[1])
        result[match[1]] = fields
    return result


def render_text(records, identifier, field, seen=()):
    if identifier in seen:
        return ''
    row = records.get(identifier, {})
    value = row.get(field)
    if value is None:
        return render_text(records, row.get('InheritFrom', ''), field, (*seen, identifier))
    value = re.sub(r'\{\$Keywords\.([^}:]+)(?::[^}]*)?\}',
                   lambda match: render_text(records, match[1], 'DisplayName', (*seen, identifier)), value)
    value = re.sub(r'\{\$[^}]*\}', '…', value)
    value = re.sub(r'\{[^}]*\}', '', value)
    value = re.sub(r'\\Column\s+\d+', '', value)
    return re.sub(r'[ \t]+', ' ', value).strip()


# These concrete icon IDs encode words in native descriptions, not decoration.
# Read their text from the same language's official keyword records.
_DESCRIPTION_ICON_TERMS = {
    'Ammo': 'Ammo', 'Ammo_Small': 'Ammo',
    'Currency': 'Currency', 'Currency_Small': 'Currency',
    'MetaPoint': 'MetaPoint', 'MetaPoint_Small': 'MetaPoint',
    'Gem': 'Gem', 'GemSmall': 'Gem', 'GiftPointSmall': 'GiftPoint',
    'PoisonIcon': 'Poison',
    'Health': 'Health', 'Health_Small': 'Health', 'Health_Small_Tooltip': 'Health',
    'KEnemyHealth_Small': 'KEnemyHealth_Small',
    'HealthUp_Small': 'HealthUp_Small', 'HealthDown_Small': 'HealthUp_Small',
    'HealthRestore_Small': 'HealthRestore', 'HealthRestore_Small_Tooltip': 'HealthRestore',
    'HealthRestoreHome': 'HealthRestoreHome',
    'RandomPomSmall': 'RandomPomSmall', 'GunAmmo_Small': 'GunAmmo_Small',
    'LuciferAmmo_Small': 'LuciferAmmo_Small',
}
_DESCRIPTION_ICON_PUNCTUATION = {'Bullet': '• ', 'RightArrow': ' → ', 'Slash': '/'}


def render_description(records, identifier, language, seen=()):
    """Render native descriptions without pretending to know contextual values."""
    if not identifier or identifier in seen:
        return ''
    row = records.get(identifier, {})
    value = row.get('Description')
    if value is None:
        return render_description(records, row.get('InheritFrom', ''), language, (*seen, identifier))

    def render(match):
        token = match[1]
        if token.startswith('$Keywords.'):
            term = token.removeprefix('$Keywords.').split(':', 1)[0]
            return render_text(records, term, 'DisplayName') or '…'
        if token.startswith('$'):
            return '…%' if token.lower().endswith(':p') else '…'
        if token.startswith('!Icons.'):
            icon = token.removeprefix('!Icons.')
            if icon in _DESCRIPTION_ICON_PUNCTUATION:
                return _DESCRIPTION_ICON_PUNCTUATION[icon]
            if icon in _DESCRIPTION_ICON_TERMS:
                label = render_text(records, _DESCRIPTION_ICON_TERMS[icon], 'DisplayName')
                if label:
                    # Inline icon-only words need a separator next to a number
                    # in English, while Chinese native punctuation is kept.
                    before = value[match.start() - 1:match.start()]
                    return (' ' if language == 'en' and before and before[-1].isdigit() else '') + label
            return '…'
        # Style, input prompts and other display markup are not English or
        # Chinese text: their control sequences are never exposed in AppKit.
        return ''

    value = re.sub(r'\{([^{}]+)\}', render, value)
    value = re.sub(r'\\Column\s+\d+', '', value)
    value = re.sub(r'\\(?=[\[\]])', '', value)
    return '\n'.join(re.sub(r'[ \t]+', ' ', line).strip() for line in value.splitlines()).strip()


def source_title(records, source, trait_title, trait):
    # These source identities and headings come from the installed game's data.
    if source == 'RoomShop':
        text_id = 'Store_Title'
    elif source == 'GiftOrdering' and trait['kind'] == 'keepsake':
        text_id = 'Keepsakes'
    elif source == 'GiftOrdering' and trait['kind'] == 'companion':
        text_id = 'Assist'
    else:
        text_id = source
    return render_text(records, text_id, 'DisplayName') or trait_title


def generate(content, lua):
    content = Path(content)
    paths = [content / 'Scripts' / name for name in SCRIPTS]
    extracted = subprocess.run(
        [str(lua), '-', *map(str, paths)], input=EXTRACT,
        capture_output=True, text=True, check=True,
    )
    extracted_data = json.loads(extracted.stdout)
    traits = extracted_data['entries']
    paths.extend(content / 'Scripts' / name for name in EVIDENCE_SCRIPTS)
    localized = {}
    for language in ('zh-CN', 'en'):
        records = {}
        for name in ('HelpText', 'MiscText'):
            path = content / 'Game/Text' / language / f'{name}.{language}.sjson'
            paths.append(path)
            records.update(text_records(path))
        localized[language] = records
    entries = []
    for identifier in sorted(traits):
        trait = traits[identifier]
        names = {language: render_text(records, trait['textId'], 'DisplayName')
                 for language, records in localized.items()}
        if not all(names.values()):
            raise ValueError(f'Missing native bilingual name: {identifier} / {trait["textId"]}')
        sources = sorted(trait['sources'])
        source_names = {
            language: ' / '.join(
                source_title(records, source, names[language], trait) for source in sources
            )
            for language, records in localized.items()
        }
        source_group_names = {
            language: (
                render_text(records, 'Duo', 'DisplayName') or source_names[language]
                if trait['isDuo'] else source_names[language]
            )
            for language, records in localized.items()
        }

        rarities = [value for value in ('Common', 'Rare', 'Epic', 'Heroic', 'Legendary')
                    if value in trait['rarities']] or ['Common']
        entries.append({
            'id': identifier, 'kind': trait['kind'], 'textId': trait['textId'],
            'names': names,
            'descriptions': {language: render_description(records, trait['textId'], language)
                             for language, records in localized.items()},
            'source': sources[0], 'sources': sources,
            # Source members remain searchable aliases; the separate group title
            # is used only for the picker heading (e.g. Duo vs Artemis / Zeus).
            'sourceNames': source_names,
            'rarities': rarities, 'supportsLevel': trait['supportsLevel'],
            'isDuo': trait['isDuo'], 'slot': trait['slot'],
            **({'acquirable': False} if trait['kind'] == 'curse' else {}),
            # The game never offers these boons and Hammer upgrades with this Aspect.
            **({'unsuitedTraits': sorted(trait['unsuited'])} if trait['kind'] == 'aspect' else {}),
            'sourceGroupNames': source_group_names,
        })
    resources = []
    for identifier, text_id in RESOURCE_TEXT_IDS.items():
        names = {language: render_text(records, text_id, 'DisplayName')
                 for language, records in localized.items()}
        if not all(names.values()):
            raise ValueError(f'Missing native bilingual resource name: {identifier} / {text_id}')
        resources.append({'id': identifier, 'textId': text_id,
            'names': names,
            'descriptions': {language: render_description(records, text_id, language)
                             for language, records in localized.items()}})
    trait_names = {}
    trait_descriptions = {}
    for identifier, text_id in sorted(extracted_data['traitTextIds'].items()):
        names = {language: render_text(records, text_id, 'DisplayName')
                 for language, records in localized.items()}
        if all(names.values()):
            trait_names[identifier] = names
            # The acquisition rows already carry descriptions. The remaining
            # native trait IDs cover mounted variants and save weapon aspects.
            if identifier not in traits:
                descriptions = {language: render_description(records, text_id, language)
                                for language, records in localized.items()}
                if any(descriptions.values()):
                    trait_descriptions[identifier] = {language: value for language, value in descriptions.items() if value}
    return {'schemaVersion': 1, 'game': 'hades', 'steamBuildID': json.loads((MODULE_ROOT / 'module.json').read_text(encoding='utf-8'))['supportedBuild']['steamBuildID'],
        'sourceEvidence': {
            'files': {path.relative_to(content).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
                      for path in sorted(paths)},
            'method': 'Native LootData reward pools, TrialUpgrade permanent/temporary pairs, StoreData root ownership (RoomShop), NPCData PatroclusBuff choices, BouldyBlessing inheritance (NPC_Bouldy_01) and GiftOrdering; WeaponUpgradeData Aspects per weapon, with the boons and Hammer upgrades whose RequiredTrait, RequiredOneOfTraits, RequiredFalseTrait or RequiredFalseTraits never pair them; TraitData.IsDuoBoon and native bilingual HelpText/MiscText source headings.',
            'dataLoadContext': 'Data chunks only; NPCData loads only PresetEventArgs before UnitSetData.NPCs. Unrelated Color, voice-line, GameData and ConstantsData tables are empty during extraction.',
            'descriptionValues': 'Native text templates; runtime numeric substitutions are shown as ellipses.',
        }, 'entries': entries, 'resources': resources, 'traitNames': trait_names, 'traitDescriptions': trait_descriptions}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--content', type=Path, required=True)
    parser.add_argument('--lua', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=OUTPUT)
    args = parser.parse_args()
    result = generate(args.content, args.lua)
    resources = result.pop('resources')
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    icons = {"MetaPoints": "shard", "Gems": "crystals", "LockKeys": "key", "GiftPoints": "bottle",
             "SuperGems": "gem", "SuperGiftPoints": "amphora", "SuperLockKeys": "vial"}
    currencies = {"MetaPoints", "Gems", "LockKeys", "GiftPoints"}
    localization = Path(__file__).resolve().parents[1] / "presentation/Localization"
    groups = [{"id": group, "names": {
        language: json.loads((localization / f"hades.{language}.json").read_text())["entries"]["hades.resource.group." + group]
        for language in ("en", "zh-CN")}} for group in ("currencies", "bounties")]
    items = [{"id": row["id"], "group": "currencies" if row["id"] in currencies else "bounties",
              "names": row["names"], "descriptions": row["descriptions"], "icon": icons[row["id"]],
              "params": {"resource": row["id"]}} for row in resources]
    args.output.with_name('resource_catalog.json').write_text(
        json.dumps({"groups": groups, "items": items}, ensure_ascii=False, indent=2) + '\n'
    )
    print(f'hades_catalog_generated: {len(result["entries"])} traits, {len(resources)} resources')


if __name__ == '__main__':
    main()
