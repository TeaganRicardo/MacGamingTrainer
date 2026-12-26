#!/usr/bin/env python3
"""Freeze the supported build's editable items with the game's own names and descriptions.

Reads two Unity asset bundles from an installed copy. No game launch:
    uv run --python 3.12 --with UnityPy python Modules/dave_the_diver/tools/generate_item_catalog.py

A game update can rename both bundles and add items without a name in both App
languages. Review the skipped items that this prints before accepting a new catalog.
"""
import argparse
import json
from pathlib import Path
import re

MODULE = Path(__file__).resolve().parents[1]
BUNDLES = Path('~/Library/Application Support/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app'
               '/Contents/Resources/Data/StreamingAssets/aa/StandaloneOSX').expanduser()
SHEETS = '2f7f5b7958262e6502495d5a5638684f.bundle'
TEXTS = '5eb3c6ccaf987c93a8ee4b94efa02f21.bundle'
JUNGLE_DLC = 4
SEA_PEOPLE, JUNGLE = 'scene_MermanVillage', 'DR_Jungle_Lobby'

# IngredientsType values. SystemOnly rows are leftovers that no recipe uses.
INGREDIENT_GROUPS = {0: 'Ingredients_SeaFood', 1: 'Ingredients_Secret', 2: 'Ingredients_Vegetable',
                     3: 'Ingredients_Condiment', 87: 'Ingredients_Secret'}
# ItemType values. Mission, key, costume and furniture items carry story or
# unlock state beside their count, so they are left out.
INVENTORY_GROUPS = {0: 'UI_DuffWeapon_Pop_Material', 2: 'UI_DuffWeapon_Pop_Material',
                    6: 'UI_DuffWeapon_Pop_Material', 23: 'UI_PotionCraftPotion'}
# The sea people farm keeps its own table. Its other row is a plot expansion.
SEED = 17
JUNGLE_TYPES = {6, 42, 43, 61, 62, 80, 81}
JUNGLE_GROUPS = {'Material': 'UI_Jungle_Inventory_Category_Material', 'Lives': 'UI_Jungle_Inventory_Category_Lives',
                 'UsableItem': 'UI_Jungle_InventorySort_UseItemFirst'}
OTHER = 'UI_Jungle_Inventory_Category_ETC'
# In picker order, like the game's own tabs.
PLACES = (None, SEA_PEOPLE, JUNGLE)
GROUPS = ('Ingredients_SeaFood', 'Ingredients_Vegetable', 'Ingredients_Condiment', 'Ingredients_Secret',
          'UI_DuffWeapon_Pop_Material', 'UI_PotionCraftPotion', 'Shop_Category_Seed',
          *JUNGLE_GROUPS.values(), OTHER)


def objects(path, kind):
    import UnityPy
    if not path.is_file():
        raise SystemExit(f'{path} is missing. This build may use another name for the bundle.')
    return [item for item in UnityPy.load(str(path)).objects if item.type.name == kind]


def sheets(path):
    """Decode `Name@/[rows]@/Name@/[rows]` from the item and farm tables."""
    result, decoder = {}, json.JSONDecoder()
    for asset in (item.read() for item in objects(path, 'TextAsset')):
        if asset.m_Name in ('DR_GameData_Item', 'DR_GameData_Farm'):
            text = asset.m_Script.lstrip('\ufeff')
            for match in re.finditer(r'(?:^|@/)(Items|Ingredients|MermanFarmItem)@/', text):
                result[match[1]] = decoder.raw_decode(text, match.end())[0]
    return result['Items'], result['Ingredients'], result['MermanFarmItem']


def texts(path):
    result = {}
    for item in objects(path, 'MonoBehaviour'):
        for row in item.read_typetree().get('dataArray', []):
            result[row['name']] = {'en': row['english'], 'zh-CN': row['chinese']}
    return result


def clean(names):
    """Drop Unity's text markup and decode its line breaks. One description quotes a <title>."""
    return {language: re.sub(r'</?(?:b|i|color|size|sprite)\b[^>]*>', '', text or '').replace('\\n', '\n').strip()
            for language, text in names.items()}


def generate(items, ingredients, seeds, text):
    rows, skipped = [], []

    def add(store, identifier, item, group, place=None):
        name = item['ItemTextID']
        names, descriptions = (clean(text.get(key, {})) for key in (name, item['ItemDescID']))
        if not names.get('en') or not names.get('zh-CN'):
            skipped.append(f'{store} {identifier} {name}')
            return
        rows.append(((PLACES.index(place), GROUPS.index(group), store, identifier), names, descriptions))

    linked = {}
    for item in items:
        linked.setdefault(item['ItemDataID'], []).append(item)
    for row in ingredients:
        group = INGREDIENT_GROUPS.get(row['Type'])
        if not row['IsUse'] or not group or row['TID'] not in linked:
            continue
        # The ingredient has no name of its own; its inventory item does.
        item = min(linked[row['TID']], key=lambda item: (item['ItemType'] != 4, item['TID']))
        if item['DLCType'] == JUNGLE_DLC:
            add('jungleIngredients', row['TID'], item,
                OTHER if group == 'Ingredients_Secret' else group, JUNGLE)
        else:
            add('ingredients', row['TID'], item, group)
    for item in items:
        kind, jungle = item['ItemType'], item['DLCType'] == JUNGLE_DLC
        if jungle and kind in JUNGLE_TYPES and item['CategoryType'] not in ('IngredientFish', 'Ingredients'):
            add('jungleItems', item['TID'], item,
                JUNGLE_GROUPS.get(item['CategoryType'], OTHER), JUNGLE)
        elif not jungle and kind in INVENTORY_GROUPS:
            add('inventory', item['TID'], item, INVENTORY_GROUPS[kind])
    for seed in seeds:
        if seed['ItemType'] == SEED:
            add('seaPeople', seed['TID'], seed, 'Shop_Category_Seed', SEA_PEOPLE)
    groups, output = {}, []
    for (place, group, store, identifier), names, descriptions in sorted(rows, key=lambda row: row[0]):
        parts = [part for part in (PLACES[place], GROUPS[group]) if part]
        titles = [clean(text[part]) for part in parts]
        key = '.'.join(parts)
        groups[key] = {language: ' · '.join(title[language] for title in titles) for language in names}
        # The store names match DaveLive.stores, in the order of DaveStore in native/DaveRuntime.h.
        output.append({'id': f'{store}/{identifier}', 'group': key, 'names': names, 'descriptions': descriptions,
                       'params': {'store': store, 'item': identifier}})
    return {'groups': [{'id': key, 'names': names} for key, names in groups.items()], 'items': output}, skipped


def main():
    build = json.loads((MODULE / 'module.json').read_text(encoding='utf-8'))['supportedBuild']
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--bundles', type=Path, default=BUNDLES)
    parser.add_argument('--output', type=Path, default=MODULE / build['referenceDirectory'] / 'item_catalog.json')
    options = parser.parse_args()
    catalog, skipped = generate(*sheets(options.bundles / SHEETS), texts(options.bundles / TEXTS))
    lines = [f' "{name}": [\n  ' + ',\n  '.join(json.dumps(row, ensure_ascii=False) for row in catalog[name]) + '\n ]'
             for name in ('groups', 'items')]
    options.output.write_text('{\n' + ',\n'.join(lines) + '\n}\n', encoding='utf-8')
    print(f'{options.output.name}: {len(catalog["items"])} items in {len(catalog["groups"])} groups')
    print(f'Skipped without both names: {len(skipped)}', *skipped, sep='\n  ')
    bare = [row['id'] for row in catalog['items'] if len([*filter(None, row['descriptions'].values())]) < 2]
    print(f'Without both descriptions: {len(bare)}', *bare, sep='\n  ')


if __name__ == '__main__':
    main()
