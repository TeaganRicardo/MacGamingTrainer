"""Declarative cheat catalog for Dead Cells.

Each entry pairs with a `TrainerCheatDefinition` in the frontend's
`DeadCellsCheats`. The catalog is checked against the command contract when
the backend loads, so a renamed command fails at startup.
"""

from core.cheats import CheatBackendAction, CheatCatalog, CheatDefinition, CheatLabel

from .command_contract import COMMAND_SPECS

DEAD_CELLS_CHEAT_CATALOG = CheatCatalog(
    (
        CheatDefinition(
            id='infiniteHealth',
            kind='toggle',
            label=CheatLabel(zh_cn='无限生命', en='Infinite Health'),
            action=CheatBackendAction('set_desired', {'feature': 'infiniteHealth'}, 'value'),
            shortcut_id='infiniteHealth',
            default_value=False,
        ),
        CheatDefinition(
            id='gameSpeed',
            kind='value',
            label=CheatLabel(zh_cn='游戏速度', en='Game Speed'),
            action=CheatBackendAction('set_desired', {'feature': 'gameSpeed'}, 'value'),
            default_value=1.0,
        ),
    )
)
DEAD_CELLS_CHEAT_CATALOG.validate_commands(COMMAND_SPECS)
