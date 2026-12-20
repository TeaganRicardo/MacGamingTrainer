"""Standard controls. Native preference names stay stable across saved profiles."""

from core.cheats import CheatBackendAction, CheatCatalog, CheatDefinition, CheatLabel


def _toggle(key: str, zh: str, en: str, feature: str | None = None) -> CheatDefinition:
    return CheatDefinition(
        key,
        'toggle',
        CheatLabel(zh, en),
        CheatBackendAction('set_desired', {'feature': feature or key}, 'value'),
        shortcut_id=key,
        default_value=False,
    )


def _value(key: str, zh: str, en: str, default: float) -> CheatDefinition:
    return CheatDefinition(
        key,
        'value',
        CheatLabel(zh, en),
        CheatBackendAction('set_desired', {'feature': key}, 'value'),
        default_value=default,
    )


def _action(key: str, zh: str, en: str, command: str, *, shortcut: bool = True, **params: object) -> CheatDefinition:
    return CheatDefinition(
        key,
        'one_shot',
        CheatLabel(zh, en),
        CheatBackendAction(command, params),
        shortcut_id=key if shortcut else None,
    )


DEAD_CELLS_CHEAT_CATALOG = CheatCatalog(
    (
        _toggle('invincibility', '无敌模式', 'Invincibility', 'invincible'),
        _toggle('infiniteHealth', '保持满血', 'Keep Health Full'),
        _toggle('noSkillCooldowns', '技能无冷却', 'No Skill Cooldowns'),
        _toggle('infiniteAmmo', '无限弹药', 'Infinite Ammo'),
        _toggle('rapidFire', '快速射击', 'Rapid Fire'),
        _toggle('invisible', '隐身', 'Invisible'),
        _toggle('infiniteGold', '无限金币', 'Infinite Gold'),
        _toggle('infiniteCells', '无限细胞', 'Infinite Cells'),
        _toggle('noMalaise', '免疫疫病', 'No Malaise'),
        _toggle('freezeTimer', '冻结计时', 'Freeze Timer', 'stopGameTime'),
        _toggle('infiniteFlasks', '无限生命药瓶', 'Infinite Health Flask', 'unlimitedFlasks'),
        _toggle('unlimitedJumps', '无限跳跃', 'Unlimited Jumps'),
        _toggle('revealHidden', '现形', 'Reveal Hidden'),
        _toggle('oneHitKills', '一击必杀', 'One-Hit Kills'),
        _toggle('noKnockback', '无击退', 'No Knockback'),
        _toggle('freeMovement', '自由移动', 'Free Movement'),
        _toggle('ignoreDoorConditions', '无视开门条件', 'Ignore Door Conditions'),
        _value('equipmentDropChance', '装备掉落率', 'Equipment Drop Chance', -1),
        _value('extraFoodDropChance', '额外食物掉落率', 'Extra Food Drop Chance', -1),
        _value('extraGemDropChance', '额外宝石掉落率', 'Extra Gem Drop Chance', -1),
        _value('blueprintDropChance', '蓝图掉落率', 'Blueprint Drop Chance', -1),
        _value('damageMultiplier', '伤害倍率', 'Damage Multiplier', 1.0),
        _value('cellsMultiplier', '敌人掉落细胞倍率', 'Enemy Cell Drops', 1),
        _value('movementSpeed', '移动速度', 'Movement Speed', 1.0),
        _value('gameSpeed', '游戏速度', 'Game Speed', 1.0),
        _action('refillFlasks', '补满生命药瓶', 'Refill Health Flask', 'live_refill_flasks'),
        _action('liftCurse', '解除诅咒', 'Lift Curse', 'live_set', field='curseCounter', value=0),
        _action('clearMalaise', '清除疫病', 'Clear Malaise', 'live_set', field='heroInfection', value=0),
        _action('addScroll', '威力卷轴', 'Scroll of Power', 'live_add_scroll'),
        _action('revealMap', '显示全地图', 'Reveal the Map', 'live_encounter', action='reveal'),
        _action(
            'activateTeleporters', '激活所有传送门', 'Activate All Teleporters', 'live_encounter', action='teleporters'
        ),
        _action('refreshShop', '刷新商店', 'Refresh the Shop', 'live_refresh_shop'),
        _action('teleportToExit', '传送出口', 'Teleport to Exit', 'live_encounter', action='exit'),
        _action('restockShop', '商店补货', 'Restock the Shop', 'live_restock_shop'),
        _action('resetMutations', '重置变异', 'Reset Mutations', 'live_reset_mutations', shortcut=False),
        _action('makeLegendary', '变为传奇', 'Make Legendary', 'live_make_legendary', shortcut=False),
        _action('reforge', '重铸额外特性', 'Reforge Modifiers', 'live_reforge', shortcut=False),
        _action('collectorProgress', '收藏家蓝图', 'Collector Blueprint', 'live_complete_collector', shortcut=False),
    )
)
# This retired fixture supports fewer commands than the shipping Swift worker.
DEAD_CELLS_CHEAT_CATALOG.validate_commands({
    'status', 'set_desired', 'restore_desired', 'disable_all', 'list_profiles', 'save_profile',
    'load_profile', 'delete_profile', 'diagnostics', 'live_launch', 'live_state',
    'live_apply_preferences', 'live_set', 'live_disable', 'live_encounter', 'live_mutation',
    'live_reset_mutations', 'live_grant_rune', 'live_complete_collector',
    'live_blueprint_discovery', 'live_affix', 'live_add_scroll', 'live_refill_flasks',
    'live_refresh_shop', 'live_restock_shop', 'live_gear_level', 'live_gear_quality',
    'live_reforge', 'live_spawn_equipment', 'live_outfit', 'live_head', 'live_make_legendary',
})
