"""Declarative cheat catalog for the Reference Fixture template module.

Each entry pairs with a `TrainerCheatDefinition` in the frontend's
`ReferenceFixtureCheats`. The catalog is checked against the command contract
when the backend loads, so a renamed command fails at startup.
"""

from core.cheats import CheatBackendAction, CheatCatalog, CheatDefinition, CheatLabel

from .command_contract import COMMAND_SPECS

REFERENCE_FIXTURE_CHEAT_CATALOG = CheatCatalog(
    (
        CheatDefinition(
            id='sampleFeature',
            kind='toggle',
            label=CheatLabel(zh_cn='示例功能', en='Reference Feature'),
            action=CheatBackendAction('set_enabled', value_param='value'),
            shortcut_id='toggleFeature',
            default_value=False,
        ),
    )
)
REFERENCE_FIXTURE_CHEAT_CATALOG.validate_commands(COMMAND_SPECS)
