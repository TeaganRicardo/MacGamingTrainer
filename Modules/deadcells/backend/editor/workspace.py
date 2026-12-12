"""Present native settings in Core's generic Save Editor."""

from __future__ import annotations

from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Any, Optional, Union, cast

from core.save_editor import CatalogSaveWorkspace, SaveDomainSpec, SaveEditorSpec, SaveFieldCatalog, SaveFieldSpec
from core.structured_save_edit import (
    SaveEditorWorkspaceRegistry,
    StructuredSaveCodec,
    StructuredSaveEditSession,
    StructuredSaveEligibility,
)

from .binary import SlotCodec, SlotDocument, supports_slot
from .binary.slot import SlotEntry
from .settings import Entry, JsonScalar, SettingsCodec, SettingsDocument, SettingsFormatError, supports_settings

if TYPE_CHECKING:
    from core.save_resolution import ResolvedSaveFile
    from core.save_service import CoreSaveService

EditorDocument = Union[SettingsDocument, SlotDocument]

_DOMAINS = {
    'progression': ('Permanent Progression', '永久进度'),
    'checkpoint': ('Run Checkpoint', '局内检查点'),
    'assist': ('Saved Assist Mode', '已保存的辅助模式'),
    'assistCurrent': ('Current Assist Mode', '当前辅助模式'),
    'options': ('Options', '选项'),
    'custom': ('Custom Mode', '自定义模式'),
}
_NAMES = {
    'LadderKey': ('Vine Rune', '藤蔓符文'),
    'TeleportKey': ('Teleportation Rune', '传送符文'),
    'BreakableGroundKey': ('Ram Rune', '牧羊符文'),
    'WallJumpKey': ('Spider Rune', '蜘蛛符文'),
    'HomKey': ('Homunculus Rune', '人造人符文'),
    'CustomKey': ('Customization Rune', '自定义符文'),
    'ScoringKey': ("Challenger’s Rune", '挑战者符文'),
    'ExploKey': ("Explorer’s Rune", '探索者符文'),
    'BackPackKey': ('Backpack', '背包'),
    'unlocked': ('Unlocked', '已解锁'),
    'investedCells': ('Invested cells', '已投入细胞'),
    'forgeCells': ('Invested cells', '已投入细胞'),
    'deathMoney': ('Carried gold', '继承金币'),
    'deathCells': ('Carried cells', '继承细胞'),
    'unlockedBossCells': ('Absorbed Boss Stem Cells', '已吸收的起源细胞'),
    'bossRuneActivated': ('Active Boss Stem Cells', '启用的起源细胞'),
    'life': ('Health', '生命'),
    'maxLife': ('Maximum health', '生命上限'),
    'money': ('Gold', '金币'),
    'cells': ('Cells', '细胞'),
    'enabled': ('Enable Assist Mode', '开启辅助模式'),
    'continueEnabled': ('Multiple deaths', '允许多次死亡'),
    'gameContinue': ('Allowed deaths', '允许死亡次数'),
    'easyParry': ('Easier parry', '招架更简单'),
    'easyTrap': ('Slower traps', '陷阱变慢'),
    'revealMap': ('Reveal the map', '显示全地图'),
    'trapDamage': ('Trap damage', '陷阱伤害'),
    'enemyHealth': ('Enemies’ health', '敌人生命'),
    'enemyDamage': ('Enemies’ damage', '敌人伤害'),
    'lockMimicSpawn': ('Disable Mimic spawns', '阻止拟态怪出现'),
    'modeAuto': ('Auto-Hit', '自动攻击'),
    'autoBreakDoors': ('Destroy doors', '破坏所有门'),
    'slowerMobs': ('Slower enemies', '敌人变慢'),
    'showModsUI': ('Show the mod selection menu', '显示模组选择菜单'),
    'numMaxPotions': ('Health Flask capacity', '血瓶容量'),
    'cursedChestNumCurse': ('Cursed chest penalty', '诅咒宝箱惩罚'),
    'numBossCells': ('Boss Stem Cell level', '起源细胞等级'),
    'startingMoney': ('Starting gold', '初始金币'),
    'mutationLimit': ('Mutation limit', '变异数量上限'),
    'colorless': ('Colorless equipment', '无色装备'),
    'legendary': ('Legendary equipment', '传奇装备'),
    'unlimitedAmmo': ('Unlimited ammo', '无限弹药'),
    'legendariesDisabled': ('Disable legendary drops', '关闭传奇装备掉落'),
    'forgeUndergroundDisabled': ('Disable the Legendary Forge', '关闭传奇铸造所'),
    'perkDisabled': ('Disable mutations', '关闭变异'),
    'chargedObjectDisabled': ('Disable charged skills', '关闭蓄力技能'),
    'freeObjectDisabled': ('Disable free items', '关闭免费装备'),
    'affixesDisabled': ('Disable affixes', '关闭词缀'),
    'authorizeDoublons': ('Allow duplicate equipment', '允许重复装备'),
    'unlockFountain': ('Health Fountain never breaks', '补给泉永不损坏'),
    'oldShopCategories': ('Use the old shop categories', '使用旧商店分类'),
    'curseHitOnePercent': ('Survive hits while cursed', '诅咒中受击后保留生命'),
    'hasInfection': ('Enable Malaise', '启用疫病'),
    'randomSkin': ('Random Outfit', '随机装束'),
    'randomSkinEveryLevel': ('Random outfit each biome', '每个关卡随机装束'),
    'randomHead': ('Random Head', '随机头部'),
    'randomHeadEveryLevel': ('Random head each biome', '每个关卡随机头部'),
    'fixedSeed': ('Fixed seed', '固定种子'),
}


def _localized(pair: tuple[str, str]) -> dict[str, str]:
    return {'en': pair[0], 'zh-CN': pair[1]}


def _file_kind(path: str) -> str:
    if supports_slot(path):
        return 'slot'
    if supports_settings(path):
        return 'options' if Path(path).name == 'dc_options.json' else 'custom'
    return ''


def _supports_editor(path: str) -> bool:
    return bool(_file_kind(path))


def _editor_files(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
    return [
        {'rootId': item.root_id, 'relativePath': item.relative_path}
        for item in files
        if _supports_editor(item.relative_path)
    ]


def _default_source(files: Sequence[ResolvedSaveFile]) -> Optional[dict[str, str]]:
    choices = _editor_files(files)
    slots = [choice for choice in choices if supports_slot(choice['relativePath'])]
    if len(slots) == 1:
        return slots[0]
    options = [choice for choice in choices if Path(choice['relativePath']).name == 'dc_options.json']
    if len(options) == 1:
        return options[0]
    return choices[0] if len(choices) == 1 else None


_INVENTORY_ELIGIBILITY = StructuredSaveEligibility(_editor_files, _supports_editor, _default_source)


def _inventory(service: CoreSaveService, snapshot_id: Optional[str]) -> dict[str, Any]:
    return CatalogSaveWorkspace.inventory(service, _INVENTORY_ELIGIBILITY, snapshot_id)


def _field_spec(identifier: str, entry: Union[Entry, SlotEntry]) -> SaveFieldSpec:
    domain = identifier.partition('.')[0]
    group_id = owner_id = domain
    group_names = owner_names = _localized(_DOMAINS[domain])
    if isinstance(entry, SlotEntry) and len(entry.path) > 2:
        group = entry.path[1]
        group_id = f'{domain}.{group}'
        group_names = _localized(
            {
                'rune': ('Runes', '符文'),
                'forge': ('Legendary Forge', '传奇铸造所'),
                'blueprint': ('Existing blueprint entries', '已有蓝图条目'),
            }[group]
        )
        owner_id = f'{group_id}.{entry.path[2]}' if entry.native_name else group_id
        owner_names = _localized((entry.native_name, entry.native_name)) if entry.native_name else group_names

    def read(document: EditorDocument) -> tuple[bool, Any]:
        return True, document.entries[identifier].value

    def write(document: EditorDocument, value: JsonScalar) -> None:
        document.draft[identifier] = value

    return SaveFieldSpec(
        identifier,
        domain,
        entry.path,
        _localized(_NAMES[entry.field.name]),
        group_id,
        group_names,
        owner_id,
        owner_names,
        entry.field.kind,
        min_value=entry.field.minimum if entry.field.kind != 'boolean' else None,
        max_value=entry.field.maximum if entry.field.kind != 'boolean' else None,
        read=read,
        write=write,
    )


def _open(
    service: CoreSaveService,
    *,
    snapshot_id: Optional[str] = None,
    source: Optional[Mapping[str, Any]] = None,
    target: Optional[Mapping[str, Any]] = None,
) -> CatalogSaveWorkspace[EditorDocument]:
    selected = source if source is not None else _default_source(service.source_files(snapshot_id))
    if not isinstance(selected, Mapping) or not isinstance(path := selected.get('relativePath'), str):
        raise SettingsFormatError('Select one Dead Cells save or settings document.')
    kind = _file_kind(path)
    if not kind:
        raise SettingsFormatError('Select one supported Dead Cells save or settings document.')
    codec = cast(StructuredSaveCodec[EditorDocument], SlotCodec(path) if kind == 'slot' else SettingsCodec(path))

    def same_kind(raw: str) -> bool:
        return _file_kind(raw) == kind

    def targets(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
        return [item for item in _editor_files(files) if same_kind(item['relativePath'])]

    eligibility = StructuredSaveEligibility(_editor_files, _supports_editor, target_files=targets)
    # On source selection the generic client can still include the old target.
    # Carry it over only when it belongs to the newly selected native format.
    if isinstance(target, Mapping) and isinstance(target_path := target.get('relativePath'), str):
        if not same_kind(target_path):
            target = None
    session = StructuredSaveEditSession.open_selected(
        service,
        codec,
        eligibility,
        source=selected,
        snapshot_id=snapshot_id,
        target=target,
        default_target=snapshot_id is None,
    )
    fields = tuple(_field_spec(key, entry) for key, entry in session.document.entries.items())
    active_domains = {field.domain for field in fields}
    domains = tuple(
        SaveDomainSpec(key, _localized(names), 'gearshape') for key, names in _DOMAINS.items() if key in active_domains
    )
    spec = SaveEditorSpec(
        codec,
        eligibility,
        SaveFieldCatalog(domains, fields),
        finalize_candidate=lambda document: document.stage(document.draft),
    )
    return CatalogSaveWorkspace(session, spec)


def make_settings_editor(
    get_save_service: Callable[[], Optional[CoreSaveService]],
) -> SaveEditorWorkspaceRegistry[CatalogSaveWorkspace[EditorDocument]]:
    return SaveEditorWorkspaceRegistry(get_save_service, inventory=_inventory, open_workspace=_open)
