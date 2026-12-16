#!/usr/bin/env python3
"""Extract Save Editor identities from supported native text; never run Lua."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[3]
MODULE_ROOT = Path(__file__).resolve().parents[1]
_TOOLS_DIR = Path(__file__).resolve().parent
if str(_TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(_TOOLS_DIR))

from generate_hades_catalog import RESOURCE_TEXT_IDS, text_records, render_text

_LUA_TOKEN = re.compile(r'--\[\[.*?\]\]|--[^\n]*|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[A-Za-z_]\w*|-?\d+(?:\.\d+)?|[{}\[\]=,;.]', re.DOTALL)


def lua_string(token):
    return re.sub(r'\\([nrt"\'\\])', lambda match: {
        'n': '\n', 'r': '\r', 't': '\t', '"': '"', "'": "'", '\\': '\\',
    }[match[1]], token[1:-1])


def native_tables(source):
    """Read literal table structure and string attributes without running Lua."""
    tokens = [token for token in _LUA_TOKEN.findall(source) if not token.startswith('--')]
    roots, stack = [], []
    for index, token in enumerate(tokens):
        if token == '{':
            key = None
            if index > 1 and tokens[index - 1] == '=':
                key = tokens[index - 2]
                if key == ']' and index > 3: key = tokens[index - 3]
                if key.startswith(('"', "'")): key = lua_string(key)
            node = {'key': key, 'fields': {}, 'children': []}
            (stack[-1]['children'] if stack else roots).append(node)
            stack.append(node)
        elif token == '}':
            if not stack: raise ValueError('Unmatched native table close')
            stack.pop()
        elif (stack and index + 2 < len(tokens) and tokens[index + 1] == '='
              and tokens[index + 2].startswith(('"', "'"))):
            stack[-1]['fields'][token] = lua_string(tokens[index + 2])
        elif (stack and token == 'RewardResourceAmount' and index + 2 < len(tokens)
              and tokens[index + 1] == '=' and tokens[index + 2].isascii()
              and tokens[index + 2].isdecimal() and tokens[index + 3:index + 4] == [',']):
            stack[-1]['fields'][token] = int(tokens[index + 2])
        elif (stack and token == 'DebugOnly' and index + 2 < len(tokens)
              and tokens[index + 1:index + 3] == ['=', 'true']):
            stack[-1]['debugOnly'] = True
    if stack: raise ValueError('Unclosed native literal table')
    return roots


def scene_lines(node):
    # Only displayed line/choice nodes contribute content. Requirement tables,
    # event arguments and voice-line callback metadata are never search prose.
    if node['fields'].get('Text'): yield node['fields']
    for child in node['children']:
        if child['key'] is None or child['key'].isdigit() or child['key'] == 'Choices':
            yield from scene_lines(child)


def extract_scenes(paths, localized):
    scenes = {}

    def visit(node, ancestors):
        key = node['key'] or ''
        if key.endswith('TextLineSets'):
            source = next((parent for parent in reversed(ancestors)
                           if parent['fields'].get('Speaker') or (parent['key'] or '').startswith('NPC_')), None)
            owner = (source['fields'].get('Speaker') or source['key']) if source else ''
            for scene in node['children']:
                if not scene['key']: continue
                lines = list(scene_lines(scene))
                if not lines: continue
                result = scenes.setdefault(scene['key'], {'owner': owner, 'content': {'en': [], 'zh-CN': []}})
                for line in lines:
                    cue = line.get('Cue', '').removeprefix('/VO/')
                    speaker = line.get('Speaker') or owner or cue.split('_')[0]
                    # Narrative.lua:470..476 identifies CharProtag as the hero,
                    # whose official label is PlayerUnit / PlayerUnit_Intro.
                    if speaker == 'CharProtag': speaker = 'PlayerUnit'
                    for language in ('en', 'zh-CN'):
                        text = (render_text(localized[language], cue, 'DisplayName')
                                if language != 'en' else '') or render_text({'line': {'DisplayName': line['Text']}}, 'line', 'DisplayName')
                        item = {'speaker': render_text(localized[language], speaker, 'DisplayName') or speaker,
                                'text': text}
                        if item not in result['content'][language]: result['content'][language].append(item)
        for child in node['children']: visit(child, [*ancestors, node])

    for path in paths:
        for root in native_tables(path.read_text(encoding='utf-8-sig')): visit(root, [])
    return scenes


def native_identities(content, files):
    diagnostics = set()

    def diagnostic_nodes(nodes):
        for node in nodes:
            if node.get('debugOnly') and node['key']: diagnostics.add(node['key'])
            diagnostic_nodes(node['children'])

    def tables(name):
        path = content / 'Scripts' / name
        if path not in files: files.append(path)
        roots = native_tables(path.read_text(encoding='utf-8-sig'))
        diagnostic_nodes(roots)
        return roots

    def children(name, owner):
        return [child['key'] for root in tables(name) if root['key'] == owner
                for child in root['children'] if child['key']]

    codex, text_ids = {}, {}
    for root in tables('CodexData.lua'):
        if root['key'] != 'Codex': continue
        for chapter in root['children']:
            if chapter['fields'].get('TitleText'): text_ids[chapter['key']] = chapter['fields']['TitleText']
            codex[chapter['key']] = [entry['key'] for entries in chapter['children'] if entries['key'] == 'Entries'
                                     for entry in entries['children'] if entry['key']]
    flags = ['HardMode']
    for root in tables('GameStateFlagData.lua'):
        for group in root['children']:
            if group['key'] == 'RunStartFlags': flags.extend(child['key'] for child in group['children'] if child['key'])
    rooms = []
    for path in sorted((content / 'Scripts').glob('RoomData*.lua')):
        for root in tables(path.name): rooms.extend(child['key'] for child in root['children'] if child['key'])
    identities = {name: sorted(set(items)) for name, items in {
        'meta': children('MetaUpgradeData.lua', 'MetaUpgradeData'),
        'characters': children('GiftData.lua', 'GiftData') + children('NPCData.lua', 'NPCs'),
        'traits': children('TraitData.lua', 'TraitData'),
        'companions': children('GiftData.lua', 'AssistUpgradeData'),
        'quests': children('QuestData.lua', 'QuestData'),
        'cosmetics': children('ConditionalItemData.lua', 'ConditionalItemData'),
        'encounters': children('EncounterData.lua', 'EncounterData'),
        'rooms': rooms, 'flags': flags,
        'chapters': list(codex),
        'resources': list(RESOURCE_TEXT_IDS),
    }.items()}
    return {**identities, 'codex': codex, 'diagnostics': sorted(diagnostics)}, text_ids


def record_ids(content, localized, names):
    def table(script, name):
        path = content / 'Scripts' / script
        return next(t for t in native_tables(path.read_text(encoding='utf-8-sig')) if t['key'] == name)['children']

    fishing = table('FishingData.lua', 'FishingData')
    values = next(field for field in fishing if field['key'] == 'FishValues')
    fish = [row['key'] for row in values['children'] if row['key'].startswith('Fish_')]
    # RunData.lua:339,380 generates additional objectives named for their weapons.
    text_ids = {item['key']: item['fields']['Description'] for item in table('ObjectiveData.lua', 'ObjectiveData')}
    for weapon in table('WeaponData.lua', 'WeaponData'):
        key = weapon['key']
        if key:
            text_ids[key] = 'Objective_' + key
    controls = {'A1': 'Attack1', 'A2': 'Attack2', 'A3': 'Attack3', 'I': 'Use', 'AT': 'AdvancedTooltip',
                'RL': 'Reload', 'RU': 'Rush'}
    objectives = []
    for key, text_id in text_ids.items():
        labels = {}
        for lang, records in localized.items():
            text = records.get(text_id, {}).get('DisplayName', '')
            if not text:
                break
            # Resolve native prompts to localized actions rather than specific keys.
            text = re.sub(r'\{(A[123]|I|AT|RL|RU|!Icons\.\w+)\}', lambda m: render_text(
                records, controls.get(m[1], m[1].removeprefix('!Icons.')), 'DisplayName'), text)
            title = render_text({**records, text_id: {'DisplayName': text}}, text_id, 'DisplayName')
            if not title or title == '…':
                break
            # Separate otherwise identical prompts for different weapons.
            weapon = next((name + 'Weapon' for name in ('Sword', 'Shield', 'Spear', 'Fist', 'Bow', 'Gun')
                           if key.startswith(name)), None)
            if weapon:
                title = render_text(records, weapon, 'DisplayName') + ' · ' + title
            labels[lang] = title
        if len(labels) == 2:
            objectives.append(key)
            names['Objective_' + key] = labels
    return fish, objectives


def block(source, start):
    start = source.index('{', start)
    depth, quote, escaped, position = 0, None, False, start
    while position < len(source):
        character = source[position]
        if quote:
            if escaped: escaped = False
            elif character == '\\': escaped = True
            elif character == quote: quote = None
        elif source.startswith('--', position):
            position = source.find('\n', position)
            if position == -1: raise ValueError('Unclosed native data table')
            continue
        elif character in ('"', "'"): quote = character
        elif character == '{': depth += 1
        elif character == '}':
            depth -= 1
            if depth == 0: return source[start:position + 1], position + 1
        position += 1
    raise ValueError('Unclosed native data table')


def extract_quest_rewards(content):
    """Only player-facing quests with literal rewards and callback-free resource definitions."""
    quest_source = (content / 'Scripts/QuestData.lua').read_text(encoding='utf-8-sig')
    order, _ = block(quest_source, quest_source.index('QuestOrderData ='))
    active = set(re.findall(r'"(\w+)"', re.sub(r'--[^\n]*', '', order)))
    quests = next(node for node in native_tables(quest_source) if node['key'] == 'QuestData')
    resource_source = (content / 'Scripts/ConsumableData.lua').read_text(encoding='utf-8-sig')
    resource_body, _ = block(resource_source, resource_source.index('\nResourceData ='))
    resources = native_tables(resource_body)[0]['children']
    # Restrict to resource types independently audited against AddResource
    # and their exact block; no claim policy for a resource with a callback.
    simple = {'Gems', 'SuperGiftPoints', 'SuperGems', 'SuperLockKeys'}
    supported = {node['key'] for node in resources if node['key'] in simple
                 and not {'OnAddedFunctionName', 'InheritFrom'}.intersection(node['fields'])
                 and not any(child['key'] in {'InheritFrom', 'OnAddedFunctionName'} for child in node['children'])}
    rewards = {}
    for quest in quests['children']:
        name, fields = quest['key'], quest['fields']
        resource, amount = fields.get('RewardResourceName'), fields.get('RewardResourceAmount')
        if name in active and not quest.get('debugOnly') and resource in supported and isinstance(amount, int) and amount > 0:
            if name in rewards: raise ValueError('Duplicate native quest: ' + name)
            rewards[name] = {'resource': resource, 'amount': amount}
    if not rewards or {r['resource'] for r in rewards.values()} != supported:
        raise ValueError('Supported native reward inventory changed')
    return rewards

def generate(content):
    content = Path(content)
    files = [content / 'Scripts' / name for name in
             ('Main.lua', 'RunManager.lua', 'RoomManager.lua', 'MetaUpgradeData.lua',
              'MetaUpgrades.lua', 'WeaponUpgradeData.lua', 'WeaponUpgradeScripts.lua',
              'GiftData.lua', 'GiftScripts.lua', 'Narrative.lua', 'CodexScripts.lua',
              'QuestLogScreen.lua', 'GhostAdminScreen.lua', 'AwardMenuScripts.lua', 'TextLineSets.lua')]
    scene_paths = [path for path in sorted((content / 'Scripts').glob('*.lua'))
                   if re.search(r'\b\w*TextLineSets\s*=', path.read_text(encoding='utf-8-sig'))]
    files.extend(path for path in scene_paths if path not in files)
    meta = (content / 'Scripts/MetaUpgradeData.lua').read_text(encoding='utf-8-sig')
    order, _ = block(meta, meta.index('MetaUpgradeOrder ='))
    mirror = [list(pair) for pair in re.findall(r'\{\s*"(\w+)"\s*,\s*"(\w+)"\s*\}', order)]
    if len(mirror) != 12: raise ValueError('Supported native Mirror row inventory changed')
    weapon_source = (content / 'Scripts/WeaponUpgradeData.lua').read_text(encoding='utf-8-sig')
    weapons = {}
    for match in re.finditer(r'\b(\w+Weapon)\s*=\s*\{', weapon_source):
        body, _ = block(weapon_source, match.end() - 1)
        items, position = [], 1
        while position < len(body) - 1:
            next_table = body.find('{', position)
            if next_table == -1: break
            item, position = block(body, next_table)
            maximum = re.search(r'\bMaxUpgradeLevel\s*=\s*(\d+)', item)
            if maximum is None: raise ValueError('Native aspect has no maximum rank')
            trait = re.search(r'\b(?:TraitName|RequiredInvestmentTraitName)\s*=\s*"(\w+)"',
                              re.sub(r'--[^\n]*', '', item))
            items.append({'index': len(items) + 1, 'maxRank': int(maximum[1]),
                          'startsUnlocked': bool(re.search(r'\bStartsUnlocked\s*=\s*true', item)),
                          'trait': trait[1] if trait else ''})
        weapons[match[1]] = items
    if len(weapons) != 6 or any(len(rows) != 4 for rows in weapons.values()):
        raise ValueError('Supported native weapon/aspect inventory changed')
    identities, text_ids = native_identities(content, files)
    identifiers = set(re.findall(r'\b[A-Za-z_][A-Za-z0-9_]*\b', '\n'.join(
        path.read_text(encoding='utf-8-sig') for path in files)))
    identifiers.update(identifier for group in identities.values() if isinstance(group, list) for identifier in group)
    identifiers.update(identifier for entries in identities['codex'].values() for identifier in entries)
    for source in ('FishingData.lua', 'FishingScripts.lua', 'ObjectiveData.lua', 'Objectives.lua', 'WeaponData.lua', 'RunData.lua'):
        path = content / 'Scripts' / source
        if path not in files:
            files.append(path)
    names = {}
    aliases = {}
    for name in ('HelpText', 'MiscText'):
        path = content / 'Game/Text/en' / f'{name}.en.sjson'
        source = re.sub(r'/\*.*?\*/', '', path.read_text(encoding='utf-8-sig'), flags=re.DOTALL)
        starts = list(re.finditer(r'\bId\s*=\s*"([^"\\]+)"', source))
        records = text_records(path)
        for index, match in enumerate(starts):
            body = source[match.end():starts[index + 1].start() if index + 1 < len(starts) else len(source)]
            record = records[match[1]]
            if (re.search(r'\bOverwriteLocalization\s*=\s*true', body)
                    or 'InheritFrom' in record and 'DisplayName' not in record):
                aliases[match[1]] = record
    localized = {}
    for language in ('zh-CN', 'en'):
        # Native language-independent aliases retain their inheritance or
        # translated Keywords when a locale omits the structural record.
        records = dict(aliases)
        for name in ('HelpText', 'MiscText'):
            path = content / 'Game/Text' / language / f'{name}.{language}.sjson'
            files.append(path)
            records.update(text_records(path))
        for identifier in sorted(identifiers):
            label = render_text(records, text_ids.get(identifier, identifier), 'DisplayName')
            if label: names.setdefault(identifier, {})[language] = label
        for path in sorted((content / 'Game/Text' / language).glob('_*.' + language + '.sjson')):
            files.append(path)
            records.update(text_records(path))
        localized[language] = records
    identities['fish'], identities['objectives'] = record_ids(content, localized, names)
    names = {key: value for key, value in names.items() if len(value) == 2}
    if not all(key in names for key in identities['fish']):
        raise ValueError('Missing native fish name')
    scenes = extract_scenes(scene_paths, localized)
    return {'schemaVersion': 1, 'mirrorRows': mirror, 'weaponOrder': list(weapons), 'weapons': weapons,
            'names': names, 'questRewards': extract_quest_rewards(content), 'scenes': scenes, 'nativeIds': identities,
            'sourceEvidence': {'method': 'Static native tables, displayed scene lines/choices and same-ID official bilingual text.',
                'files': {str(path.relative_to(content)): hashlib.sha256(path.read_bytes()).hexdigest()
                          for path in [*files, content / 'Scripts/ConsumableData.lua']}}}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--content', type=Path, required=True)
    parser.add_argument('--output', type=Path, default=MODULE_ROOT / 'backend/save_catalog.json')
    args = parser.parse_args()
    args.output.write_text(json.dumps(generate(args.content), ensure_ascii=False, indent=2) + '\n')
