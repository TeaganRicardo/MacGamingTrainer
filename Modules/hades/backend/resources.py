"""Resolve Hades game-owned data and the remaining legacy Save/trait lookups."""

from functools import cache
import json

from core.module_manifest import GameModuleManifest, module_manifest_path

module_resource_path = GameModuleManifest.load(module_manifest_path(__package__)).module_resource_path


@cache
def catalog_data():
    data = json.loads(module_resource_path('data/catalog.json').read_text())
    data['resources'] = json.loads(module_resource_path('data/resource_catalog.json').read_text())
    return data


@cache
def _catalog_entries():
    return {row['id']: row for row in catalog_data()['entries']}


def get_entry(identifier):
    return _catalog_entries().get(identifier)


def trait_names():
    return catalog_data()['traitNames']


def trait_description(identifier):
    entry = get_entry(identifier)
    if entry is not None:
        return entry['descriptions']
    return catalog_data()['traitDescriptions'].get(identifier, {})


def _localized(row, language):
    result = {**row, 'name': row['names'][language], 'description': row['descriptions'][language]}
    if 'sourceNames' in row:
        result['sourceName'] = row['sourceNames'][language]
    return result


def resource_catalog(language='zh-CN'):
    if language not in ('zh-CN', 'en'):
        raise ValueError('Unsupported Hades catalog language.')
    return [_localized(row, language) for row in catalog_data()['resources']]
