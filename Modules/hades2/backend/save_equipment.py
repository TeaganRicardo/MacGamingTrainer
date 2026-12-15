"""Hades II durable weapon, aspect, tool, and familiar Save Editor ownership.

Weapon/tool shop purchases write WeaponsUnlocked plus world-upgrade markers.
Familiar ranks own separate purchase membership and retain ever-purchased history.
An aspect level counts native purchased upgrade records; writes normalize the
requested tier sequence without changing a runtime trait stack. Changing a durable selector never edits CurrentRun mounts.
"""

from .error_presentation import Hades2ValueError, SaveBatchValidationError
from .localization import official_descriptions, official_display_names
from .save_document import clone_lua_value, AmbiguousLuaKeyError, LuaTable


_WEAPONS = {
    "WeaponStaffSwing": ("BaseStaffAspect", "StaffClearCastAspect", "StaffSelfHitAspect", "StaffRaiseDeadAspect"),
    "WeaponDagger": ("DaggerBackstabAspect", "DaggerBlockAspect", "DaggerHomingThrowAspect", "DaggerTripleAspect"),
    "WeaponTorch": (
        "TorchSpecialDurationAspect",
        "TorchDetonateAspect",
        "TorchSprintRecallAspect",
        "TorchAutofireAspect",
    ),
    "WeaponAxe": ("AxeRecoveryAspect", "AxeArmCastAspect", "AxePerfectCriticalAspect", "AxeRallyAspect"),
    "WeaponLob": ("LobAmmoBoostAspect", "LobCloseAttackAspect", "LobImpulseAspect", "LobGunAspect"),
    "WeaponSuit": ("BaseSuitAspect", "SuitHexAspect", "SuitMarkCritAspect", "SuitComboAspect"),
}
_TOOLS = ("ToolExorcismBook", "ToolFishingRod", "ToolPickaxe", "ToolShovel")
_FAMILIARS = ("CatFamiliar", "FrogFamiliar", "RavenFamiliar", "HoundFamiliar", "PolecatFamiliar")
_FAMILIAR_UPGRADES = {
    "CatFamiliar": ("CatLastStandHeal", "CatUses", "CatAttack"),
    "FrogFamiliar": ("FrogHealthBonus", "FrogUses", "FrogDamage"),
    "RavenFamiliar": ("RavenCritChanceBonus", "RavenUses", "RavenAttack"),
    "HoundFamiliar": ("HoundManaBonus", "HoundUses", "HoundAttack"),
    "PolecatFamiliar": ("PolecatDodgeBonus", "PolecatUses", "PolecatDamage"),
}
_FAMILIAR_UPGRADE_PARENT = {
    upgrade: familiar for familiar, upgrades in _FAMILIAR_UPGRADES.items() for upgrade in upgrades
}
_FAMILIAR_TOOLS = {
    "FrogFamiliar": "ToolExorcismBook",
    "CatFamiliar": "ToolFishingRod",
    "RavenFamiliar": "ToolPickaxe",
    "HoundFamiliar": "ToolShovel",
    "PolecatFamiliar": "ToolHarvest",
}
# FamiliarData.TraitNames places its player-facing tooltip trait first.
# The familiar owner IDs themselves provide only the pet name in HelpText.
_FAMILIAR_DESCRIPTION_IDS = {
    "FrogFamiliar": "HealthFamiliar",
    "CatFamiliar": "LastStandFamiliar",
    "RavenFamiliar": "CritFamiliar",
    "HoundFamiliar": "DigFamiliar",
    "PolecatFamiliar": "DodgeFamiliar",
}
_ASPECT_PARENT = {aspect: weapon for weapon, aspects in _WEAPONS.items() for aspect in aspects}
_DEFAULT_ASPECTS = {aspects[0] for aspects in _WEAPONS.values()}
_MARKER_FIELDS = ("WeaponsUnlocked", "WorldUpgrades", "WorldUpgradesAdded")


class SaveEquipmentBatchValidationError(SaveBatchValidationError):
    """Equipment batch rejection with the requested actions that caused it."""

    def __init__(self, key, diagnostic, action_ids, *, category="equipment"):
        super().__init__(key, diagnostic, category, action_ids)


def _action_ids(own, related):
    related = set(related)
    return tuple(sorted(intent["id"] for intent in own if intent["id"] in related))


def _conflicting_action_ids(entry, own):
    """Identify staged equipment actions sharing the overwritten owner."""
    related = {entry}
    if entry.startswith("weapon:"):
        weapon = entry[len("weapon:") :]
        related.add("aspectSelection:" + weapon)
        related.update("aspect:" + aspect for aspect in _WEAPONS.get(weapon, ()))
    elif entry.startswith("aspect:"):
        aspect = entry[len("aspect:") :]
        weapon = _ASPECT_PARENT.get(aspect)
        if weapon:
            related.update(("weapon:" + weapon, "aspectSelection:" + weapon))
    elif entry.startswith("aspectSelection:"):
        weapon = entry[len("aspectSelection:") :]
        related.add("weapon:" + weapon)
        selected = next((intent["after"] for intent in own if intent["id"] == entry), None)
        if selected:
            related.add("aspect:" + selected)
    elif entry == "familiarSelection":
        related.update("familiarSelected:" + familiar for familiar in _FAMILIARS)
        selected = next((intent["after"] for intent in own if intent["id"] == entry), None)
        if selected:
            related.add("familiar:" + selected)
    elif entry.startswith("familiar:"):
        familiar = entry[len("familiar:") :]
        related.update(("familiarSelection", "familiarSelected:" + familiar))
        related.update("familiarUpgrade:" + upgrade for upgrade in _FAMILIAR_UPGRADES.get(familiar, ()))
    elif entry.startswith("familiarUpgrade:"):
        familiar = _FAMILIAR_UPGRADE_PARENT.get(entry[len("familiarUpgrade:") :])
        if familiar:
            related.update(("familiar:" + familiar, "familiarSelected:" + familiar, "familiarSelection"))
    elif entry.startswith("familiarSelected:"):
        familiar = entry[len("familiarSelected:") :]
        related.update(("familiarSelection", "familiar:" + familiar))
        related.update("familiarSelected:" + name for name in _FAMILIARS)
    return _action_ids(own, related)


def _state(root):
    state = root["GameState"]
    if not isinstance(state, LuaTable):
        raise Hades2ValueError("hades2.saveEditor.error.operationFailed", "Save Editor GameState is malformed.")
    return state


def _table(state, name, *, create=False):
    value = state.get(name)
    if value is None:
        value = LuaTable()
        if create:
            state[name] = value
    if not isinstance(value, LuaTable):
        raise Hades2ValueError(
            "hades2.saveEditor.error.operationFailed",
            "Save Editor {} is unavailable or malformed.".format(name),
        )
    return value


def _flag(table, key):
    value = table.get(key)
    # Native membership conditions use Lua truth, where 0 and empty strings
    # are true. An explicit desired rank/flag repairs those selected records.
    return value is not None and value is not False


def _markers(state, *, create=False):
    return tuple(_table(state, field, create=create) for field in _MARKER_FIELDS)


def _merge_owner_state(*states):
    if "ambiguous" in states:
        return "ambiguous"
    if "unsupported" in states:
        return "unsupported"
    return None


def _marker_write_state(state, keys):
    try:
        markers = _markers(state)
    except AmbiguousLuaKeyError:
        return "ambiguous"
    except ValueError:
        return "unsupported"
    for table in markers:
        for key in keys:
            try:
                _flag(table, key)
            except AmbiguousLuaKeyError:
                return "ambiguous"
            except ValueError:
                return "unsupported"
    return None


def _selection_write_state(state, weapon):
    try:
        _selection(state, weapon)
    except AmbiguousLuaKeyError:
        return "ambiguous"
    except ValueError:
        return "unsupported"
    return None


def _aspect_tier_keys(aspect):
    return (aspect, *("{}{}".format(aspect, tier) for tier in range(2, 6)))


def _owned(state, key):
    # The actual game gives the starter weapon through WeaponsUnlocked
    # without a corresponding WorldUpgrade purchase. Purchase mirrors are
    # intentionally not equal to ownership for every key.
    return _flag(_table(state, "WeaponsUnlocked"), key)


def _set_owned(state, key, owned):
    current, world, history = _markers(state, create=True)
    for table in (current, world, history):
        _flag(table, key)  # Resolve key uniqueness before changing any mirror.
    was_purchased = _flag(world, key) or (
        _flag(current, key) and key not in _DEFAULT_ASPECTS and key != "WeaponStaffSwing"
    )
    for table in (current, world):
        if owned:
            table[key] = True
        else:
            table.pop(key, None)
    # AddWorldUpgrade distinguishes current ownership from the record of ever
    # being purchased. Tier downgrades and revocation change only the former.
    if owned or was_purchased:
        history[key] = True


def _rank(state, aspect):
    weapon = _ASPECT_PARENT[aspect]
    parent = _owned(state, weapon)
    default = aspect in _DEFAULT_ASPECTS
    owned = parent if default else _owned(state, aspect)
    upgrades = 0
    for rank in range(2, 6):
        key = "{}{}".format(aspect, rank)
        _owned(state, key)
        if key in _table(state, "WeaponsUnlocked"):
            upgrades += 1
    return 1 + upgrades if owned or upgrades else 0


def _tool_level(state, tool):
    first = _owned(state, tool)
    second = _owned(state, tool + "2")
    return 2 if second else (1 if first else 0)


def _familiar_upgrade_keys(upgrade):
    return (upgrade, upgrade + "2", upgrade + "3")


def _familiar_rank(state, upgrade):
    owner = _table(state, "FamiliarUpgrades")
    level = 0
    for key in _familiar_upgrade_keys(upgrade):
        if _flag(owner, key):
            level += 1
    return level


def _familiar_rank_write_state(state, upgrade):
    try:
        _familiar_rank(state, upgrade)
        _flag(_table(state, "FamiliarsUnlocked"), _FAMILIAR_UPGRADE_PARENT[upgrade])
        owners = tuple(_table(state, field) for field in ("FamiliarUpgrades", "WorldUpgrades", "WorldUpgradesAdded"))
        for key in _familiar_upgrade_keys(upgrade):
            for owner in owners:
                _flag(owner, key)
    except AmbiguousLuaKeyError:
        return "ambiguous"
    except ValueError:
        return "unsupported"
    return None


def _set_familiar_rank(state, upgrade, rank):
    # Current purchase membership and ever-purchased history are separate native
    # owners. Downgrading never pretends a previously purchased tier was unseen.
    upgrades = _table(state, "FamiliarUpgrades", create=True)
    current = _table(state, "WorldUpgrades", create=True)
    history = _table(state, "WorldUpgradesAdded", create=True)
    for tier, key in enumerate(_familiar_upgrade_keys(upgrade), 1):
        for owner in (upgrades, current, history):
            _flag(owner, key)
        if _flag(upgrades, key) or _flag(current, key):
            history[key] = True
        if tier <= rank:
            upgrades[key] = current[key] = history[key] = True
        else:
            upgrades.pop(key, None)
            current.pop(key, None)
    if rank:
        _table(state, "FamiliarsUnlocked", create=True)[_FAMILIAR_UPGRADE_PARENT[upgrade]] = True


def _set_rank(state, aspect, level):
    for tier in range(1, 6):
        if tier == 1 and aspect in _DEFAULT_ASPECTS:
            # The free aspect has a separate native unlock bit after the shop
            # is opened. Its absence is valid until then, but revocation cannot
            # leave the bit behind.
            if level == 0:
                _set_owned(state, aspect, False)
            elif level > 1:
                owner = _table(state, "WeaponsUnlocked", create=True)
                _flag(owner, aspect)
                owner[aspect] = True
            continue
        name = aspect if tier == 1 else "{}{}".format(aspect, tier)
        _set_owned(state, name, tier <= level)


def _selection(state, weapon):
    selections = _table(state, "LastWeaponUpgradeName")
    value = selections.get(weapon)
    if value is None:
        return ""
    return None if isinstance(value, LuaTable) else value


def _names(ids, language, game_path):
    native = official_display_names(ids, language, game_path=game_path)
    en = native if language == "en" else official_display_names(ids, "en", game_path=game_path)
    return native, en


def _row(
    entry_id,
    key,
    path,
    name,
    english,
    value,
    kind,
    group,
    *,
    editable=True,
    maximum=None,
    choices=(),
    choice_names=None,
    block_reason_code=None,
    owner_state=None,
    entity_id=None,
    entity_name=None,
):
    row = {
        "id": entry_id,
        "domain": "weapons",
        "rawId": key,
        "path": path,
        "name": name,
        "englishName": english,
        "value": value,
        "valueType": kind,
        "editable": editable,
        "mutationKinds": ["setEnum"] if kind == "enum" and editable else ["set"] if editable else [],
        "group": group,
        "choices": list(choices),
    }
    if entity_id is not None:
        row["entityId"] = entity_id
        row["entityName"] = entity_name
    if maximum is not None:
        row["constraints"] = {"min": 0, "max": maximum, "integer": True}
    if choice_names is not None:
        row["choiceNames"] = choice_names
    if block_reason_code:
        row["blockReasonCode"] = block_reason_code
    if owner_state:
        row["ownerState"] = owner_state
    return row


def rows(root, language="zh-CN", game_path=None):
    state = _state(root)
    zh = language == "zh-CN"
    native, en = _names(
        set(_WEAPONS) | set(_ASPECT_PARENT) | set(_TOOLS) | set(_FAMILIARS) | set(_FAMILIAR_UPGRADE_PARENT),
        language,
        game_path,
    )
    result = []
    world_group = "武器解锁" if zh else "Weapon unlocks"
    aspect_group = "武器形态" if zh else "Weapon aspects"
    tool_group = "采集工具" if zh else "Gathering tools"
    familiar_group = "魔宠" if zh else "Familiars"

    for weapon, aspects in _WEAPONS.items():
        title = native.get(weapon) or weapon
        english = en.get(weapon) or weapon
        weapon_owner_state = None
        owned = None
        try:
            owned = _owned(state, weapon)
        except AmbiguousLuaKeyError:
            weapon_owner_state = "ambiguous"
        except ValueError:
            weapon_owner_state = "unsupported"
        if weapon_owner_state is None:
            marker_keys = [weapon]
            selection_state = None
            if owned is True:
                for aspect in aspects:
                    marker_keys.extend(_aspect_tier_keys(aspect))
                selection_state = _selection_write_state(state, weapon)
            weapon_owner_state = _merge_owner_state(
                _marker_write_state(state, marker_keys),
                selection_state,
            )
        weapon_editable = weapon_owner_state is None
        result.append(
            _row(
                "weapon:" + weapon,
                weapon,
                ["GameState", "WeaponsUnlocked", weapon],
                title,
                english,
                owned,
                "boolean",
                world_group,
                editable=weapon_editable,
                choices=(False, True),
                block_reason_code=(
                    "ambiguousOwner"
                    if weapon_owner_state == "ambiguous"
                    else "unsupportedOwner"
                    if weapon_owner_state == "unsupported"
                    else None
                ),
                owner_state=weapon_owner_state,
                entity_id="weapon:" + weapon,
                entity_name=title,
            )
        )

        for aspect in aspects:
            aspect_owner_state = None
            level = None
            try:
                level = _rank(state, aspect)
            except AmbiguousLuaKeyError:
                aspect_owner_state = "ambiguous"
            except ValueError:
                aspect_owner_state = "unsupported"
            name = native.get(aspect) or aspect
            english_name = en.get(aspect) or aspect
            if aspect_owner_state is None:
                marker_keys = list(_aspect_tier_keys(aspect))
                if owned is False:
                    marker_keys.append(weapon)
                selection_state = _selection_write_state(state, weapon) if aspect not in _DEFAULT_ASPECTS else None
                aspect_owner_state = _merge_owner_state(
                    _marker_write_state(state, marker_keys),
                    selection_state,
                )
            aspect_editable = aspect_owner_state is None
            result.append(
                _row(
                    "aspect:" + aspect,
                    aspect,
                    ["GameState", "WeaponsUnlocked", aspect],
                    title + " · " + name + (" · 等级" if zh else " · Rank"),
                    english + " · " + english_name + " · Rank",
                    level,
                    "integer",
                    aspect_group,
                    editable=aspect_editable,
                    maximum=5,
                    block_reason_code=(
                        "ambiguousOwner"
                        if aspect_owner_state == "ambiguous"
                        else "unsupportedOwner"
                        if aspect_owner_state == "unsupported"
                        else None
                        if aspect_editable
                        else "baseWeaponRequired"
                    ),
                    owner_state=aspect_owner_state,
                    entity_id="weapon:" + weapon,
                    entity_name=title,
                )
            )

        if weapon_owner_state is None:
            selection_owner_state = None
            chosen = None
            try:
                chosen = _selection(state, weapon)
            except AmbiguousLuaKeyError:
                selection_owner_state = "ambiguous"
            except ValueError:
                selection_owner_state = "unsupported"
            choices = ("", *aspects)
            choice_names = {"": "默认形态" if zh else "Default aspect"}
            choice_names.update({aspect: native.get(aspect) or aspect for aspect in aspects})
            result.append(
                _row(
                    "aspectSelection:" + weapon,
                    weapon,
                    ["GameState", "LastWeaponUpgradeName", weapon],
                    title + (" · 装备形态" if zh else " · Selected aspect"),
                    english + " · Selected aspect",
                    chosen,
                    "enum",
                    aspect_group,
                    editable=selection_owner_state is None,
                    choices=choices,
                    choice_names=choice_names,
                    block_reason_code=(
                        "ambiguousOwner"
                        if selection_owner_state == "ambiguous"
                        else "unsupportedOwner"
                        if selection_owner_state == "unsupported"
                        else None
                    ),
                    owner_state=selection_owner_state,
                    entity_id="weapon:" + weapon,
                    entity_name=title,
                )
            )

    for tool in _TOOLS:
        tool_owner_state = None
        level = None
        try:
            level = _tool_level(state, tool)
        except AmbiguousLuaKeyError:
            tool_owner_state = "ambiguous"
        except ValueError:
            tool_owner_state = "unsupported"
        if tool_owner_state is None:
            tool_owner_state = _marker_write_state(state, (tool, tool + "2"))
        name = native.get(tool) or tool
        english = en.get(tool) or tool
        result.append(
            _row(
                "tool:" + tool,
                tool,
                ["GameState", "WeaponsUnlocked", tool],
                name + (" · 等级" if zh else " · Level"),
                english + " · Level",
                level,
                "integer",
                tool_group,
                maximum=2,
                editable=tool_owner_state is None,
                block_reason_code=(
                    "ambiguousOwner"
                    if tool_owner_state == "ambiguous"
                    else "unsupportedOwner"
                    if tool_owner_state == "unsupported"
                    else None
                ),
                owner_state=tool_owner_state,
                entity_id="tool:" + tool,
                entity_name=name,
            )
        )

        access_owner_state = None
        access = None
        try:
            selected = state.get("EquippedFamiliar")
            if selected is not None and (not isinstance(selected, str) or selected not in _FAMILIARS):
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor familiar selection is unknown.",
                )
            access = _owned(state, tool) or _FAMILIAR_TOOLS.get(selected) == tool
        except AmbiguousLuaKeyError:
            access_owner_state = "ambiguous"
        except ValueError:
            access_owner_state = "unsupported"
        access_row = _row(
            "toolSelection:" + tool,
            tool,
            ["GameState", "WeaponsUnlocked", tool],
            name + (" · 可使用" if zh else " · Available"),
            english + " · Available",
            access,
            "boolean",
            tool_group,
            editable=False,
            block_reason_code=(
                "ambiguousOwner"
                if access_owner_state == "ambiguous"
                else "unsupportedOwner"
                if access_owner_state == "unsupported"
                else "noIndependentToolSelection"
            ),
            owner_state=access_owner_state,
            entity_id="tool:" + tool,
            entity_name=name,
        )
        access_row["blockReasonDiagnostic"] = (
            "已解锁的工具均可使用，携带的魔宠也可能提供工具；此版本没有独立的工具装备选择。"
            if zh
            else "Unlocked tools are available together; the selected Familiar may also provide access. This version has no independent tool equipment selection."
        )
        result.append(access_row)

    try:
        familiar_unlocks = _table(state, "FamiliarsUnlocked")
    except AmbiguousLuaKeyError:
        familiar_unlocks = None
        familiar_owner_state = "ambiguous"
    except ValueError:
        familiar_unlocks = None
        familiar_owner_state = "unsupported"
    else:
        familiar_owner_state = None if isinstance(familiar_unlocks, LuaTable) else "unsupported"

    if isinstance(familiar_unlocks, LuaTable) or familiar_owner_state is not None:
        for familiar in _FAMILIARS:
            owner_state = familiar_owner_state
            owned = None
            if isinstance(familiar_unlocks, LuaTable):
                try:
                    owned = _flag(familiar_unlocks, familiar)
                except AmbiguousLuaKeyError:
                    owner_state = "ambiguous"
                except ValueError:
                    owner_state = "unsupported"
            if owner_state is None and owned:
                try:
                    has_upgrades = state.get("FamiliarUpgrades") is not None
                except AmbiguousLuaKeyError:
                    owner_state = "ambiguous"
                else:
                    if has_upgrades:
                        owner_state = _merge_owner_state(
                            *(_familiar_rank_write_state(state, upgrade) for upgrade in _FAMILIAR_UPGRADES[familiar])
                        )
            name = native.get(familiar) or familiar
            english = en.get(familiar) or familiar
            result.append(
                _row(
                    "familiar:" + familiar,
                    familiar,
                    ["GameState", "FamiliarsUnlocked", familiar],
                    name + (" · 已解锁" if zh else " · Unlocked"),
                    english + " · Unlocked",
                    owned,
                    "boolean",
                    familiar_group,
                    editable=owner_state is None,
                    choices=(False, True),
                    block_reason_code=(
                        "ambiguousOwner"
                        if owner_state == "ambiguous"
                        else "unsupportedOwner"
                        if owner_state == "unsupported"
                        else None
                    ),
                    owner_state=owner_state,
                    entity_id="familiar:" + familiar,
                    entity_name=name,
                )
            )

        selection_owner_state = familiar_owner_state
        chosen = None
        if selection_owner_state is None:
            try:
                chosen = state.get("EquippedFamiliar")
            except AmbiguousLuaKeyError:
                selection_owner_state = "ambiguous"
            else:
                if isinstance(chosen, LuaTable):
                    chosen = None
        choices = (
            "",
            *_FAMILIARS,
            *((chosen,) if isinstance(chosen, str) and chosen not in _FAMILIARS and chosen else ()),
        )
        choice_names = {"": "不携带" if zh else "None"}
        choice_names.update({f: native.get(f) or f for f in _FAMILIARS})
        for familiar in _FAMILIARS:
            name, english = native.get(familiar) or familiar, en.get(familiar) or familiar
            selected_owner_state = selection_owner_state
            if selected_owner_state is None:
                try:
                    _flag(familiar_unlocks, familiar)
                except AmbiguousLuaKeyError:
                    selected_owner_state = "ambiguous"
                except ValueError:
                    selected_owner_state = "unsupported"
            result.append(
                _row(
                    "familiarSelected:" + familiar,
                    familiar,
                    ["GameState", "EquippedFamiliar"],
                    name + (" · 携带" if zh else " · Selected"),
                    english + " · Selected",
                    chosen == familiar if selected_owner_state is None else None,
                    "boolean",
                    familiar_group,
                    editable=selected_owner_state is None,
                    choices=(False, True),
                    block_reason_code=(
                        "ambiguousOwner"
                        if selected_owner_state == "ambiguous"
                        else "unsupportedOwner"
                        if selected_owner_state
                        else None
                    ),
                    owner_state=selected_owner_state,
                    entity_id="familiar:" + familiar,
                    entity_name=name,
                )
            )
            for upgrade in _FAMILIAR_UPGRADES[familiar]:
                upgrade_state = _familiar_rank_write_state(state, upgrade)
                rank = None
                try:
                    rank = _familiar_rank(state, upgrade)
                except (AmbiguousLuaKeyError, ValueError):
                    pass
                row = _row(
                    "familiarUpgrade:" + upgrade,
                    upgrade,
                    ["GameState", "FamiliarUpgrades", upgrade],
                    (native.get(upgrade) or upgrade) + (" · 已购等级" if zh else " · Purchased rank"),
                    (en.get(upgrade) or upgrade) + " · Purchased rank",
                    rank,
                    "integer",
                    familiar_group,
                    maximum=len(_familiar_upgrade_keys(upgrade)),
                    editable=upgrade_state is None,
                    block_reason_code=(
                        "ambiguousOwner"
                        if upgrade_state == "ambiguous"
                        else "familiarUpgradeOwnerUnsupported"
                        if upgrade_state
                        else None
                    ),
                    owner_state=upgrade_state,
                    entity_id="familiar:" + familiar,
                    entity_name=name,
                )
                result.append(row)
        result.append(
            _row(
                "familiarSelection",
                "EquippedFamiliar",
                ["GameState", "EquippedFamiliar"],
                "当前魔宠" if zh else "Equipped Familiar",
                "Equipped Familiar",
                chosen or "",
                "enum",
                familiar_group,
                editable=selection_owner_state is None,
                choices=choices,
                choice_names=choice_names,
                block_reason_code=(
                    "ambiguousOwner"
                    if selection_owner_state == "ambiguous"
                    else "unsupportedOwner"
                    if selection_owner_state == "unsupported"
                    else None
                ),
                owner_state=selection_owner_state,
            )
        )
    equipment_choices = [
        row for row in result if row["id"].startswith("aspectSelection:") or row["id"] == "familiarSelection"
    ]
    identities = {value for row in equipment_choices for value in row["choices"] if isinstance(value, str) and value}
    text_ids = identities | {
        _FAMILIAR_DESCRIPTION_IDS[value] for value in identities if value in _FAMILIAR_DESCRIPTION_IDS
    }
    descriptions = (
        {locale: official_descriptions(text_ids, locale, game_path=game_path) for locale in ("en", "zh-CN")}
        if identities
        else {}
    )
    for row in equipment_choices:
        annotated = {}
        for value in row["choices"]:
            text_id = _FAMILIAR_DESCRIPTION_IDS.get(value, value)
            translations = {locale: by_id[text_id] for locale, by_id in descriptions.items() if text_id in by_id}
            if translations:
                annotated[value] = translations
        if annotated:
            row["choiceDescriptions"] = annotated
    return result


def descriptor(root, entry_id, game_path=None):
    if not isinstance(entry_id, str) or not (
        entry_id.startswith(
            ("weapon:", "aspect:", "aspectSelection:", "tool:", "familiar:", "familiarUpgrade:", "familiarSelected:")
        )
        or entry_id == "familiarSelection"
    ):
        return None
    for row in rows(root, "en", game_path=game_path):
        if row["id"] == entry_id:
            if row.get("ownerState") == "ambiguous":
                raise AmbiguousLuaKeyError("Save Editor semantic owner is ambiguous.")
            if row.get("ownerState") == "unsupported":
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor semantic owner is unsupported.",
                )
            return {
                "id": entry_id,
                "domain": "weapons",
                "rawId": row["rawId"],
                "path": row["path"],
                "before": row["value"],
                "valueType": row["valueType"],
                "mutationKinds": tuple(row["mutationKinds"]),
                "constraints": row.get("constraints", {}),
                "choices": row["choices"],
            }
    return None


def validate(descriptor_value, operation, value):
    if operation not in descriptor_value["mutationKinds"]:
        raise Hades2ValueError(
            "hades2.saveEditor.error.invalidMutation",
            "Save Editor equipment mutation is not authorized.",
        )
    kind = descriptor_value["valueType"]
    if kind == "boolean":
        if operation != "set" or type(value) is not bool:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor equipment unlock must be boolean.",
            )
    elif kind == "integer":
        limits = descriptor_value["constraints"]
        if operation != "set" or type(value) is not int or not limits["min"] <= value <= limits["max"]:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor equipment rank is out of range.",
            )
    elif kind == "enum":
        if operation != "setEnum" or type(value) is not str or value not in descriptor_value["choices"]:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor equipment selection is invalid.",
            )
    else:
        raise Hades2ValueError(
            "hades2.saveEditor.error.invalidMutation",
            "Save Editor equipment mutation type is unsupported.",
        )


def apply_intent(root, intent):
    state = _state(root)
    entry_id = intent["id"]
    after = intent["after"]
    if entry_id.startswith("weapon:"):
        weapon = entry_id[len("weapon:") :]
        if weapon not in _WEAPONS:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor weapon is unknown.",
            )
        _set_owned(state, weapon, after)
        if not after:
            for aspect in _WEAPONS[weapon]:
                _set_rank(state, aspect, 0)
            _table(state, "LastWeaponUpgradeName", create=True).pop(weapon, None)
        return
    if entry_id.startswith("aspect:"):
        aspect = entry_id[len("aspect:") :]
        if aspect not in _ASPECT_PARENT:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor aspect is unknown.",
            )
        if not after and aspect in _DEFAULT_ASPECTS:
            weapon = _ASPECT_PARENT[aspect]
            _set_owned(state, weapon, False)
            for related in _WEAPONS[weapon]:
                _set_rank(state, related, 0)
            _table(state, "LastWeaponUpgradeName", create=True).pop(weapon, None)
            return
        # A starter weapon may already be owned without purchase markers.
        # Only create linked parent purchase records if ownership changes.
        if after and not _owned(state, _ASPECT_PARENT[aspect]):
            _set_owned(state, _ASPECT_PARENT[aspect], True)
        _set_rank(state, aspect, after)
        if not after:
            selected = _table(state, "LastWeaponUpgradeName", create=True)
            if selected.get(_ASPECT_PARENT[aspect]) == aspect:
                selected.pop(_ASPECT_PARENT[aspect], None)
        return
    if entry_id.startswith("aspectSelection:"):
        weapon = entry_id[len("aspectSelection:") :]
        if weapon not in _WEAPONS or (after and after not in _WEAPONS[weapon]):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor selected aspect is unknown.",
            )
        owner = _table(state, "LastWeaponUpgradeName", create=True)
        if after:
            if not _owned(state, weapon):
                _set_owned(state, weapon, True)
            _set_rank(state, after, max(1, _rank(state, after)))
            owner[weapon] = after
        else:
            owner.pop(weapon, None)
        return
    if entry_id.startswith("tool:"):
        tool = entry_id[len("tool:") :]
        if tool not in _TOOLS:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor tool is unknown.",
            )
        _set_owned(state, tool, after >= 1)
        _set_owned(state, tool + "2", after == 2)
        return
    if entry_id.startswith("familiar:"):
        familiar = entry_id[len("familiar:") :]
        if familiar not in _FAMILIARS:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor familiar is unknown.",
            )
        table = _table(state, "FamiliarsUnlocked", create=True)
        if after:
            table[familiar] = True
        else:
            table.pop(familiar, None)
            if state.get("EquippedFamiliar") == familiar:
                state.pop("EquippedFamiliar", None)
            if state.get("FamiliarUpgrades") is not None:
                for upgrade in _FAMILIAR_UPGRADES[familiar]:
                    _set_familiar_rank(state, upgrade, 0)
        return
    if entry_id.startswith("familiarUpgrade:"):
        upgrade = entry_id[len("familiarUpgrade:") :]
        if upgrade not in _FAMILIAR_UPGRADE_PARENT:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor equipment mutation is unknown.",
            )
        _set_familiar_rank(state, upgrade, after)
        return
    if entry_id.startswith("familiarSelected:"):
        familiar = entry_id[len("familiarSelected:") :]
        if familiar not in _FAMILIARS:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor familiar is unknown.",
            )
        if after:
            _table(state, "FamiliarsUnlocked", create=True)[familiar] = True
            state["EquippedFamiliar"] = familiar
        elif state.get("EquippedFamiliar") == familiar:
            state.pop("EquippedFamiliar", None)
        return
    if entry_id == "familiarSelection":
        if after:
            _table(state, "FamiliarsUnlocked", create=True)[after] = True
            state["EquippedFamiliar"] = after
        else:
            state.pop("EquippedFamiliar", None)
        return
    raise Hades2ValueError(
        "hades2.saveEditor.error.invalidMutation",
        "Save Editor equipment mutation is unknown.",
    )


def _semantic_values(root):
    """Compact owned-state projection for meaningful automatic effects."""
    state = _state(root)
    values = {}
    for weapon, aspects in _WEAPONS.items():
        try:
            values["weapon:" + weapon] = _owned(state, weapon)
        except (AmbiguousLuaKeyError, ValueError):
            continue
        for aspect in aspects:
            try:
                values["aspect:" + aspect] = _rank(state, aspect)
            except (AmbiguousLuaKeyError, ValueError):
                pass
        try:
            values["aspectSelection:" + weapon] = _selection(state, weapon)
        except (AmbiguousLuaKeyError, ValueError):
            pass
    for tool in _TOOLS:
        try:
            values["tool:" + tool] = _tool_level(state, tool)
        except (AmbiguousLuaKeyError, ValueError):
            pass
    try:
        familiars = _table(state, "FamiliarsUnlocked")
    except (AmbiguousLuaKeyError, ValueError):
        familiars = None
    if isinstance(familiars, LuaTable):
        for familiar in _FAMILIARS:
            try:
                values["familiar:" + familiar] = _flag(familiars, familiar)
            except (AmbiguousLuaKeyError, ValueError):
                pass
        try:
            value = state.get("EquippedFamiliar")
        except AmbiguousLuaKeyError:
            value = object()
        if value is None or isinstance(value, str):
            values["familiarSelection"] = value or ""
            for familiar in _FAMILIARS:
                values["familiarSelected:" + familiar] = value == familiar
        for upgrade in _FAMILIAR_UPGRADE_PARENT:
            try:
                values["familiarUpgrade:" + upgrade] = _familiar_rank(state, upgrade)
            except (AmbiguousLuaKeyError, ValueError):
                pass
    return values


def linked_changes(root, intents, *, game_path):
    own = [intent for intent in intents if intent["domain"] == "weapons"]
    if not own:
        return []
    before = _semantic_values(root)
    english_labels = {row["id"]: row["name"] for row in rows(root, "en", game_path=game_path)}
    candidate = clone_lua_value(root)
    for intent in own:
        apply_intent(candidate, intent)
    after = _semantic_values(candidate)
    edited = {intent["id"] for intent in own}
    changes = []
    entity_selection = any(item.startswith("familiarSelected:") for item in edited)
    for key in sorted(set(before) & set(after)):
        if key == "familiarSelection" and entity_selection:
            continue
        if key.startswith("familiarSelected:") and not entity_selection:
            continue
        if key not in edited and before[key] != after[key]:
            changes.append(
                {
                    "id": "linked:" + key,
                    "domain": "weapons",
                    "rawId": key,
                    "name": english_labels.get(key, key),
                    "operation": "set",
                    "before": before[key],
                    "after": after[key],
                }
            )
    return changes


def validate_batch(root, intents):
    """Reject contradictory staged intents and impossible final ownership."""
    own = [intent for intent in intents if intent["domain"] == "weapons"]
    if not own:
        return
    current = _semantic_values(root)
    affected_weapons = set()
    familiars_changed = False
    for intent in own:
        entry = intent["id"]
        if current.get(entry) != intent["after"]:
            if (
                entry.startswith("familiar:")
                and intent["after"] is False
                and current.get("familiarSelection") == entry[len("familiar:") :]
            ):
                raise SaveEquipmentBatchValidationError(
                    "hades2.saveEditor.error.equippedFamiliarMustBeUnlocked",
                    "Save Editor equipped familiar must be unlocked.",
                    _conflicting_action_ids(entry, own),
                    category="familiar",
                )
            raise SaveEquipmentBatchValidationError(
                "hades2.saveEditor.error.equipmentChangesConflict",
                "Save Editor equipment changes conflict.",
                _conflicting_action_ids(entry, own),
            )
        if entry.startswith("weapon:"):
            affected_weapons.add(entry[len("weapon:") :])
        elif entry.startswith("aspect:"):
            affected_weapons.add(_ASPECT_PARENT[entry[len("aspect:") :]])
        elif entry.startswith("aspectSelection:"):
            affected_weapons.add(entry[len("aspectSelection:") :])
        elif entry.startswith(("familiar:", "familiarSelected:", "familiarUpgrade:")) or entry == "familiarSelection":
            familiars_changed = True

    for weapon in affected_weapons:
        aspects = _WEAPONS[weapon]
        if "weapon:" + weapon not in current:
            continue
        owned = current["weapon:" + weapon]
        for aspect in aspects:
            key = "aspect:" + aspect
            if key in current:
                if not owned and current[key] > 0:
                    related = {"weapon:" + weapon, key}
                    raise SaveEquipmentBatchValidationError(
                        "hades2.saveEditor.error.lockedWeaponHasAspects",
                        "Save Editor locked weapon has acquired aspects.",
                        _action_ids(own, related),
                    )
                if owned and aspect in _DEFAULT_ASPECTS and current[key] < 1:
                    related = {"weapon:" + weapon, key}
                    raise SaveEquipmentBatchValidationError(
                        "hades2.saveEditor.error.unlockedWeaponNeedsDefaultAspect",
                        "Save Editor unlocked weapon lacks default aspect.",
                        _action_ids(own, related),
                    )
        selected = current.get("aspectSelection:" + weapon)
        if selected and (not owned or current.get("aspect:" + selected, 0) == 0):
            related = {
                "weapon:" + weapon,
                "aspectSelection:" + weapon,
                "aspect:" + selected,
            }
            raise SaveEquipmentBatchValidationError(
                "hades2.saveEditor.error.selectedAspectNotPurchased",
                "Save Editor selected aspect is not purchased.",
                _action_ids(own, related),
            )

    if familiars_changed:
        familiar = current.get("familiarSelection")
        if familiar and _flag(_table(_state(root), "FamiliarsUnlocked"), familiar) is not True:
            related = {"familiarSelection", "familiarSelected:" + familiar, "familiar:" + familiar}
            raise SaveEquipmentBatchValidationError(
                "hades2.saveEditor.error.equippedFamiliarMustBeUnlocked",
                "Save Editor equipped familiar must be unlocked.",
                _action_ids(own, related),
                category="familiar",
            )
