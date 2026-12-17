"""Structured Hades II save-editor workspace.

The workspace owns Hades profile/target selection and the scalable semantic
query/mutation seam over one lossless Hades save document. Callers never need
to receive the complete Lua tree just to browse or search it.
"""

import json
import math
from pathlib import Path
from types import SimpleNamespace

from core.errors import PresentableError
from core.save_editor import CoreSaveWorkspace
from core.structured_save_edit import StructuredSaveEditSession, StructuredSaveEligibility

from . import (
    save_advanced,
    save_container,
    save_equipment,
    save_history,
    save_long_term,
    save_narrative,
    save_relationships,
    save_quest_rewards,
)
from .save_entities import entity_page
from .save_investigation import (
    NativeDialogueInvestigation,
    SourceHashesUnavailable,
    request_scoped_native_source,
)
from .error_presentation import Hades2ValueError, SaveBatchValidationError
from .localization import official_display_names
from .save_id_catalog import QUEST_IDS, RESOURCE_IDS
from .save_mutation_utils import owner as lua_owner
from .save_document import clone_lua_value, AmbiguousLuaKeyError, Hades2SaveDocument, HadesSaveFormatError, LuaTable
from .save_provider import editor_default_source, editor_files, profile_file_identity


class _Hades2SaveCodec:
    """Keep Hades II's version-17/18 container and luabins rules game-owned."""

    def encode(self, document: Hades2SaveDocument) -> bytes:
        if not isinstance(document, Hades2SaveDocument):
            raise TypeError("Save Editor applies only structured Hades II save documents.")
        return document.to_bytes()

    def decode(self, payload: bytes) -> Hades2SaveDocument:
        return Hades2SaveDocument.from_bytes(payload)

    def load(self, path: Path) -> Hades2SaveDocument:
        return Hades2SaveDocument.load(path)


_CODEC = _Hades2SaveCodec()
_ELIGIBILITY = StructuredSaveEligibility(
    editor_files=editor_files,
    is_source=lambda relative_path: profile_file_identity(relative_path) is not None,
    default_source=editor_default_source,
)


_MAX_EXACT_LUA_INTEGER = 9_007_199_254_740_991
_PLAYER_STAT_FIELDS = (
    {
        "id": "GameplayTime",
        "names": {
            "en": "Gameplay Time (seconds)",
            "zh-CN": "有效游戏时间（秒）",
        },
        "valueType": "number",
        "constraints": {"min": 0, "integer": False},
    },
    {
        "id": "TotalTime",
        "names": {
            "en": "Total Run Time (seconds)",
            "zh-CN": "累计运行时间（秒）",
        },
        "valueType": "number",
        "constraints": {"min": 0, "integer": False},
    },
    {
        "id": "TotalRequiredEnemyKills",
        "names": {
            "en": "Required Enemy Kills",
            "zh-CN": "关卡必要敌人击杀数",
        },
        "valueType": "integer",
        "constraints": {
            "min": 0,
            "max": _MAX_EXACT_LUA_INTEGER,
            "integer": True,
        },
    },
)


SAVE_EDITOR_DOMAINS = (
    "entities",
    "overview",
    "discover",
    "resources",
    "playerStats",
    "progression",
    "quests",
    "arcana",
    "investigate",
    "dialogue",
    "flags",
    "relationships",
    "weapons",
    "advanced",
)
SAVE_EDITOR_SCOPES = ("all", "story", "growth", "resources", "records")
SAVE_EDITOR_MUTATION_KINDS = (
    "set",
    "unset",
    "addMembership",
    "removeMembership",
    "setEnum",
    "setCounter",
)

SAVE_EDITOR_INVESTIGATION_FILTERS = (
    "all",
    "recorded",
    "notRecorded",
    "ambiguous",
    "unknown",
)
SAVE_EDITOR_DISCOVERY_FILTERS = (
    "all",
    "observed",
    "absent",
    "editable",
    "readOnly",
    "ambiguous",
    "unsupported",
    "unknown",
)
SAVE_EDITOR_STATE_FILTERS = tuple(dict.fromkeys((*SAVE_EDITOR_INVESTIGATION_FILTERS, *SAVE_EDITOR_DISCOVERY_FILTERS)))


class _SaveEditorActionValidationError(PresentableError, ValueError):
    """ValueError-compatible batch rejection with a Hades-owned presentation."""

    def __init__(self, diagnostic, presentation, arguments):
        super().__init__(
            "invalid_request", presentation, arguments=arguments, diagnostic=diagnostic, message=diagnostic
        )


def _page(offset, limit):
    if type(offset) is not int or offset < 0:
        raise Hades2ValueError(
            "hades2.saveEditor.error.invalidQuery", "Save Editor query offset must be a non-negative integer."
        )
    if type(limit) is not int or not 1 <= limit <= 200:
        raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor query limit must be 1..200.")
    return offset, limit


def _lua_path(root, path):
    current = root
    for key in path:
        if not isinstance(current, LuaTable):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery", "Save Editor path does not identify a table."
            )
        try:
            current = current[key]
        except KeyError as error:
            raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor path is missing.") from error
    return current


def _value_type(value):
    if isinstance(value, LuaTable):
        return "table"
    if type(value) is bool:
        return "boolean"
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return "number"
    if isinstance(value, str):
        return "string"
    if value is None:
        return "nil"
    return "unknown"


def _json_scalar(value):
    if isinstance(value, LuaTable):
        return None
    if type(value) is bool or value is None or isinstance(value, str):
        return value
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value
    return None


class Hades2SaveWorkspace(CoreSaveWorkspace):
    """One semantic workspace with independent, explicitly selected source/target."""

    __slots__ = (
        "_preview_document",
        "_game_path",
        "_investigation",
        "_native_evidence_unavailable",
        "_presentation_language",
        "profile",
    )

    def __init__(self, session, profile, game_path=None):
        super().__init__(
            session,
            stale_baseline_error=lambda: save_advanced.AdvancedMutationError(
                "Save Editor document baseline is stale; refresh before editing.", conflict=True
            ),
        )
        self._preview_document = None
        self._game_path = game_path
        self._investigation = None
        self._native_evidence_unavailable = False
        self._presentation_language = "en"
        self.profile = profile

    @property
    def document(self):
        if self._preview_document is not None:
            return self._preview_document
        return self.session.document

    @classmethod
    def inventory(cls, save_service, snapshot_id=None):
        files, contents = save_service.source_files_with_bytes(snapshot_id, is_source=_ELIGIBILITY.is_source)
        sources = editor_files(
            (file for file in files if (file.root_id, file.relative_path) in contents),
            source_bytes=lambda file: contents[(file.root_id, file.relative_path)],
        )
        targets = editor_files(files if snapshot_id is None else save_service.resolved_files())
        default = editor_default_source(files)
        if default not in [{"rootId": row["rootId"], "relativePath": row["relativePath"]} for row in sources]:
            default = None
        return {"sources": sources, "targets": targets, "defaultSource": default}

    @classmethod
    def open(cls, save_service, *, snapshot_id=None, source=None, target=None, game_path=None):
        default_target = source is None
        session = StructuredSaveEditSession.open_selected(
            save_service,
            _CODEC,
            _ELIGIBILITY,
            source=source,
            snapshot_id=snapshot_id,
            target=target,
            default_target=default_target,
        )
        identity = profile_file_identity(session.source["relativePath"])
        if identity is None:
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed",
                "Save Editor source is not a supported profile document.",
            )
        return cls(session, identity[0], game_path=game_path)

    def set_target(self, identity):
        self._session.set_target(identity)
        return self.summary()

    def _game_state(self):
        try:
            game_state = self.document.lua_state["GameState"]
        except KeyError as error:
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed", "Save Editor GameState is unavailable."
            ) from error
        if not isinstance(game_state, LuaTable):
            raise Hades2ValueError("hades2.saveEditor.error.operationFailed", "Save Editor GameState is malformed.")
        return game_state

    def _resources(self):
        game_state = self._game_state()
        resources = game_state.get("Resources")
        if resources is None:
            # Query/preview must not materialize a source owner. Apply creates
            # the table on its isolated candidate when an edit requests it.
            return LuaTable()
        if not isinstance(resources, LuaTable):
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed", "Save Editor resource inventory is malformed."
            )
        return resources

    def _resource_descriptor(self, identifier):
        if not isinstance(identifier, str) or identifier not in RESOURCE_IDS:
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed",
                "Save Editor resource identity is not supported by the native catalog.",
            )
        resources = self._resources()
        # Native ResourceData declares the identity; absence from the save
        # represents a zero balance, not an unknown resource.
        value = resources.get(identifier, 0)
        if not isinstance(value, (int, float)) or isinstance(value, bool) or not float(value).is_integer():
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed",
                "Save Editor resource is not an editable integer.",
            )
        return {
            "id": "resource:{}".format(identifier),
            "domain": "resources",
            "rawId": identifier,
            "path": ["GameState", "Resources", identifier],
            "before": int(value),
            "beforePresent": identifier in resources,
            "mutationKinds": ("set",),
        }

    def _resource_rows(self, language):
        identifiers = RESOURCE_IDS
        names = official_display_names(
            identifiers,
            language,
            game_path=self._game_path,
        )
        english = names if language == "en" else official_display_names(identifiers, "en", game_path=self._game_path)

        rows = []
        try:
            resources = self._resources()
        except ValueError:
            resources = None

        def typed_row(index, key):
            path = ["GameState", "Resources", key]
            item = save_advanced.row(self.document.lua_state, save_advanced.entry_id(path, index), language)
            if type(key) is str:
                item.update(name=names.get(key) or key, englishName=english.get(key) or key)
            return item

        for key in sorted(RESOURCE_IDS):
            row = {
                "id": "resource:" + key,
                "domain": "resources",
                "rawId": key,
                "path": ["GameState", "Resources", key],
                "name": names.get(key) or key,
                "englishName": english.get(key) or key,
                "value": None,
                "valueType": "integer",
                "editable": False,
                "mutationKinds": [],
                "constraints": {
                    "min": 0,
                    "max": _MAX_EXACT_LUA_INTEGER,
                    "integer": True,
                },
            }
            try:
                descriptor = self._resource_descriptor(key)
            except AmbiguousLuaKeyError:
                matches = (
                    [(index, field) for index, field, _, _ in resources.physical_entries() if field == key]
                    if isinstance(resources, LuaTable)
                    else []
                )
                if matches:
                    rows.extend(typed_row(index, field) for index, field in matches)
                    continue
                row["ownerState"] = "ambiguous"
                row["blockReasonCode"] = "ambiguousOwner"
            except ValueError:
                # A known semantic integer with another reliably encoded type
                # remains repairable through the same typed path owner.
                matches = (
                    [(index, field) for index, field, _, _ in resources.physical_entries() if field == key]
                    if isinstance(resources, LuaTable)
                    else []
                )
                if matches:
                    rows.extend(typed_row(index, field) for index, field in matches)
                    continue
                row["ownerState"] = "unsupported"
                row["blockReasonCode"] = "unsupportedOwner"
            else:
                row["value"] = descriptor["before"]
                row["beforePresent"] = descriptor["beforePresent"]
                row["editable"] = True
                row["mutationKinds"] = list(descriptor["mutationKinds"])
            rows.append(row)
        if isinstance(resources, LuaTable):
            for index, key, value, _ in resources.physical_entries():
                if type(key) is str and key in RESOURCE_IDS:
                    continue
                try:
                    save_advanced.validate_key(key)
                except ValueError as error:
                    rows.append(
                        {
                            "id": "advanced-unaddressable-resource:" + str(index),
                            "domain": "advanced",
                            "rawId": str(key),
                            "name": str(key),
                            "englishName": str(key),
                            "path": [],
                            "value": None,
                            "valueType": save_advanced.value_type(value),
                            "editable": False,
                            "mutationKinds": [],
                            "readOnlyReason": str(error),
                        }
                    )
                else:
                    rows.append(typed_row(index, key))
        return rows

    def _player_stat_descriptor(self, identifier):
        field = next(
            (field for field in _PLAYER_STAT_FIELDS if field["id"] == identifier),
            None,
        )
        if field is None:
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed",
                "Save Editor player statistic is not writable.",
            )

        game_state = self._game_state()
        try:
            value = game_state[identifier]
        except KeyError:
            value = 0

        if (
            not isinstance(value, (int, float))
            or isinstance(value, bool)
            or not math.isfinite(float(value))
            or float(value) < 0
        ):
            raise Hades2ValueError(
                "hades2.saveEditor.error.operationFailed",
                "Save Editor player statistic is malformed.",
            )

        if field["valueType"] == "integer":
            if not float(value).is_integer():
                raise Hades2ValueError(
                    "hades2.saveEditor.error.operationFailed",
                    "Save Editor player statistic must be integral.",
                )
            value = int(value)
        else:
            value = float(value)

        return {
            "id": "playerStat:{}".format(identifier),
            "domain": "playerStats",
            "rawId": identifier,
            "path": ["GameState", identifier],
            "before": value,
            "mutationKinds": ("set",),
            "valueType": field["valueType"],
            "constraints": dict(field["constraints"]),
            "names": field["names"],
        }

    def _player_stat_rows(self, language):
        rows = []
        for field in _PLAYER_STAT_FIELDS:
            row = {
                "id": "playerStat:" + field["id"],
                "domain": "playerStats",
                "rawId": field["id"],
                "path": ["GameState", field["id"]],
                "name": field["names"][language],
                "englishName": field["names"]["en"],
                "value": None,
                "valueType": field["valueType"],
                "editable": False,
                "mutationKinds": [],
                "constraints": dict(field["constraints"]),
            }
            try:
                descriptor = self._player_stat_descriptor(field["id"])
            except AmbiguousLuaKeyError:
                row["ownerState"] = "ambiguous"
                row["blockReasonCode"] = "ambiguousOwner"
            except ValueError:
                row["ownerState"] = "unsupported"
                row["blockReasonCode"] = "unsupportedOwner"
            else:
                row["value"] = descriptor["before"]
                row["editable"] = True
                row["mutationKinds"] = list(descriptor["mutationKinds"])
            rows.append(row)
        return rows

    def _overview_rows(self, language):
        state = self._game_state()
        resources = state.get("Resources")
        resource_count = 0
        if isinstance(resources, LuaTable):
            resource_count = sum(
                1
                for key, value in resources.entries()
                if isinstance(key, str)
                and key in RESOURCE_IDS
                and type(value) in (float, int)
                and math.isfinite(float(value))
                and float(value).is_integer()
            )
        line_history = state.get("TextLinesRecord")
        flags = state.get("Flags")
        measurements = (
            ("resources", "已记录资源种类", "Recorded resource types", resource_count, ["GameState", "Resources"]),
            (
                "dialogue",
                "已记录对话",
                "Recorded dialogue entries",
                sum(1 for _, value in line_history.entries() if value is True)
                if isinstance(line_history, LuaTable)
                else 0,
                ["GameState", "TextLinesRecord"],
            ),
            (
                "flags",
                "已存储标志",
                "Stored flags",
                len(flags) if isinstance(flags, LuaTable) else 0,
                ["GameState", "Flags"],
            ),
            ("pending", "待提交修改", "Staged changes", len(self._pending), []),
        )
        return [
            {
                "id": "overview:" + key,
                "domain": "overview",
                "rawId": key,
                "path": path,
                "name": zh if language == "zh-CN" else en,
                "englishName": en,
                "value": value,
                "valueType": "integer",
                "editable": False,
                "mutationKinds": [],
                "readOnlyReason": (
                    "这是根据下层记录计算的汇总；请修改对应记录。"
                    if language == "zh-CN"
                    else "This summary is calculated from underlying records; edit those records directly."
                ),
            }
            for key, zh, en, value, path in measurements
        ]

    def _advanced_page(self, path, search, offset, limit, language):
        """Filter/count Advanced entries once, then materialize only one page."""
        if save_container.namespace(path) is not None:
            rows = save_container.rows(self.document, path, language)
            needle = search.casefold().strip()
            if needle:
                rows = [
                    row
                    for row in rows
                    if any(needle in str(row.get(field) or "").casefold() for field in ("rawId", "name", "englishName"))
                ]
            return len(rows), rows[offset : offset + limit]

        path = save_advanced.decode_path(path)
        target = save_advanced.resolve_path(self.document.lua_state, path)
        if not isinstance(target, LuaTable):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery",
                "Save Editor Advanced path must identify a table.",
            )
        needle = search.casefold().strip()
        matches = []
        for physical_index, key, value, ambiguous in target.physical_entries():
            try:
                save_advanced.validate_key(key)
            except ValueError as error:
                raw_id = str(key)
                if not needle or needle in raw_id.casefold():
                    matches.append(
                        {
                            "id": "advanced-unaddressable:" + str(physical_index),
                            "domain": "advanced",
                            "rawId": raw_id,
                            "name": raw_id,
                            "englishName": raw_id,
                            "path": [],
                            "value": None,
                            "valueType": save_advanced.value_type(value),
                            "editable": False,
                            "mutationKinds": [],
                            "readOnlyReason": str(error),
                        }
                    )
            else:
                raw_id = save_advanced.display_key(key)
                if not needle or needle in raw_id.casefold():
                    matches.append((physical_index, key, value, ambiguous))

        if not path:
            for row in save_container.root_rows(self.document, language):
                if not needle or any(
                    needle in str(row.get(field) or "").casefold() for field in ("rawId", "name", "englishName")
                ):
                    matches.append(row)

        total = len(matches)
        page = []
        for item in matches[offset : offset + limit]:
            if isinstance(item, tuple):
                page.append(save_advanced.row_from_entry(self.document.lua_state, path, *item, language))
            else:
                page.append(item)
        return total, page

    def _advanced_rows(self, path, language="en"):
        if save_container.namespace(path) is not None:
            return save_container.rows(self.document, path, language)
        path = save_advanced.decode_path(path)
        target = save_advanced.resolve_path(self.document.lua_state, path)
        if not isinstance(target, LuaTable):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery",
                "Save Editor Advanced path must identify a table.",
            )
        rows = []
        for physical_index, key, value, ambiguous in target.physical_entries():
            try:
                save_advanced.validate_key(key)
            except ValueError as error:
                rows.append(
                    {
                        "id": "advanced-unaddressable:" + str(physical_index),
                        "domain": "advanced",
                        "rawId": str(key),
                        "name": str(key),
                        "englishName": str(key),
                        "path": [],
                        "value": None,
                        "valueType": save_advanced.value_type(value),
                        "editable": False,
                        "mutationKinds": [],
                        "readOnlyReason": str(error),
                    }
                )
            else:
                rows.append(
                    save_advanced.row(
                        self.document.lua_state, save_advanced.entry_id([*path, key], physical_index), language
                    )
                )
        if not path:
            rows.extend(save_container.root_rows(self.document, language))
        return rows

    @staticmethod
    def _discovery_reason(code, language):
        zh = language == "zh-CN"
        messages = {
            "editable": (
                "已记录，并且原生所有权已验证，可安全编辑。",
                "Observed with verified native ownership; supported for editing.",
            ),
            "editableAbsent": (
                "原生已知项目当前未记录；其所有权已验证，可通过受支持操作写入。",
                "Native-known state is absent; its verified owner supports the advertised edit.",
            ),
            "readOnly": (
                "当前可识别，但尚无经过验证的独立写入所有权。",
                "Recognized state is read-only because independent write ownership is not verified.",
            ),
            "knownAbsent": (
                "原生已知项目当前未记录；其完整写入生命周期尚未验证，因此保持只读。",
                "Native-known state is absent; its complete write lifecycle is not yet verified, so it remains read-only.",
            ),
            "unknownRaw": (
                "此数据的用途或影响可能未知；高级编辑按实际 Lua 类型和唯一路径写入，请检查修改。",
                "Its purpose or effects may be unknown. Advanced edits by actual Lua type and unique path; inspect the changes.",
            ),
            "ambiguousOwner": (
                "存档中存在重复或歧义所有权；仅允许只读检查。",
                "Duplicate or ambiguous save ownership is read-only.",
            ),
            "unsupportedOwner": (
                "原生身份已知，但当前存档中的所有者或值不符合受支持结构；仅允许只读检查。",
                "The native identity is known, but its saved owner or value is outside the supported structure; it remains read-only.",
            ),
            "ambiguousRaw": (
                "此原始路径存在重复键或路径歧义；仅允许只读检查。",
                "This raw path contains duplicate keys or ambiguous ownership and is read-only.",
            ),
        }
        pair = messages.get(code, messages["readOnly"])
        return pair[0] if zh else pair[1]

    def _path_state(self, path):
        current = self.document.lua_state
        for key in path:
            if not isinstance(current, LuaTable):
                return "unknown"
            try:
                current = current[key]
            except KeyError:
                return "absent"
            except AmbiguousLuaKeyError:
                return "ambiguous"
        return "observed"

    def _semantic_state(self, row):
        owner_state = row.get("ownerState")
        if owner_state in ("ambiguous", "unsupported"):
            return owner_state
        state = self._path_state(row["path"])
        if state != "absent":
            return state
        # Some semantic descriptors are owned by a linked native record rather
        # than the presentation path carried by the row. A meaningful non-
        # default value proves that the semantic owner was observed even when
        # this particular physical key is absent (for example a default weapon
        # aspect owned by its base weapon).
        value = row.get("value")
        if value is True:
            return "observed"
        if type(value) in (int, float) and not isinstance(value, bool) and value != 0:
            return "observed"
        if isinstance(value, str) and value:
            return "observed"
        return "absent"

    def _semantic_discovery_rows(self, language):
        domains = (
            "resources",
            "playerStats",
            "progression",
            "flags",
            "relationships",
            "weapons",
        )
        other_language = "en" if language == "zh-CN" else "zh-CN"
        result = []
        for domain in domains:
            if domain == "resources":
                rows = self._resource_rows(language)
                aliases = self._resource_rows(other_language)
            elif domain == "playerStats":
                rows = self._player_stat_rows(language)
                aliases = self._player_stat_rows(other_language)
            elif domain in ("flags", "progression"):
                rows = save_narrative.rows(
                    self.document.lua_state,
                    domain,
                    language,
                    game_path=self._game_path,
                )
                aliases = save_narrative.rows(
                    self.document.lua_state,
                    domain,
                    other_language,
                    game_path=self._game_path,
                )
                if domain == "progression":
                    rows.extend(
                        save_long_term.rows(
                            self.document.lua_state,
                            domain,
                            language,
                            game_path=self._game_path,
                        )
                    )
                    aliases.extend(
                        save_long_term.rows(
                            self.document.lua_state,
                            domain,
                            other_language,
                            game_path=self._game_path,
                        )
                    )
            elif domain == "relationships":
                rows = save_long_term.rows(
                    self.document.lua_state,
                    domain,
                    language,
                    game_path=self._game_path,
                )
                aliases = save_long_term.rows(
                    self.document.lua_state,
                    domain,
                    other_language,
                    game_path=self._game_path,
                )
            else:
                rows = save_equipment.rows(
                    self.document.lua_state,
                    language,
                    game_path=self._game_path,
                )
                aliases = save_equipment.rows(
                    self.document.lua_state,
                    other_language,
                    game_path=self._game_path,
                )

            alias_by_id = {row["id"]: row for row in aliases}
            for source in rows:
                row = dict(source)
                state = self._semantic_state(row)
                if state == "ambiguous":
                    row["editable"] = False
                    row["mutationKinds"] = []
                    reason_code = "ambiguousOwner"
                elif state == "unsupported":
                    row["editable"] = False
                    row["mutationKinds"] = []
                    reason_code = row.get("blockReasonCode") or "unsupportedOwner"
                elif row.get("editable"):
                    reason_code = "editable" if state == "observed" else "editableAbsent"
                else:
                    reason_code = row.get("blockReasonCode") or "readOnly"
                alias = alias_by_id.get(row["id"], {})
                row["state"] = state
                row["reasonCode"] = reason_code
                row["reason"] = (
                    row.get("blockReasonDiagnostic")
                    if reason_code
                    not in (
                        "editable",
                        "editableAbsent",
                        "readOnly",
                        "ambiguousOwner",
                        "unsupportedOwner",
                    )
                    and row.get("blockReasonDiagnostic")
                    else self._discovery_reason(reason_code, language)
                )
                row["_search"] = tuple(
                    {
                        str(value)
                        for value in (
                            row.get("rawId"),
                            row.get("name"),
                            row.get("englishName"),
                            row.get("group"),
                            alias.get("name"),
                            alias.get("englishName"),
                            alias.get("group"),
                        )
                        if value
                    }
                )
                result.append(row)
        return result

    def _known_absent_quest_rows(self, language):
        state = self._game_state()
        try:
            statuses = state.get("QuestStatus")
        except AmbiguousLuaKeyError:
            # save_narrative.rows owns the explicit ambiguous identities when
            # the QuestStatus container itself is duplicated.
            return []
        if not isinstance(statuses, LuaTable):
            return []
        observed = {key for key, _ in statuses.entries() if isinstance(key, str)}
        missing = sorted(QUEST_IDS - observed)
        if not missing:
            return []
        current = official_display_names(missing, language, game_path=self._game_path)
        english = current if language == "en" else official_display_names(missing, "en", game_path=self._game_path)
        chinese = (
            current if language == "zh-CN" else official_display_names(missing, "zh-CN", game_path=self._game_path)
        )
        zh = language == "zh-CN"
        rows = []
        for name in missing:
            localized = current.get(name) or (("任务 · " if zh else "Quest · ") + name)
            english_name = english.get(name) or ("Quest · " + name)
            row = save_narrative.entry_row(self.document.lua_state, "quest:" + name, language, self._game_path)
            row.update(
                state="absent",
                reasonCode="editableAbsent",
                _search=tuple(token for token in (name, localized, english_name, chinese.get(name)) if token),
            )
            rows.append(row)
        return rows

    def _raw_discovery_rows(self, needle, semantic_paths, language):
        if not needle:
            return []
        rows = []

        def visit(table, path, physical_path=(), ancestor_ambiguous=False):
            if not isinstance(table, LuaTable):
                return
            for physical_index, key, value, ambiguous in table.physical_entries():
                item_path = [*path, key]
                occurrence_path = (*physical_path, physical_index)
                path_ambiguous = ancestor_ambiguous or ambiguous
                kind = _value_type(value)
                key_text = str(key)
                scalar = _json_scalar(value)
                value_text = "" if scalar is None else str(scalar)
                if tuple(item_path) not in semantic_paths and (
                    needle in key_text.casefold() or needle in value_text.casefold()
                ):
                    reason_code = "ambiguousRaw" if path_ambiguous else "unknownRaw"
                    # A descendant of a duplicated container cannot be
                    # addressed by its semantic key path alone. Preserve the
                    # physical occurrence trail in its opaque identity and
                    # propagate path ambiguity so the frontend never offers an
                    # unsafe Advanced drill-down.
                    suffix = str(physical_index)
                    if ancestor_ambiguous:
                        suffix = ".".join(str(index) for index in occurrence_path)
                    row = {
                        "id": "advanced:"
                        + json.dumps(item_path, ensure_ascii=True, separators=(",", ":"))
                        + ":"
                        + suffix,
                        "domain": "advanced",
                        "rawId": key_text,
                        "path": item_path,
                        "name": key_text,
                        "englishName": key_text,
                        "value": scalar,
                        "valueType": kind,
                        "editable": False,
                        "mutationKinds": [],
                        "pathAmbiguous": path_ambiguous,
                        "state": "ambiguous" if path_ambiguous else "unknown",
                        "reasonCode": reason_code,
                        "reason": self._discovery_reason(reason_code, language),
                    }
                    if isinstance(value, LuaTable):
                        row["childCount"] = len(value)
                    if not path_ambiguous:
                        raw_row = save_advanced.row(self.document.lua_state, row["id"], language)
                        row.update(raw_row)
                        row.update(state="unknown", reasonCode=reason_code)
                    rows.append(row)
                if isinstance(value, LuaTable):
                    visit(
                        value,
                        item_path,
                        occurrence_path,
                        path_ambiguous,
                    )

        visit(self.document.lua_state, [])
        return rows

    def _discovery_rows(self, search, language, state_filter):
        semantic = self._semantic_discovery_rows(language)
        semantic.extend(self._known_absent_quest_rows(language))

        investigation = self._narrative_investigation().query(
            self.document.lua_state,
            search=search,
            offset=0,
            limit=100_000,
            language=language,
            permissions=self._dialogue_write_decisions(),
            state_filter="all",
            include_unobserved=state_filter != "all",
        )
        investigation_state = {
            "recorded": "observed",
            "notRecorded": "absent",
            "ambiguous": "ambiguous",
            "unknown": "unknown",
        }
        for source in investigation["items"]:
            row = dict(source)
            row["state"] = investigation_state.get(row.get("status"), "unknown")
            row["editable"] = bool(row.get("canStage"))
            # Investigation owns the safe stage identity. Discovery reports
            # editability but sends the user through the detailed owner flow.
            row["mutationKinds"] = []
            row["reasonCode"] = "editable" if row["editable"] else row.get("blockReasonCode") or "readOnly"
            row["_search"] = (row["rawId"], row["name"], row["englishName"])
            semantic.append(row)

        semantic_paths = {tuple(row["path"]) for row in semantic if isinstance(row.get("path"), list)}
        needle = search.casefold().strip()
        rows = []
        for row in semantic:
            if not needle and state_filter == "all":
                if row["state"] != "observed":
                    continue
            elif (
                needle
                and row.get("domain") != "investigate"
                and not any(needle in token.casefold() for token in row["_search"])
            ):
                continue
            item = dict(row)
            item.pop("_search", None)
            rows.append(item)
        rows.extend(self._raw_discovery_rows(needle, semantic_paths, language))

        if state_filter == "editable":
            rows = [row for row in rows if row.get("editable") is True]
        elif state_filter == "readOnly":
            rows = [row for row in rows if row.get("editable") is not True]
        elif state_filter != "all":
            rows = [row for row in rows if row.get("state") == state_filter]

        rank = {"observed": 0, "absent": 1, "ambiguous": 2, "unknown": 3}
        rows.sort(
            key=lambda row: (
                rank.get(row.get("state"), 4),
                not row.get("editable", False),
                str(row.get("group") or "").casefold(),
                row["name"].casefold(),
                row["rawId"].casefold(),
            )
        )
        return rows

    def _narrative_investigation(self, *, required=True):
        if self._investigation is None:
            try:
                self._investigation = NativeDialogueInvestigation(self._game_path)
            except SourceHashesUnavailable as error:
                self._native_evidence_unavailable = True
                if required:
                    raise Hades2ValueError("hades2.saveEditor.error.evidenceUnavailable", str(error)) from error
                return None
        return self._investigation

    def _dialogue_write_decisions(self):
        return save_narrative.reset_decisions(self.document.lua_state)

    def investigate(self, entry_id, language="zh-CN"):
        if save_container.is_id(entry_id) and language in ("en", "zh-CN"):
            row = save_container.row(self.document, entry_id, language)
            projection = (
                self._validated_review_state(tuple(self._pending.values()), language)
                if self._pending
                else self.document
            )
            try:
                value = save_container.effective(projection, entry_id)
                present = True
            except KeyError:
                value, present = None, False
            return {
                **row,
                "entryId": entry_id,
                "typedValue": save_advanced.typed_value(value),
                "effectivePresent": present,
                "sourcePresent": save_container.descriptor(self.document, entry_id)["beforePresent"],
            }
        if isinstance(entry_id, str) and entry_id.startswith("advanced:") and language in ("en", "zh-CN"):
            row = save_advanced.row(self.document.lua_state, entry_id, language)
            result = {**row, "entryId": entry_id}
            if row["editable"]:
                path, _ = save_advanced.parse_id(entry_id)
                projection = (
                    self._validated_review_state(tuple(self._pending.values()), language).lua_state
                    if self._pending
                    else self.document.lua_state
                )
                try:
                    effective = save_advanced.resolve_path(projection, path)
                    result["effectivePresent"] = True
                except KeyError:
                    effective = None
                    result["effectivePresent"] = False
                result["typedValue"] = save_advanced.typed_value(effective)
                result["sourcePresent"] = save_advanced.descriptor(
                    self.document.lua_state, entry_id, include_value=False
                )["beforePresent"]
            return result
        if (
            language not in ("en", "zh-CN")
            or not isinstance(entry_id, str)
            or not entry_id.startswith("investigate:")
            or len(entry_id) > 512
        ):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery",
                "Save Editor investigation identity is invalid.",
            )
        return self._narrative_investigation().detail(
            self.document.lua_state, entry_id[len("investigate:") :], language, self._dialogue_write_decisions()
        )

    def _entity_source_rows(self, language, scope, search):
        """Reuse native-owner descriptors; scopes only choose a read projection."""
        root = self.document.lua_state
        rows = []
        if scope in ("all", "resources"):
            rows.extend(self._resource_rows(language))
            rows.extend(save_quest_rewards.direct_field_rows(root, language, self._game_path))
        if scope in ("all", "records"):
            rows.extend(self._player_stat_rows(language))
            rows.extend(save_history.rows(root, language, game_path=self._game_path))
        if scope in ("all", "story"):
            rows.extend(save_narrative.rows(root, "flags", language, game_path=self._game_path))
            rows.extend(save_narrative.rows(root, "progression", language, game_path=self._game_path))
            rows.extend(save_long_term.rows(root, "relationships", language, game_path=self._game_path))
            if search.strip():
                try:
                    rows.extend(save_narrative.rows(root, "dialogue", language, game_path=self._game_path))
                except ValueError as error:
                    # A missing dialogue index has no writable dialogue fields;
                    # native-source investigation may still explain known scenes.
                    if "TextLinesRecord" not in str(error):
                        raise
            if search.strip():
                rows.extend(self._known_absent_quest_rows(language))
            investigation = self._narrative_investigation(required=False)
            if investigation is not None:
                rows.extend(
                    row
                    for row in investigation.quest_rows(root, language, include_absent=bool(search.strip()))
                    if row["domain"] != "investigate"
                )
                rows.extend(
                    save_quest_rewards.rows(
                        root, language, investigation, self._game_path, include_absent=bool(search.strip())
                    )
                )
        if scope in ("all", "growth", "records"):
            progression = save_long_term.rows(
                root, "progression", language, game_path=self._game_path, include_absent=bool(search.strip())
            )
            rows.extend(
                row
                for row in progression
                if (
                    scope == "all"
                    or (row["id"].startswith("card:") if scope == "growth" else row["id"].startswith("objective:"))
                )
            )
        if scope in ("all", "growth"):
            rows.extend(
                row
                for row in save_equipment.rows(root, language, game_path=self._game_path)
                if row["id"] != "familiarSelection"
            )
        # Uncatalogued physical fields retain their typed Advanced editor;
        # the ordinary workbench presents fields with an identified purpose.
        return [row for row in rows if not row.get("rawTyped")]

    def _entity_query(self, *, scope, search, offset, limit, language):
        if scope not in SAVE_EDITOR_SCOPES:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery",
                "Save Editor browse scope is invalid.",
            )
        rows = self._entity_source_rows(language, scope, search)
        aliases = {}
        scenes = {}
        if search.strip():
            other = "en" if language == "zh-CN" else "zh-CN"
            for alias in self._entity_source_rows(other, scope, search):
                aliases[alias["id"]] = (
                    alias.get("name"),
                    alias.get("englishName"),
                    alias.get("entityName"),
                    alias.get("group"),
                    alias.get("hostName"),
                )
            # Authored context groups the character; actual record fields
            # retain their typed physical owner, independently of source text.
            if scope in ("all", "story"):
                investigation = self._narrative_investigation(required=False)
                results = (
                    investigation.query(
                        self.document.lua_state,
                        search=search,
                        offset=0,
                        limit=100000,
                        language=language,
                        permissions=self._dialogue_write_decisions(),
                    )
                    if investigation is not None
                    else {"items": []}
                )
                if investigation is not None:
                    rows.extend(investigation.spoken_rows(self.document.lua_state, results["items"], language))
                for scene in results["items"]:
                    # The source-bound narrative index must prove the native
                    # NPC identity before its dialogue can join a person's
                    # durable mutation descriptors.
                    scenes[scene["rawId"]] = scene
                    # A recognized scene is the same editable playback record,
                    # with its text already present; it needs no detail drilldown.
                    if scene.get("content") and scene["playbackKnown"]:
                        playback = save_narrative.entry_row(
                            self.document.lua_state, "dialogue:" + scene["rawId"], language, self._game_path
                        )
                        if not any(row["id"] == playback["id"] for row in rows):
                            rows.append(playback)
                        if scene["canStage"]:
                            rows.append(
                                save_narrative.entry_row(
                                    self.document.lua_state, scene["stageID"], language, self._game_path
                                )
                            )
                for row in rows:
                    if row["domain"] != "dialogue":
                        continue
                    scene = scenes.get(row["rawId"])
                    if scene is None:
                        continue
                    self._present_dialogue_row(row, scene, language)
                    row["_search"] = (search,)
        page = entity_page(rows, search=search, offset=offset, limit=limit, aliases=aliases)
        return {
            "profile": self.profile,
            "relativePath": self.relative_path,
            "domain": "entities",
            "scope": scope,
            "nativeEvidenceUnavailable": self._native_evidence_unavailable,
            **page,
        }

    @staticmethod
    def _present_dialogue_row(row, scene, language):
        if not scene.get("content") or not scene["playbackKnown"]:
            return
        if scene.get("entityId"):
            row["entityId"], row["entityName"] = scene["entityId"], scene["entityName"]
        else:
            row["entityId"], row["entityName"] = "scene:" + row["rawId"], scene["content"][0]
        labels = {
            "dialogue": ("已播放", "Played"),
            "dialogueReset": ("重置剧情", "Reset scene"),
            "dialogueChoice": ("选择记录", "Choice record"),
        }
        label = labels[row["id"].partition(":")[0]]
        row["name"], row["englishName"] = label[0 if language == "zh-CN" else 1], label[1]
        row["hostId"], row["hostName"] = row["rawId"], scene["content"][0]
        row["content"] = scene["content"] if row["id"].startswith("dialogue:") else []

    @request_scoped_native_source
    def query(
        self,
        *,
        domain,
        search="",
        offset=0,
        limit=100,
        path=None,
        language="zh-CN",
        stateFilter="all",
        scope="all",
    ):
        if domain not in SAVE_EDITOR_DOMAINS:
            raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor domain is unknown.")
        if not isinstance(search, str) or len(search) > 256:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery", "Save Editor search must be at most 256 characters."
            )
        if language not in ("zh-CN", "en"):
            raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor language is unsupported.")
        offset, limit = _page(offset, limit)
        self._native_evidence_unavailable = False
        if domain == "entities":
            if stateFilter != "all" or path not in (None, []):
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidQuery",
                    "Save Editor entity query does not support diagnostic filters.",
                )
            return self._entity_query(scope=scope, search=search, offset=offset, limit=limit, language=language)
        if domain == "investigate":
            if stateFilter not in SAVE_EDITOR_INVESTIGATION_FILTERS:
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidQuery", "Save Editor investigation filter is invalid."
                )
        elif domain == "discover":
            if stateFilter not in SAVE_EDITOR_DISCOVERY_FILTERS:
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidQuery", "Save Editor discovery filter is invalid."
                )
        elif stateFilter != "all":
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidQuery",
                "Save Editor state filter is not supported for this domain.",
            )
        if domain == "discover":
            rows = self._discovery_rows(search, language, stateFilter)
            total = len(rows)
            return {
                "profile": self.profile,
                "relativePath": self.relative_path,
                "domain": domain,
                "offset": offset,
                "limit": limit,
                "total": total,
                "items": rows[offset : offset + limit],
            }
        if domain == "advanced":
            if path is None:
                path = []
            if not isinstance(path, (list, tuple)):
                raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor Advanced path is invalid.")
            total, items = self._advanced_page(path, search, offset, limit, language)
            return {
                "profile": self.profile,
                "relativePath": self.relative_path,
                "domain": domain,
                "offset": offset,
                "limit": limit,
                "total": total,
                "items": items,
                "nativeEvidenceUnavailable": self._native_evidence_unavailable,
            }
        if domain == "investigate":
            results = self._narrative_investigation().query(
                self.document.lua_state,
                search=search,
                offset=offset,
                limit=limit,
                language=language,
                permissions=self._dialogue_write_decisions(),
                state_filter=stateFilter,
            )
            return {
                "profile": self.profile,
                "relativePath": self.relative_path,
                "domain": domain,
                "offset": offset,
                "limit": limit,
                **results,
            }

        if domain == "overview":
            rows = self._overview_rows(language)
        elif domain == "resources":
            rows = self._resource_rows(language)
            rows.extend(save_quest_rewards.direct_field_rows(self.document.lua_state, language, self._game_path))
        elif domain == "playerStats":
            rows = self._player_stat_rows(language)
        elif domain in ("flags", "dialogue", "progression", "quests", "arcana"):
            owner_domain = "progression" if domain in ("quests", "arcana") else domain
            rows = save_narrative.rows(self.document.lua_state, owner_domain, language, game_path=self._game_path)
            if owner_domain == "progression":
                investigation = self._narrative_investigation(required=False)
                if investigation is not None:
                    rows.extend(
                        save_quest_rewards.rows(
                            self.document.lua_state,
                            language,
                            investigation,
                            self._game_path,
                            include_absent=bool(search.strip()),
                        )
                    )
                rows.extend(
                    save_long_term.rows(
                        self.document.lua_state,
                        owner_domain,
                        language,
                        game_path=self._game_path,
                        include_absent=bool(search.strip()),
                    )
                )
                if domain == "quests":
                    rows = [row for row in rows if row["id"].startswith(("quest:", "questClaim:", "objective:"))]
                elif domain == "arcana":
                    rows = [row for row in rows if row["id"].startswith("card:")]
        elif domain == "relationships":
            rows = save_long_term.rows(self.document.lua_state, domain, language, game_path=self._game_path)
        elif domain == "weapons":
            rows = save_equipment.rows(self.document.lua_state, language, game_path=self._game_path)
        else:
            rows = []

        needle = search.casefold().strip()
        if needle:
            rows = [
                row
                for row in rows
                if needle in row["rawId"].casefold()
                or needle in row["name"].casefold()
                or needle in row["englishName"].casefold()
            ]
        total = len(rows)
        return {
            "profile": self.profile,
            "relativePath": self.relative_path,
            "domain": domain,
            "offset": offset,
            "limit": limit,
            "total": total,
            "items": rows[offset : offset + limit],
            "nativeEvidenceUnavailable": self._native_evidence_unavailable,
        }

    def summary(self):
        return self.summary_envelope(
            domains=list(SAVE_EDITOR_DOMAINS),
            extra={
                "profile": self.profile,
                "relativePath": self.relative_path,
                "pendingCount": len(self._pending),
                "coverage": [
                    {
                        "id": "resources",
                        "discoverability": "supported",
                        "understanding": "supported",
                        "write": "supported",
                        "reasonCode": "verifiedDescriptors",
                    },
                    {
                        "id": "playerHistory",
                        "discoverability": "partial",
                        "understanding": "partial",
                        "write": "partial",
                        "reasonCode": "playerHistoryPartial",
                    },
                    {
                        "id": "narrative",
                        "discoverability": "supported",
                        "understanding": "partial",
                        "write": "partial",
                        "reasonCode": "narrativePartial",
                    },
                    {
                        "id": "relationships",
                        "discoverability": "supported",
                        "understanding": "partial",
                        "write": "partial",
                        "reasonCode": "relationshipsPartial",
                    },
                    {
                        "id": "progression",
                        "discoverability": "supported",
                        "understanding": "partial",
                        "write": "partial",
                        "reasonCode": "progressionPartial",
                    },
                    {
                        "id": "equipment",
                        "discoverability": "supported",
                        "understanding": "partial",
                        "write": "partial",
                        "reasonCode": "equipmentPartial",
                    },
                    {
                        "id": "unknown",
                        "discoverability": "supported",
                        "understanding": "partial",
                        "write": "supported",
                        "reasonCode": "typedAdvanced",
                    },
                ],
            },
        )

    def _descriptor(self, entry_id):
        if not isinstance(entry_id, str) or not entry_id:
            raise Hades2ValueError("hades2.saveEditor.error.invalidMutation", "Save Editor entry identity is invalid.")
        prefix, separator, identifier = entry_id.partition(":")
        if save_container.is_id(entry_id):
            return save_container.descriptor(self.document, entry_id)
        if prefix == "advanced":
            try:
                return save_advanced.descriptor(self.document.lua_state, entry_id)
            except (AmbiguousLuaKeyError, KeyError) as error:
                raise save_advanced.AdvancedMutationError(str(error)) from error
        if separator and prefix == "resource":
            return self._resource_descriptor(identifier)
        if separator and prefix == "playerStat":
            return self._player_stat_descriptor(identifier)
        if prefix == "questClaim":
            semantic = save_quest_rewards.descriptor(self.document.lua_state, entry_id, self._narrative_investigation())
            if semantic is not None:
                return semantic
        if prefix == "dialogueReset" and self._narrative_investigation().reset_source_mismatches():
            raise Hades2ValueError(
                "hades2.saveEditor.error.evidenceUnavailable",
                "Installed StoryResetData does not match the supported source.",
            )
        semantic = save_history.descriptor(self.document.lua_state, entry_id, game_path=self._game_path)
        if semantic is not None:
            return semantic
        semantic = save_narrative.descriptor(self.document.lua_state, entry_id, game_path=self._game_path)
        if semantic is not None:
            return semantic
        semantic = save_long_term.descriptor(self.document.lua_state, entry_id, game_path=self._game_path)
        if semantic is not None:
            return semantic
        semantic = save_equipment.descriptor(self.document.lua_state, entry_id, game_path=self._game_path)
        if semantic is not None:
            return semantic
        raise Hades2ValueError("hades2.saveEditor.error.invalidMutation", "Save Editor entry is not writable.")

    def _pending_action_row(self, entry_id, language):
        if language not in ("en", "zh-CN"):
            raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor language is unsupported.")
        descriptor = self._descriptor(entry_id)
        root = self.document.lua_state
        prefix = entry_id.partition(":")[0]
        if save_container.is_id(entry_id):
            return descriptor, save_container.row(self.document, entry_id, language)
        if prefix == "advanced":
            row = save_advanced.row(root, entry_id, language)
            return descriptor, row
        if prefix == "questClaim":
            rows = save_quest_rewards.rows(
                root, language, self._narrative_investigation(), self._game_path, include_absent=True
            )
        elif prefix == "history":
            rows = [save_history.entry_row(root, entry_id, language, game_path=self._game_path)]
        elif prefix == "resource":
            rows = self._resource_rows(language)
        elif prefix == "playerStat":
            rows = self._player_stat_rows(language)
        elif prefix in ("flag", "dialogue", "dialogueReset", "dialogueChoice", "quest", "questObservation", "speech"):
            rows = [save_narrative.entry_row(root, entry_id, language, self._game_path)]
            if prefix in ("dialogue", "dialogueReset", "dialogueChoice"):
                investigation = self._narrative_investigation(required=prefix == "dialogueReset")
                if investigation is not None:
                    scene = investigation.scene_row(root, rows[0]["rawId"], language, self._dialogue_write_decisions())
                    self._present_dialogue_row(rows[0], scene, language)
            elif prefix == "speech":
                scenes = self._narrative_investigation().query(
                    root,
                    search=rows[0]["rawId"],
                    offset=0,
                    limit=100000,
                    language=language,
                    permissions=self._dialogue_write_decisions(),
                )["items"]
                rows = self._narrative_investigation().spoken_rows(root, scenes, language) or rows
        elif prefix in ("interaction", "specialInteraction", "gift", "card", "objective"):
            rows = save_long_term.rows(
                root, descriptor["domain"], language, game_path=self._game_path, include_absent=True
            )
        else:
            rows = save_equipment.rows(root, language, game_path=self._game_path)
        row = next((item for item in rows if item["id"] == entry_id), None)
        if row is None:
            # Presentation lookup must never widen mutation authority. A
            # descriptor that resolved above may still lack a browse row only
            # when its owning source is temporarily unavailable; keep the
            # basket truthful with the stable descriptor identity.
            row = {
                "id": entry_id,
                "name": entry_id,
                "englishName": entry_id,
                "entityId": "entry:" + entry_id,
                "entityName": entry_id,
                "valueType": descriptor.get("valueType", "unknown"),
                "mutationKinds": list(descriptor["mutationKinds"]),
                "constraints": descriptor.get("constraints", {}),
                "choices": descriptor.get("choices", ()),
                "choiceNames": {},
            }
        return descriptor, row

    @staticmethod
    def _same_linked_effect(left, right):
        keys = ("id", "domain", "rawId", "operation", "before", "after")
        return all(left.get(key) == right.get(key) for key in keys)

    def _actionable_batch_error(self, error, intents, language):
        """Keep combined-intent failures in Hades presentation with the actions involved."""
        if not isinstance(error, SaveBatchValidationError):
            return error
        message = error.diagnostic or str(error)
        key = error.presentation
        category = error.batch_category

        intents = tuple(intents)
        action_ids = set(getattr(error, "action_ids", ()) or ())
        if action_ids:
            relevant = [intent for intent in intents if intent["id"] in action_ids]
        elif category == "equipment":
            relevant = [intent for intent in intents if intent["domain"] == "weapons"]
        elif category == "arcana":
            relevant = [intent for intent in intents if intent["id"].startswith("card:")]
        elif category == "familiar":
            relevant = [
                intent
                for intent in intents
                if intent["id"].startswith(("familiar:", "familiarSelected:", "familiarUpgrade:"))
                or intent["id"] == "familiarSelection"
            ]
        else:
            relevant = list(intents)

        labels = []
        for intent in relevant:
            try:
                _, row = self._pending_action_row(intent["id"], language)
            except (KeyError, OSError, TypeError, ValueError):
                row = {}
            label = row.get("name") or row.get("englishName") or intent.get("rawId") or intent["id"]
            entity = row.get("entityName")
            if entity and entity != label:
                label = entity + " · " + label
            if label not in labels:
                labels.append(label)

        if not labels:
            labels = ["当前暂存操作" if language == "zh-CN" else "the staged actions"]
        separator = "、" if language == "zh-CN" else ", "
        label_text = separator.join(labels[:4])
        if len(labels) > 4:
            label_text += "等" if language == "zh-CN" else ", …"
        if len(label_text) > 240:
            label_text = label_text[:237] + "…"
        return _SaveEditorActionValidationError(message, key, (label_text,))

    def _linked_change_rows(self, intents):
        intents = tuple(intents)
        rows = []
        rows.extend(save_narrative.linked_changes(self.document.lua_state, intents))
        rows.extend(save_quest_rewards.linked_changes(self.document.lua_state, intents))
        rows.extend(save_long_term.linked_changes(self.document.lua_state, intents))
        rows.extend(save_equipment.linked_changes(self.document.lua_state, intents, game_path=self._game_path))
        rows.extend(save_container.linked_changes(self.document, intents))
        unique = {}
        order = []
        for row in rows:
            identity = row["id"]
            previous = unique.get(identity)
            if previous is not None:
                if not self._same_linked_effect(previous, row):
                    raise SaveBatchValidationError(
                        "hades2.saveEditor.error.linkedChangesConflict",
                        "Save Editor linked changes conflict.",
                        "all",
                    )
                continue
            unique[identity] = row
            order.append(identity)
        return [unique[identity] for identity in order]

    def _present_linked_effect(self, effect, language):
        """Give a physical linked effect a user-facing game label.

        The effect keeps its stable physical id/rawId for diagnostics, but the
        primary Changes UI receives the same localized entity vocabulary as the
        owning Save descriptors rather than a synthesized native identifier.
        """
        result = dict(effect)
        identity = effect["id"]
        root = self.document.lua_state

        if identity == "linked:save-container:cosmetics_points":
            result["name"] = "装饰点数 · 格式字段" if language == "zh-CN" else "Cosmetics points · format field"
            return result

        if identity.startswith("linked:arcanaCache:"):
            result["name"] = save_long_term.linked_cache_label(effect["rawId"], language, game_path=self._game_path)
            return result

        if identity.startswith("linked:giftTotal:"):
            resource = identity[len("linked:giftTotal:") :]
            native = official_display_names((resource,), language, game_path=self._game_path)
            result["name"] = ("赠礼资源累计 · " if language == "zh-CN" else "Gift resource total · ") + native.get(
                resource, resource
            )
            return result

        if identity.startswith("linked:questReward:"):
            path = effect["path"]
            owner_name = path[-2] if len(path) > 2 else path[-1]
            labels = {
                "Resources": ("资源库存", "Resource balance"),
                "LifetimeResourcesGained": ("累计获得资源", "Lifetime resource gains"),
                "ResourcesGained": ("当前挑战获得资源", "CurrentRun resource gains"),
                "QuestsCompleted": ("任务完成记录", "Quest completion history"),
                "UnviewedLastResourceGained": ("最近获得资源提示", "Last gained resource indicator"),
            }
            pair = labels[owner_name]
            result["name"] = pair[0 if language == "zh-CN" else 1]
            if len(path) > 2:
                native = official_display_names((path[-1],), language, game_path=self._game_path)
                result["name"] += " · " + native.get(path[-1], path[-1])
            return result

        if identity.startswith("linked:card:"):
            parts = identity.split(":")
            if len(parts) == 4:
                name, field = parts[2], parts[3]
                rows = save_long_term.rows(
                    root, "progression", language, game_path=self._game_path, include_absent=True
                )
                row = next(
                    (item for item in rows if item["id"] == "card:{}:{}".format(name, field)),
                    None,
                )
                if row is not None:
                    result["name"] = row["name"]
                    return result

        if identity.startswith("linked:quest:"):
            name = identity[len("linked:quest:") :]
            rows = save_narrative.rows(root, "progression", language, game_path=self._game_path)
            row = next(
                (item for item in rows if item["id"] == "quest:" + name),
                None,
            )
            if row is not None:
                result["name"] = row["name"] + (" · 完成记录" if language == "zh-CN" else " · Completion history")
                return result

        if identity.startswith("linked:dialogue:"):
            owner = identity[len("linked:dialogue:") :].rpartition(":")[0] or "GameState.TextLinesChoiceRecord"
            labels = {
                "GameState.TextLinesChoiceRecord": ("剧情选择", "Scene choice"),
                "CurrentRun.TextLinesRecord": ("当前挑战 · 已播放剧情", "Current run · Played scene"),
                "CurrentRun.HubTextLinesRecord": ("当前挑战 · 营地对话", "Current run · Hub dialogue"),
                "CurrentRun.TextLinesChoiceRecord": ("当前挑战 · 剧情选择", "Current run · Scene choice"),
                "CurrentRun.CurrentRoom.TextLinesRecord": ("当前区域 · 已播放剧情", "Current room · Played scene"),
            }
            result["name"] = labels[owner][0 if language == "zh-CN" else 1]
            return result

        if identity.startswith("linked:"):
            target = identity[len("linked:") :]
            rows = save_equipment.rows(root, language, game_path=self._game_path)
            row = next((item for item in rows if item["id"] == target), None)
            if row is not None:
                result["name"] = row["name"]
                if row.get("valueType") == "enum":
                    choices = row.get("choiceNames") or {}
                    before = effect.get("before")
                    after = effect.get("after")
                    if isinstance(before, str) and before in choices:
                        result["beforeDisplay"] = choices[before]
                    if isinstance(after, str) and after in choices:
                        result["afterDisplay"] = choices[after]
        return result

    def _effects_by_action(self, intents, effects):
        intents = tuple(intents)
        grouped = {intent["id"]: [] for intent in intents}
        if not effects:
            return grouped

        solo = {}
        gift_owners = {}
        for intent in intents:
            if intent["id"].startswith("gift:"):
                # Only the combined delta is range-checked. An individual gift
                # can underflow on its own, so record the last contributor by resource.
                gift_owners["linked:giftTotal:" + intent["path"][-1]] = intent["id"]
                continue
            solo[intent["id"]] = {row["id"]: row for row in self._linked_change_rows((intent,))}

        for effect in effects:
            if effect["id"] in gift_owners:
                grouped[gift_owners[effect["id"]]].append(effect)
                continue
            # Multiple claims can add to one physical counter. Match that
            # counter by ID; a single claim cannot reproduce the combined sum.
            reward_counter = save_quest_rewards.is_counter_effect(effect)
            contributors = [
                entry_id
                for entry_id, rows in solo.items()
                if effect["id"] in rows and (reward_counter or self._same_linked_effect(effect, rows[effect["id"]]))
            ]
            # A combination-only effect has no single originating action.
            # Attribute it to the last staged action that completed the current
            # basket; every review recomputes this from authoritative intent.
            owner = contributors[-1] if contributors else intents[-1]["id"]
            grouped[owner].append(effect)
        return grouped

    def stage(self, entry_id, operation, value=None, language="en"):
        descriptor = self._descriptor(entry_id)
        if operation not in descriptor["mutationKinds"]:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor mutation is not allowed for this entry.",
            )
        if descriptor["domain"] == "advanced":
            if operation in ("addMembership", "removeMembership"):
                descriptor, operation, value = (
                    save_container.member_descriptor(self.document, descriptor, operation, value)
                    if save_container.is_id(entry_id)
                    else save_advanced.member_descriptor(self.document.lua_state, descriptor, operation, value)
                )
                entry_id = descriptor["id"]
            if operation == "unset":
                after, typed_after = None, {"luaType": "nil", "value": None}
                no_change = not descriptor["beforePresent"]
            else:
                after, typed_after = (
                    save_container.normalize_set(descriptor, value)
                    if save_container.is_id(entry_id)
                    else save_advanced.normalize_set(descriptor, value)
                )
                no_change = descriptor["beforePresent"] and save_advanced.same_typed_value(
                    descriptor["typedBefore"], typed_after, container=save_container.is_id(entry_id)
                )

            def update():
                if no_change and not self._overlaps_pending_transaction(descriptor):
                    self._pending.pop(entry_id, None)
                else:
                    self._pending[entry_id] = {
                        **{
                            key: descriptor[key]
                            for key in ("id", "domain", "rawId", "path", "before", "beforePresent", "typedBefore")
                        },
                        "operation": operation,
                        "after": after,
                        "typedAfter": typed_after,
                        "afterPresent": operation != "unset",
                    }

            return self._mutate_pending(update, lambda: self.review(language=language))
        if descriptor["domain"] == "questRewards":
            value = save_quest_rewards.validate(descriptor, operation, value)
        elif descriptor["domain"] == "history":
            value = save_history.validate(descriptor, operation, value)
        elif descriptor["domain"] == "weapons":
            save_equipment.validate(descriptor, operation, value)
        elif entry_id.startswith(("interaction:", "specialInteraction:", "gift:", "card:", "objective:")):
            save_long_term.validate(descriptor, operation, value)
        elif descriptor["domain"] in ("flags", "dialogue", "progression", "questObservation", "speechHistory"):
            save_narrative.validate(descriptor, operation, value)
        if operation == "set":
            if descriptor["domain"] == "resources":
                if type(value) is not int or isinstance(value, bool) or not 0 <= value <= _MAX_EXACT_LUA_INTEGER:
                    raise save_advanced.AdvancedMutationError(
                        "Save Editor resource balance must be a non-negative, exactly representable Lua integer."
                    )
            elif descriptor["domain"] == "playerStats":
                constraints = descriptor["constraints"]
                if descriptor["valueType"] == "integer":
                    maximum = constraints.get("max", _MAX_EXACT_LUA_INTEGER)
                    if type(value) is not int or isinstance(value, bool) or not constraints["min"] <= value <= maximum:
                        raise Hades2ValueError(
                            "hades2.saveEditor.error.invalidMutation",
                            "Save Editor player statistic must be an in-range integer.",
                        )
                else:
                    if (
                        not isinstance(value, (int, float))
                        or isinstance(value, bool)
                        or not math.isfinite(float(value))
                        or float(value) < constraints["min"]
                    ):
                        raise Hades2ValueError(
                            "hades2.saveEditor.error.invalidMutation",
                            "Save Editor player statistic must be a finite non-negative number.",
                        )
                    value = float(value)
        before = descriptor["before"]
        no_change = (
            save_narrative.is_noop(self.document.lua_state, descriptor, value)
            if descriptor["domain"] in ("flags", "dialogue", "progression", "questObservation", "speechHistory")
            and entry_id.startswith(
                ("flag:", "dialogue:", "dialogueReset:", "dialogueChoice:", "quest:", "questObservation:", "speech:")
            )
            else value == before
        )

        def update():
            if (
                no_change
                and descriptor.get("beforePresent", True)
                and not self._overlaps_pending_transaction(descriptor)
            ):
                self._pending.pop(entry_id, None)
            else:
                self._pending[entry_id] = {
                    "id": descriptor["id"],
                    "domain": descriptor["domain"],
                    "rawId": descriptor["rawId"],
                    "path": descriptor["path"],
                    "operation": operation,
                    "before": before,
                    "after": value,
                    **(
                        {"ownerEvidence": descriptor["ownerEvidence"]} if descriptor["domain"] == "questRewards" else {}
                    ),
                    **(
                        {"beforePresent": descriptor["beforePresent"]}
                        if descriptor["domain"] in ("history", "resources")
                        else {}
                    ),
                }

        return self._mutate_pending(update, lambda: self.review(language=language))

    def unstage(self, entry_id, language="en"):
        if not isinstance(entry_id, str) or entry_id not in self._pending:
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation",
                "Save Editor staged action is unavailable.",
            )

        return self._mutate_pending(lambda: self._pending.pop(entry_id), lambda: self.review(language=language))

    def _apply_and_validate_intents(self, candidate, intents, language="en"):
        # A staged batch represents a set of user intents, not a sequence of
        # mutations. Canonical ordering makes overlapping side effects and the
        # resulting constraint error independent of click/staging order.
        intents = tuple(sorted(intents, key=save_container.intent_sort_key))
        semantic = tuple(intent for intent in intents if intent["domain"] != "advanced")
        if any(intent["domain"] == "advanced" for intent in intents):
            arcana_paths = set()
            semantic_root = self._project_intent_batch_root(semantic, arcana_paths=arcana_paths)
            save_container.validate_overlaps(self.document.lua_state, intents, semantic_root, owned_paths=arcana_paths)
        for intent in intents:
            # Resolve mutation authority only from the pinned source document.
            # The candidate is a derived validation/apply projection; it never
            # becomes a new source of descriptor identity.
            descriptor = self._descriptor(intent["id"])
            if intent["operation"] not in descriptor["mutationKinds"]:
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor mutation is no longer allowed.",
                )
            if intent.get("ownerEvidence") != descriptor.get("ownerEvidence"):
                raise save_advanced.AdvancedMutationError(
                    "Save Editor staged reward source has changed; remove and stage the claim again.", conflict=True
                )
            if (
                (intent.get("typedBefore") != descriptor.get("typedBefore"))
                if intent["domain"] == "advanced"
                else (
                    intent["before"] != descriptor["before"]
                    or (
                        intent["domain"] in ("history", "resources")
                        and intent["beforePresent"] != descriptor["beforePresent"]
                    )
                )
            ):
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor staged owner is ambiguous or has changed.",
                )
        self._apply_intent_batch(candidate, intents)
        save_quest_rewards.validate_batch(self.document.lua_state, intents, self._project_intent_batch_root)
        save_relationships.validate_transaction_owners(
            self.document.lua_state, intents, self._project_intent_batch_root
        )
        try:
            save_container.finalize_batch(candidate, intents)
            if semantic:
                save_long_term.finalize_batch(candidate.lua_state, semantic, source=self.document.lua_state)
                save_narrative.validate_batch(candidate.lua_state, semantic)
                save_long_term.validate_batch(candidate.lua_state, semantic)
                save_equipment.validate_batch(candidate.lua_state, semantic)
        except ValueError as error:
            presented = self._actionable_batch_error(error, intents, language)
            if presented is error:
                raise
            raise presented from error
        return candidate

    def _overlaps_pending_transaction(self, descriptor):
        return save_quest_rewards.overlaps_pending_claim(
            self._pending.values(), descriptor
        ) or save_relationships.overlaps_pending_gift(self._pending.values(), descriptor)

    def _validated_review_state(self, intents, language="en"):
        intents = tuple(intents)
        raw = any(intent["domain"] == "advanced" for intent in intents)
        candidate = (
            Hades2SaveDocument.from_bytes(self.document.to_bytes())
            if raw
            else SimpleNamespace(lua_state=clone_lua_value(self.document.lua_state))
        )
        result = self._apply_and_validate_intents(candidate, intents, language)
        if raw:
            try:
                candidate.to_bytes()
            except HadesSaveFormatError as error:
                raise save_advanced.AdvancedMutationError(str(error)) from error
        return result

    def review(self, language="en"):
        if language not in ("en", "zh-CN"):
            raise Hades2ValueError("hades2.saveEditor.error.invalidQuery", "Save Editor language is unsupported.")
        self._presentation_language = language
        intents = tuple(self._pending.values())
        direct = []
        action_rows = {}
        action_descriptors = {}
        for intent in intents:
            # A staged identity must still resolve uniquely on the pinned source.
            # Reject a stale or ambiguous preview before linked effects are shown.
            descriptor, row = self._pending_action_row(intent["id"], language)
            if intent["operation"] not in descriptor["mutationKinds"] or (
                intent.get("typedBefore") != descriptor.get("typedBefore")
                if intent["domain"] == "advanced"
                else (
                    intent["before"] != descriptor["before"]
                    or (
                        intent["domain"] in ("history", "resources")
                        and intent["beforePresent"] != descriptor["beforePresent"]
                    )
                )
            ):
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor staged owner is ambiguous or has changed.",
                )
            direct.append({key: intent[key] for key in ("id", "domain", "rawId", "operation", "before", "after")})
            action_rows[intent["id"]] = row
            action_descriptors[intent["id"]] = descriptor

        # Review and Apply share one combined-intent validation seam. A newly
        # staged action that would make the batch impossible is rejected before
        # it can become authoritative pending state.
        if intents:
            self._validated_review_state(intents, language)

        try:
            effects = self._linked_change_rows(intents) if intents else []
        except ValueError as error:
            presented = self._actionable_batch_error(error, intents, language)
            if presented is error:
                raise
            raise presented from error
        effects_by_action = self._effects_by_action(intents, effects)

        actions = []
        for intent in intents:
            row = action_rows[intent["id"]]
            descriptor = action_descriptors[intent["id"]]
            actions.append(
                {
                    "id": intent["id"],
                    "entryId": intent["id"],
                    "entityId": row.get("entityId") or "entry:" + intent["id"],
                    "entityName": row.get("entityName") or row.get("name") or intent["rawId"],
                    "domain": intent["domain"],
                    "rawId": intent["rawId"],
                    "name": row.get("name") or intent["rawId"],
                    "englishName": row.get("englishName") or row.get("name") or intent["rawId"],
                    "operation": intent["operation"],
                    "before": intent["before"],
                    "after": intent["after"],
                    "valueType": row.get("valueType", "unknown"),
                    "mutationKinds": list(row.get("mutationKinds") or descriptor.get("mutationKinds", ())),
                    "constraints": dict(row.get("constraints") or {}),
                    "choices": list(row.get("choices") or ()),
                    "choiceNames": dict(row.get("choiceNames") or {}),
                    "choiceDescriptions": dict(row.get("choiceDescriptions") or {}),
                    "content": row.get("content", []),
                    "hostName": row.get("hostName"),
                    **(
                        {"beforePresent": intent["beforePresent"], "afterPresent": True}
                        if intent["domain"] in ("history", "resources")
                        else {}
                    ),
                    "effects": [
                        self._present_linked_effect(effect, language)
                        for effect in effects_by_action.get(intent["id"], [])
                    ],
                    **(
                        {
                            "typedBefore": intent["typedBefore"],
                            "typedAfter": intent["typedAfter"],
                            "typedValue": intent["typedAfter"],
                            "beforePresent": intent["beforePresent"],
                            "afterPresent": intent["afterPresent"],
                            "warning": save_advanced.warning(language),
                            "valueType": (
                                "binary"
                                if (
                                    intent["typedBefore"] if intent["operation"] == "unset" else intent["typedAfter"]
                                ).get("encoding")
                                == "base64"
                                else (
                                    intent["typedBefore"] if intent["operation"] == "unset" else intent["typedAfter"]
                                )["luaType"]
                            ),
                        }
                        if intent["domain"] == "advanced"
                        else {}
                    ),
                }
            )

        changes = direct + effects
        return {
            # Legacy physical-diff projection remains available to existing
            # diagnostics/tests; primary UI uses the action/effect counts.
            "count": len(changes),
            "changes": changes,
            "actionCount": len(actions),
            "effectCount": len(effects),
            "physicalChangeCount": len(changes),
            "actions": actions,
        }

    def cancel(self, language="en"):
        self.clear_pending()
        return self.review(language=language)

    def _project_intent_batch_root(self, intents, *, arcana_paths=None):
        # Batch planners may include header, extra-payload or whole-root edits.
        # Project a complete document and return its resulting root: an in-place
        # Lua-only callback loses both container state and root replacements.
        intents = tuple(intents)
        candidate = Hades2SaveDocument.from_bytes(self.document.to_bytes())
        self._apply_intent_batch(candidate, intents, arcana_paths=arcana_paths)
        save_long_term.finalize_batch(
            candidate.lua_state, intents, source=self.document.lua_state, arcana_paths=arcana_paths
        )
        save_container.finalize_batch(candidate, intents)
        return candidate.lua_state

    def _apply_intent_batch(self, document, intents, *, arcana_paths=None):
        for intent in intents:
            if not intent["id"].startswith(("gift:", "questClaim:")):
                self._apply_intent(document, intent, arcana_paths=arcana_paths)
        save_relationships.apply_batch(document.lua_state, intents)
        save_quest_rewards.apply_batch(document.lua_state, intents)

    @staticmethod
    def _apply_intent(document, intent, *, arcana_paths=None):
        if intent["domain"] == "questRewards":
            save_quest_rewards.apply_batch(document.lua_state, (intent,))
            return
        if save_container.is_id(intent["id"]):
            save_container.apply_intent(document, intent)
            return
        if intent["domain"] == "advanced":
            save_advanced.apply_intent(document.lua_state, intent)
            return
        if intent["domain"] == "history":
            save_history.apply_intent(document.lua_state, intent)
            return
        if intent["domain"] == "weapons":
            save_equipment.apply_intent(document.lua_state, intent)
            return
        if intent["id"].startswith(("interaction:", "specialInteraction:", "gift:", "card:", "objective:")):
            save_long_term.apply_intent(document.lua_state, intent, arcana_paths=arcana_paths)
            return
        if intent["domain"] in ("flags", "dialogue", "progression", "questObservation", "speechHistory"):
            save_narrative.apply_intent(document.lua_state, intent)
            return
        path = intent["path"]
        owner = (
            lua_owner(document.lua_state, path[:-1], create=True)
            if intent["domain"] == "resources"
            else _lua_path(document.lua_state, path[:-1])
        )
        if not isinstance(owner, LuaTable):
            raise Hades2ValueError(
                "hades2.saveEditor.error.invalidMutation", "Save Editor mutation owner is not a table."
            )
        key = path[-1]
        operation = intent["operation"]
        if operation in ("set", "setEnum", "setCounter"):
            owner[key] = intent["after"]
            return
        if operation == "unset":
            del owner[key]
            return
        if operation in ("addMembership", "removeMembership"):
            try:
                collection = owner[key]
            except KeyError as error:
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor membership target is missing.",
                ) from error
            if not isinstance(collection, LuaTable):
                raise Hades2ValueError(
                    "hades2.saveEditor.error.invalidMutation",
                    "Save Editor membership target is not a table.",
                )
            member = intent["after"]
            if operation == "addMembership":
                collection[member] = True
            else:
                try:
                    del collection[member]
                except KeyError:
                    pass
            return
        raise Hades2ValueError(
            "hades2.saveEditor.error.invalidMutation", "Save Editor mutation operation is unsupported."
        )

    @staticmethod
    def _draft_path(path):
        if save_container.namespace(path) is not None:
            return path
        return [{"saveContainer": "main"}, *path]

    def _continuous_draft_candidates(self, entry_ids):
        candidates = {}
        for entry_id in entry_ids:
            try:
                descriptor = self._descriptor(entry_id)
            except (ValueError, KeyError):
                continue
            path = self._draft_path(descriptor["path"])
            continuous = True
            for intent in self._pending.values():
                changed = self._draft_path(intent["path"])
                table_change = any(
                    intent.get(key, {}).get("luaType") == "table" for key in ("typedBefore", "typedAfter")
                )
                structural = intent["operation"] not in ("set", "setEnum") or table_change
                if structural and path[: len(changed)] == changed:
                    continuous = False
                    break
                # Container vectors compact after removal; their numeric keys
                # cannot prove that an old slot still names the same element.
                vector = (
                    [{"saveContainer": "payload"}]
                    if changed[:1] == [{"saveContainer": "payload"}]
                    else [{"saveContainer": "header"}, "notable_lua_data"]
                )
                if (
                    intent["operation"] == "unset"
                    and len(changed) == len(vector) + 1
                    and changed[: len(vector)] == vector
                    and path[: len(vector)] == vector
                    and (len(path) == len(vector) or path[len(vector)] >= changed[len(vector)])
                ):
                    continuous = False
                    break
            if continuous:
                candidates[entry_id] = descriptor
        return candidates

    def apply(self, draft_entry_ids=(), *, allow_running=True):
        if not self._pending:
            raise Hades2ValueError("hades2.saveEditor.error.invalidMutation", "Save Editor has no changes to apply.")

        draft_candidates = self._continuous_draft_candidates(draft_entry_ids)
        source_document = self._session.document
        candidate = Hades2SaveDocument.from_bytes(source_document.to_bytes())
        self._apply_and_validate_intents(candidate, self._pending.values())
        self._preview_document = candidate
        try:
            continuous = []
            for entry_id, before in draft_candidates.items():
                try:
                    after = self._descriptor(entry_id)
                except (ValueError, KeyError):
                    continue
                if before["domain"] == after["domain"] and before["path"] == after["path"]:
                    continuous.append(entry_id)
        finally:
            self._preview_document = None
        change_count = len(self._pending)
        return self.commit_candidate(
            candidate,
            allow_running=allow_running,
            extra={"continuousDraftEntryIds": continuous, "changeCount": change_count},
        )
