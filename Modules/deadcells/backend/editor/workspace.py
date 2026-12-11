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
    'enabled': ('Assist Mode', '辅助模式'),
    'continueEnabled': ('Allow continues', '允许续关'),
    'gameContinue': ('Continue count', '续关次数'),
    'easyParry': ('Easier parries', '简化招架'),
    'easyTrap': ('Easier traps', '简化陷阱'),
    'revealMap': ('Reveal map', '揭示地图'),
    'trapDamage': ('Trap damage', '陷阱伤害'),
    'enemyHealth': ('Enemy health', '敌人生命'),
    'enemyDamage': ('Enemy damage', '敌人伤害'),
    'lockMimicSpawn': ('Disable Mimics', '禁用宝箱怪'),
    'modeAuto': ('Auto-hit nearby enemies', '自动攻击附近敌人'),
    'autoBreakDoors': ('Automatically break doors', '自动破门'),
    'slowerMobs': ('Slower enemies', '降低敌人速度'),
    'showModsUI': ('Show mod menu', '显示模组菜单'),
    'numMaxPotions': ('Maximum flasks', '药瓶上限'),
    'cursedChestNumCurse': ('Cursed chest curse count', '诅咒宝箱的诅咒层数'),
    'numBossCells': ('Active Boss Stem Cells', '启用的起源细胞'),
    'startingMoney': ('Starting gold', '初始金币'),
    'mutationLimit': ('Mutation limit', '变异上限'),
    'colorless': ('Colorless equipment', '无色装备'),
    'legendary': ('Legendary equipment', '传奇装备'),
    'unlimitedAmmo': ('Unlimited ammo', '无限弹药'),
    'legendariesDisabled': ('Disable legendary items', '禁用传奇装备'),
    'forgeUndergroundDisabled': ('Disable Legendary Forge', '禁用传奇铸造所'),
    'perkDisabled': ('Disable mutations', '禁用变异'),
    'chargedObjectDisabled': ('Disable charged items', '禁用蓄力道具'),
    'freeObjectDisabled': ('Disable free items', '禁用免费道具'),
    'affixesDisabled': ('Disable affixes', '禁用词缀'),
    'authorizeDoublons': ('Allow duplicate gear', '允许携带重复装备'),
    'unlockFountain': ('Unlock fountains', '解锁补给泉'),
    'oldShopCategories': ('Use old shop categories', '使用旧商店分类'),
    'curseHitOnePercent': ('Curse hit damage', '诅咒受击伤害'),
    'hasInfection': ('Enable Malaise', '启用疫病'),
    'randomSkin': ('Random outfit', '随机服装'),
    'randomSkinEveryLevel': ('Random outfit each level', '每关随机服装'),
    'randomHead': ('Random head', '随机头部'),
    'randomHeadEveryLevel': ('Random head each level', '每关随机头部'),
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
