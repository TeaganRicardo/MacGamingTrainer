"""Present native settings in Core's generic Save Editor."""

from __future__ import annotations

from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Any, Optional

from core.save_editor import CatalogSaveWorkspace, SaveDomainSpec, SaveEditorSpec, SaveFieldCatalog, SaveFieldSpec
from core.structured_save_edit import SaveEditorWorkspaceRegistry, StructuredSaveEditSession, StructuredSaveEligibility

from .settings import Entry, JsonScalar, SettingsCodec, SettingsDocument, SettingsFormatError, supports_settings

if TYPE_CHECKING:
    from core.save_resolution import ResolvedSaveFile
    from core.save_service import CoreSaveService

_DOMAINS = {
    'assist': ('Saved Assist Mode', '已保存的辅助模式'),
    'assistCurrent': ('Current Assist Mode', '当前辅助模式'),
    'options': ('Options', '选项'),
    'custom': ('Custom Mode', '自定义模式'),
}
_NAMES = {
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


def _editor_files(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
    return [
        {'rootId': item.root_id, 'relativePath': item.relative_path}
        for item in files
        if supports_settings(item.relative_path)
    ]


def _default_source(files: Sequence[ResolvedSaveFile]) -> Optional[dict[str, str]]:
    choices = _editor_files(files)
    options = [choice for choice in choices if Path(choice['relativePath']).name == 'dc_options.json']
    if len(options) == 1:
        return options[0]
    return choices[0] if len(choices) == 1 else None


_INVENTORY_ELIGIBILITY = StructuredSaveEligibility(_editor_files, supports_settings, _default_source)


def _inventory(service: CoreSaveService, snapshot_id: Optional[str]) -> dict[str, Any]:
    return CatalogSaveWorkspace.inventory(service, _INVENTORY_ELIGIBILITY, snapshot_id)


def _field_spec(identifier: str, entry: Entry) -> SaveFieldSpec:
    domain, _, name = identifier.partition('.')
    names = _localized(_DOMAINS[domain])

    def read(document: SettingsDocument) -> tuple[bool, Any]:
        return True, document.entries[identifier].value

    def write(document: SettingsDocument, value: JsonScalar) -> None:
        document.draft[identifier] = value

    return SaveFieldSpec(
        identifier,
        domain,
        entry.path,
        _localized(_NAMES[name]),
        domain,
        names,
        domain,
        names,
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
) -> CatalogSaveWorkspace[SettingsDocument]:
    selected = source if source is not None else _default_source(service.source_files(snapshot_id))
    if not isinstance(selected, Mapping) or not isinstance(path := selected.get('relativePath'), str):
        raise SettingsFormatError('Select one Dead Cells settings document.')
    codec = SettingsCodec(path)
    is_options = codec.filename == 'dc_options.json'

    def same_kind(raw: str) -> bool:
        return supports_settings(raw) and (Path(raw).name == 'dc_options.json') == is_options

    def targets(files: Sequence[ResolvedSaveFile]) -> list[dict[str, Any]]:
        return [item for item in _editor_files(files) if same_kind(item['relativePath'])]

    eligibility = StructuredSaveEligibility(_editor_files, supports_settings, target_files=targets)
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
) -> SaveEditorWorkspaceRegistry[CatalogSaveWorkspace[SettingsDocument]]:
    return SaveEditorWorkspaceRegistry(get_save_service, inventory=_inventory, open_workspace=_open)
