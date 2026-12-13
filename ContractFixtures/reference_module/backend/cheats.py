"""The Reference catalog owns identities and defaults; localized copy stays in the module tables."""

from functools import lru_cache
import json

from core.cheats import CheatBackendAction, CheatCatalog, CheatDefinition, CheatLabel
from core.module_manifest import GameModuleManifest, module_manifest_path

from .command_contract import COMMAND_SPECS


@lru_cache(maxsize=2)
def _table(language):
    manifest = GameModuleManifest.load(module_manifest_path(__package__))
    path = manifest.module_resource_path(f'{manifest.id}.{language}.json')
    return json.loads(path.read_text(encoding='utf-8'))['entries']


def _label(key):
    return CheatLabel(zh_cn=_table('zh-CN')[key], en=_table('en')[key], key=key)


GOLD_BOUNDS = (0, 9999)
GOLD = CheatDefinition(
    id='gold',
    kind='value',
    label=_label('referenceFixture.metric.gold'),
    action=CheatBackendAction('set_gold', value_param='value'),
    default_value=0,
    bounds=GOLD_BOUNDS,
)
SAMPLE_FEATURE = CheatDefinition(
    id='sampleFeature',
    kind='toggle',
    label=_label('referenceFixture.feature.sample'),
    action=CheatBackendAction('set_enabled', value_param='value'),
    shortcut_id='toggleFeature',
    default_value=False,
)

REFERENCE_FIXTURE_CHEAT_CATALOG = CheatCatalog((SAMPLE_FEATURE, GOLD))
REFERENCE_FIXTURE_CHEAT_CATALOG.validate_commands(COMMAND_SPECS)
