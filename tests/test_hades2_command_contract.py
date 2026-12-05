MGT_TEST_OWNER = "hades2"

import copy
import sys
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.errors import PresentableError
from games.hades2 import operation_budgets as budgets
import games.hades2.command_contract as command_contract_module
from games.hades2.command_contract import Hades2CommandContract, command_metadata


class TransportProbe:
    def __init__(self):
        self.live = False

    def alive(self):
        return self.live


class ProbeAdapter:
    def __init__(self):
        self.calls = []
        self.runtime = TransportProbe()
        self.context = SimpleNamespace(
            steam_launch_url="steam://run/2300",
            data_dir=Path("/tmp/synthetic-trainer-data/hades2"),
        )

    def _record(self, name, *args):
        self.calls.append((name, *copy.deepcopy(args)))
        return {"route": name, "args": copy.deepcopy(args)}

    def scan(self):
        return self._record("scan")

    def connect(self, probe_runtime=True, recover_lost_attach=False):
        return self._record("connect", probe_runtime, recover_lost_attach)

    def catalog(self, generation):
        return self._record("catalog", generation)

    def disconnect(self):
        return self._record("disconnect")

    def runtime_reset(self):
        return self._record("runtime_reset")

    def reset_desired(self):
        return self._record("reset_desired")

    def execute(self, command, params):
        return self._record("execute", command, dict(params))

    def set_desired(self, feature, value):
        return self._record("set_desired", feature, value)

    def set_boon_rarity_desired(self, config):
        return self._record("set_boon_rarity_desired", dict(config))

    def set_gathering_desired(self, family, probability):
        return self._record("set_gathering_desired", family, probability)

    def set_chaos_gate_desired(self, probability):
        return self._record("set_chaos_gate_desired", probability)

    def list_profiles(self):
        self.calls.append(("list_profiles",))
        return [{"name": "A"}]

    def save_profile(self, name, shortcuts):
        return self._record("save_profile", name, shortcuts)

    def load_profile(self, name):
        return self._record("load_profile", name)

    def delete_profile(self, name):
        return self._record("delete_profile", name)


probe = ProbeAdapter()
contract = Hades2CommandContract(probe)


def last_execute():
    kind, command, params = probe.calls[-1]
    assert kind == "execute"
    return command, params


def dispatch_runtime(command, params, request_id="request"):
    probe.calls.clear()
    result = contract.dispatch(command, params, request_id)
    routed, validated = last_execute()
    assert routed == command
    return result, validated


def expect_error(command, params, message, presentation=None):
    probe.calls.clear()
    try:
        contract.dispatch(command, params, "invalid-request")
    except Exception as error:
        diagnostic = getattr(error, "diagnostic", None)
        if presentation is not None:
            assert getattr(error, "presentation", None) == presentation
        assert (diagnostic or str(error)) == message, (
            command,
            diagnostic,
            str(error),
        )
    else:
        raise AssertionError(f"invalid command accepted: {command} {params!r}")
    assert probe.calls == []


# The build-facing metadata is one complete authoritative Host command list and
# one Host watchdog policy. Swift generation consumes this directly.
_, mature_params = dispatch_runtime("mature_garden", {"scopeToken": "observed-garden"}, "mature-request")
assert mature_params == {"scopeToken": "observed-garden", "requestId": "mature-request"}
for invalid_token in (None, "", "x" * 129):
    expect_error("mature_garden", {"scopeToken": invalid_token}, "hades2.garden.unavailable")
metadata = command_metadata()
names = [row["name"] for row in metadata]
assert names == [
    "scan", "status", "observe_status", "catalog", "reload_preferences", "connect", "disconnect", "launch",
    "disable_all", "runtime_reset", "reset_desired", "set_desired",
    "set_vital", "set_counter", "lock_vital", "lock_biome_time",
    "set_resource", "lock_resource", "set_rerolls", "lock_rerolls",
    "set_gathering_desired", "set_chaos_gate_desired",
    "generate_gathering", "generate_chaos_gate", "generate_chamber_facility", "mature_garden", "set_stat", "set_element", "lock_element",
    "set_boon_rarity_desired", "apply_world_occurrence", "cancel_world_occurrence",
    "apply_world_exit", "cancel_world_exit", "spawn_reward", "acquire_chaos_pair", "open_sell_traits",
    "set_trait_level", "set_trait_rarity", "set_trait_remaining_uses",
    "expire_trait", "remove_trait", "advance_trait_lifecycle",
    "open_special_choice", "save_editor_inventory", "save_editor_open", "save_editor_target", "save_editor_query",
    "save_editor_detail", "save_editor_stage", "save_editor_unstage", "save_editor_review", "save_editor_cancel",
    "save_editor_apply", "save_editor_close", "list_profiles", "manage_newer_profile", "save_profile", "load_profile",
    "delete_profile", "diagnostics", "prepare", "restore",
]
timeouts = {row["name"]: row["timeoutSeconds"] for row in metadata}
assert {name: value for name, value in timeouts.items() if value != budgets.DEFAULT_COMMAND_TIMEOUT_SECONDS} == {
    "scan": budgets.POST_PREPARATION_SCAN_BUDGET_SECONDS + 5.0,
    "status": budgets.STATUS_COMMAND_BUDGET_SECONDS + 3.0,
    "observe_status": 2 * budgets.PROCESS_QUERY_TIMEOUT_SECONDS + 3.0,
    "catalog": budgets.CATALOG_OPERATION_BUDGET_SECONDS + 4.0,
    "connect": float(budgets.CONNECT_OPERATION_BUDGET_SECONDS + budgets.CONNECT_ATTACH_HEADROOM_SECONDS),
    "disconnect": float(budgets.DISCONNECT_OPERATION_BUDGET_SECONDS + 4.0),
    "launch": float(budgets.LAUNCH_OPERATION_BUDGET_SECONDS + 5.0),
    "disable_all": float(budgets.DISABLE_ALL_OPERATION_BUDGET_SECONDS + 8.0),
    "save_editor_inventory": float(budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS + 5.0),
    "save_editor_open": float(budgets.SAVE_EDITOR_OPEN_BUDGET_SECONDS + 5.0),
    "save_editor_query": float(budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS + 5.0),
    "save_editor_detail": float(budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS + 5.0),
    "save_editor_apply": float(budgets.SAVE_EDITOR_OPERATION_BUDGET_SECONDS + 5.0),
    "load_profile": float(budgets.LOAD_PROFILE_OPERATION_BUDGET_SECONDS + 6.0),
    "diagnostics": float(budgets.DIAGNOSTICS_OPERATION_BUDGET_SECONDS + 5.0),
    "prepare": float(budgets.PREPARATION_OPERATION_BUDGET_SECONDS + 45.0),
    "restore": float(budgets.RESTORE_OPERATION_BUDGET_SECONDS + 25.0),
}


# Direct routing is contract-owned.
probe.calls.clear()
assert contract.dispatch("scan", {}, "scan-request")["route"] == "scan"
assert probe.calls == [("scan",)]
probe.calls.clear()
assert contract.dispatch("catalog", {"generation": "catalog-generation"}, "catalog-request")["route"] == "catalog"
assert probe.calls == [("catalog", "catalog-generation")]
assert contract.reply_kind("catalog") == "catalog"
probe.calls.clear()
contract.dispatch("connect", {}, "connect-default")
assert probe.calls == [("connect", True, False)]
probe.calls.clear()
contract.dispatch("connect", {"probeRuntime": False}, "connect-false")
assert probe.calls == [("connect", False, False)]
probe.calls.clear()
contract.dispatch("connect", {"recoverLostAttach": True}, "connect-manual")
assert probe.calls == [("connect", True, True)]
expect_error("connect", {"recoverLostAttach": 1}, "recoverLostAttach 必须为布尔值。")
probe.calls.clear()
contract.dispatch("disconnect", {"ignored": "kept-compatible"}, "disconnect")
assert probe.calls == [("disconnect",)]
probe.calls.clear()
contract.dispatch("runtime_reset", {}, "runtime-reset")
assert probe.calls == [("runtime_reset",)]
probe.calls.clear()
contract.dispatch("reset_desired", {}, "reset-desired")
assert probe.calls == [("reset_desired",)]


# Validation and normalization are observable through the same dispatch seam.
_, params = dispatch_runtime(
    "set_vital", {"vital": "health", "field": "current", "value": 120}
)
assert params == {"vital": "health", "field": "current", "value": 120}
expect_error(
    "set_vital",
    {"vital": "armor", "field": "max", "value": 10},
    "护甲仅提供当前值，不存在可编辑上限。",
)
expect_error(
    "set_vital",
    {"vital": "health", "field": "current", "value": 0},
    "生命值必须至少为 1。",
)

_, params = dispatch_runtime("set_counter", {"counter": "biomeTime", "value": 300})
assert params == {"counter": "biomeTime", "value": 300}
expect_error("set_counter", {"counter": "biomeTime", "value": 0.5}, "区域限时必须使用整数秒。")
expect_error("set_counter", {"counter": "biomeTime", "value": -1}, "区域限时必须为 0–999999 秒。")
expect_error("lock_biome_time", {"locked": 1}, "区域限时锁定状态必须为布尔值。")

_, params = dispatch_runtime("set_counter", {"counter": "spellCharge", "value": 3})
assert params == {"counter": "spellCharge", "value": 3}
expect_error(
    "set_counter",
    {"counter": "unknown", "value": 3},
    "未知局内计数器。",
)

_, params = dispatch_runtime("lock_vital", {"vital": "mana", "locked": True})
assert params == {"vital": "mana", "locked": True}
expect_error(
    "lock_vital",
    {"vital": "mana", "locked": 1},
    "锁定值必须为布尔值。",
)

_, params = dispatch_runtime(
    "set_stat", {"stat": "enemyHealth", "locked": True, "value": 175}
)
assert params == {"stat": "enemyHealth", "locked": True, "value": 175}
_, params = dispatch_runtime("set_stat", {"stat": "enemyHealth", "value": 150})
assert params == {"stat": "enemyHealth", "value": 150}
_, params = dispatch_runtime("set_stat", {"stat": "enemyHealth", "locked": True})
assert params == {"stat": "enemyHealth", "locked": True}
_, params = dispatch_runtime("set_stat", {"stat": "enemyHealth", "locked": False, "preserveValue": True})
assert params == {"stat": "enemyHealth", "locked": False, "preserveValue": True}
expect_error(
    "set_stat",
    {"stat": "enemyHealth", "locked": False, "value": 50},
    "解锁属性时不应携带属性值。",
)
expect_error(
    "set_stat",
    {"stat": "enemyHealth", "locked": True, "value": 9},
    "敌人生命倍率必须为 10–1000%。",
)

_, params = dispatch_runtime("set_element", {"element": "Fire", "amount": 4})
assert params == {"element": "Fire", "amount": 4}
expect_error("set_element", {"element": "Void", "amount": 4}, "未知元素。")
expect_error(
    "set_element",
    {"element": "Fire", "amount": 1000000},
    "元素数量必须为 0–999999 的整数。",
)

_, params = dispatch_runtime("set_resource", {"resource": "Money", "amount": 10}, "resource-id")
assert params == {"resource": "Money", "amount": 10, "requestId": "resource-id"}
_, params = dispatch_runtime("lock_resource", {"resource": "Money", "locked": False}, "lock-resource-id")
assert params == {"resource": "Money", "locked": False, "requestId": "lock-resource-id"}
_, params = dispatch_runtime("set_rerolls", {"amount": 7}, "rerolls-id")
assert params == {"amount": 7, "requestId": "rerolls-id"}
_, params = dispatch_runtime("lock_rerolls", {"locked": True}, "lock-rerolls-id")
assert params == {"locked": True, "requestId": "lock-rerolls-id"}

_, params = dispatch_runtime(
    "spawn_reward", {"reward": "EmptyMaxHealthDrop"}, "spawn-id"
)
assert params == {"reward": "EmptyMaxHealthDrop", "requestId": "spawn-id"}
_, params = dispatch_runtime(
    "acquire_chaos_pair",
    {"blessing": "ChaosHealthBlessing", "curse": "ChaosDamageCurse"},
    "chaos-id",
)
assert params == {
    "blessing": "ChaosHealthBlessing",
    "curse": "ChaosDamageCurse",
    "requestId": "chaos-id",
}
_, params = dispatch_runtime(
    "acquire_chaos_pair",
    {"blessing": "ChaosHealthBlessing", "curse": "ChaosDamageCurse", "encounters": 5},
    "chaos-id-encounters",
)
assert params == {
    "blessing": "ChaosHealthBlessing",
    "curse": "ChaosDamageCurse",
    "encounters": 5,
    "requestId": "chaos-id-encounters",
}
expect_error(
    "acquire_chaos_pair",
    {"blessing": "ChaosHealthBlessing", "curse": "ChaosDamageCurse", "encounters": 0},
    "遭遇战次数必须是 1–100 的整数。",
)
expect_error(
    "acquire_chaos_pair",
    {"blessing": "ChaosHealthBlessing"},
    "请选择掉落物或祝福。",
)

# Exact acquisition carries the caller's rarity and level unchanged; the
# resident decides which values the selected target accepts.
_, params = dispatch_runtime(
    "spawn_reward",
    {"reward": "exact:ZeusUpgrade:ZeusWeaponBoon", "rarity": "Epic", "level": 3},
    "exact-id",
)
assert params == {
    "reward": "exact:ZeusUpgrade:ZeusWeaponBoon",
    "rarity": "Epic",
    "level": 3,
    "requestId": "exact-id",
}
_, params = dispatch_runtime(
    "acquire_chaos_pair",
    {"blessing": "ChaosHealthBlessing", "curse": "ChaosDamageCurse", "rarity": "Rare", "level": 999999},
    "chaos-level-id",
)
assert params == {
    "blessing": "ChaosHealthBlessing",
    "curse": "ChaosDamageCurse",
    "rarity": "Rare",
    "level": 999999,
    "requestId": "chaos-level-id",
}
pair = {"blessing": "ChaosHealthBlessing", "curse": "ChaosDamageCurse"}
for command, base in (("spawn_reward", {"reward": "exact:ZeusUpgrade:ZeusWeaponBoon"}), ("acquire_chaos_pair", pair)):
    for rarity in ("", None, 3, ["Epic"]):
        expect_error(command, dict(base, rarity=rarity), "获取稀有度无效。")
    for level in (0, -1, 1000000, 2.0, True, "2", None):
        expect_error(command, dict(base, rarity="Epic", level=level), "获取等级无效。")

_, params = dispatch_runtime("open_sell_traits", {}, "sell-id")
assert params == {"requestId": "sell-id"}
_, params = dispatch_runtime("open_special_choice", {"source": "Zeus"}, "choice-id")
assert params == {"source": "Zeus", "requestId": "choice-id"}
expect_error("open_special_choice", {}, "请选择支持原生奖励选择界面的角色。")

_, params = dispatch_runtime(
    "generate_gathering",
    {"family": "mining", "scopeToken": "observed-room"},
    "gather-id",
)
assert params == {
    "family": "mining",
    "scopeToken": "observed-room",
    "requestId": "gather-id",
}
expect_error(
    "generate_gathering",
    {"family": "mining", "scopeToken": ""},
    "请刷新当前房间后再生成采集点。",
)


_, params = dispatch_runtime(
    "generate_chaos_gate", {"scopeToken": "observed-chaos-room"}, "direct-chaos-id",
)
assert params == {"scopeToken": "observed-chaos-room", "requestId": "direct-chaos-id"}
for invalid_token in (None, "", "x" * 129):
    expect_error(
        "generate_chaos_gate", {"scopeToken": invalid_token},
        "请刷新当前房间后再生成混沌之门。",
    )


_, params = dispatch_runtime(
    "generate_chamber_facility", {"facility": "well", "scopeToken": "facility-room-token"}, "facility-request",
)
assert params == {"facility": "well", "scopeToken": "facility-room-token", "requestId": "facility-request"}
for invalid in (
    {"facility": "", "scopeToken": "token"},
    {"facility": "well", "scopeToken": ""},
    {"facility": "well", "scopeToken": "x" * 129},
    {"facility": 4, "scopeToken": "token"},
    {"facility": "invalid-id", "scopeToken": "token"},
):
    expect_error("generate_chamber_facility", invalid, "请刷新当前房间后再生成房间设施。")


trait_target = {
    "generationId": "generation-55",
    "runId": "run-1",
    "instanceId": "trait-42",
    "trait": "ZeusWeaponBoon",
    "family": "olympianHermes",
    "expectedLevel": 1,
    "expectedRarity": "Rare",
    "expectedSameNameCount": 1,
}
_, params = dispatch_runtime(
    "set_trait_level",
    dict(trait_target, targetLevel=4),
    "trait-level-id",
)
assert params == dict(trait_target, targetLevel=4, requestId="trait-level-id")
_, params = dispatch_runtime(
    "set_trait_rarity",
    dict(trait_target, rarity="Epic"),
    "trait-rarity-id",
)
assert params == dict(trait_target, rarity="Epic", requestId="trait-rarity-id")
_, params = dispatch_runtime("remove_trait", trait_target, "trait-remove-id")
assert params == dict(trait_target, requestId="trait-remove-id")
_, params = dispatch_runtime(
    "advance_trait_lifecycle", trait_target, "trait-advance-id"
)
assert params == dict(trait_target, requestId="trait-advance-id")

temporary_target = dict(trait_target, family="temporary", expectedRemainingUses=5)
_, params = dispatch_runtime(
    "set_trait_remaining_uses",
    dict(temporary_target, targetRemainingUses=8),
    "trait-uses-id",
)
assert params == dict(
    temporary_target,
    targetRemainingUses=8,
    requestId="trait-uses-id",
)
_, params = dispatch_runtime("expire_trait", temporary_target, "trait-expire-id")
assert params == dict(temporary_target, requestId="trait-expire-id")
expect_error(
    "set_trait_remaining_uses",
    dict(temporary_target, targetRemainingUses=0),
    "剩余次数必须为 1–999999 的整数。",
)
expect_error(
    "set_trait_level",
    dict({key: value for key, value in trait_target.items() if key != "instanceId"}, targetLevel=4),
    "请选择当前局祝福。",
)
expect_error(
    "set_trait_level",
    dict(trait_target, targetLevel=1),
    "目标等级必须高于当前等级。",
)
expect_error(
    "set_trait_rarity",
    dict(trait_target, rarity="Mythic"),
    "最低稀有度无效。",
)


# Desired commands retain their direct Adapter semantics and normalization.
probe.calls.clear()
contract.dispatch(
    "set_desired",
    {"feature": "gameSpeed", "value": 2},
    "desired-id",
)
assert probe.calls == [("set_desired", "gameSpeed", 2.0)]
expect_error(
    "set_desired",
    {"feature": "resourceMultiplier", "value": 0},
    "倍率范围为 1–100。",
)

probe.calls.clear()
contract.dispatch(
    "set_boon_rarity_desired",
    {
        "target": "Epic",
        "forceLegendary": True,
        "forceDuo": False,
    },
    "rarity-id",
)
assert probe.calls == [(
    "set_boon_rarity_desired",
    {
        "target": "Epic",
        "forceLegendary": True,
        "forceDuo": False,
    },
)]
expect_error(
    "set_boon_rarity_desired",
    {
        "target": "Mythic",
        "forceLegendary": False,
        "forceDuo": False,
    },
    "最低稀有度无效。",
)
expect_error(
    "set_boon_rarity_desired",
    {
        "target": "Epic",
        "multiplier": 100,
        "forceLegendary": False,
        "forceDuo": False,
    },
    "稀有度倍率参数已弃用。",
)

probe.calls.clear()
contract.dispatch(
    "set_gathering_desired",
    {"family": "flora", "probability": 25},
    "gather-desired",
)
assert probe.calls == [("set_gathering_desired", "flora", 25.0)]
probe.calls.clear()
contract.dispatch(
    "set_chaos_gate_desired",
    {"probability": 50},
    "chaos-desired",
)
assert probe.calls == [("set_chaos_gate_desired", 50.0)]
probe.calls.clear()
_, world_apply = dispatch_runtime(
    "apply_world_exit",
    {"doorToken": "exit:1:2:3:4:5", "room": "combat", "reward": "WeaponUpgrade"},
    "world-exit-apply",
)
assert world_apply == {
    "doorToken": "exit:1:2:3:4:5",
    "room": "combat",
    "reward": "WeaponUpgrade",
    "requestId": "world-exit-apply",
}
_, world_cancel = dispatch_runtime(
    "cancel_world_exit",
    {"doorToken": "exit:1:2:3:4:5", "leaseToken": "lease-1"},
    "world-exit-cancel",
)
assert world_cancel == {
    "doorToken": "exit:1:2:3:4:5",
    "leaseToken": "lease-1",
    "requestId": "world-exit-cancel",
}
expect_error(
    "apply_world_exit",
    {"doorToken": "", "room": "combat", "reward": "WeaponUpgrade"},
    "World exit token is invalid or stale.",
    "hades2.error.worldExitChanged",
)
# #832: a room type alone is a complete target; the reward is optional.
_, room_only = dispatch_runtime(
    "apply_world_exit",
    {"doorToken": "exit:1:2:3:4:5", "room": "story"},
    "world-exit-room",
)
assert room_only == {
    "doorToken": "exit:1:2:3:4:5",
    "room": "story",
    "requestId": "world-exit-room",
}
for invalid in (
    {"doorToken": "exit:1", "reward": "WeaponUpgrade"},
    {"doorToken": "exit:1", "room": "", "reward": "WeaponUpgrade"},
    {"doorToken": "exit:1", "room": "combat", "reward": ""},
    {"doorToken": "exit:1", "room": "combat", "reward": 3},
):
    part = "room" if not invalid.get("room") else "reward"
    expect_error("apply_world_exit", invalid, f"World exit {part} is invalid.",
                 f"hades2.error.worldExit{part.title()}Unavailable")
_, occurrence_apply = dispatch_runtime(
    "apply_world_occurrence",
    {"target": "npc:Nemesis"},
    "occurrence-once",
)
assert occurrence_apply == {
    "target": "npc:Nemesis",
    "requestId": "occurrence-once",
}
_, occurrence_cancel = dispatch_runtime(
    "cancel_world_occurrence",
    {"leaseToken": "occurrence-once"},
    "occurrence-cancel",
)
assert occurrence_cancel == {
    "leaseToken": "occurrence-once",
    "requestId": "occurrence-cancel",
}
expect_error("apply_world_occurrence", {"target": ""}, "下一次遭遇目标无效。")
expect_error(
    "cancel_world_occurrence",
    {"leaseToken": ""},
    "World occurrence lease is invalid or stale.",
    "hades2.error.invalidNextOccurrence",
)


# Non-request-id runtime commands must not inherit the Host request identity.
for command, params in (
    ("status", {"includeCatalogs": True}),
    ("disable_all", {}),
    ("set_vital", {"vital": "mana", "field": "current", "value": 50}),
    ("set_stat", {"stat": "enemyHealth", "locked": False}),
    ("set_element", {"element": "Fire", "amount": 2}),
    ("lock_element", {"element": "Fire", "locked": False}),
):
    _, routed = dispatch_runtime(command, params, "must-not-inject")
    assert "requestId" not in routed, command


# Profile routing remains part of the same Host command contract.
probe.calls.clear()
contract.dispatch("list_profiles", {}, "profiles-list")
assert probe.calls == [("list_profiles",)]
probe.calls.clear()
contract.dispatch(
    "save_profile",
    {"name": "Build", "shortcuts": {"invincibility": {"x": 1}}},
    "profiles-save",
)
assert probe.calls == [(
    "save_profile",
    "Build",
    {"invincibility": {"x": 1}},
)]
probe.calls.clear()
contract.dispatch("load_profile", {"name": "Build"}, "profiles-load")
assert probe.calls == [("load_profile", "Build")]
probe.calls.clear()
contract.dispatch("delete_profile", {"name": "Build"}, "profiles-delete")
assert probe.calls == [("delete_profile", "Build")]


# System-effect routes are still behind dispatch. Tests substitute those effects
# locally instead of exposing them through the external command interface.
system_events = []
old_build_diagnostics = command_contract_module.build_diagnostics
old_subprocess_run = command_contract_module.subprocess.run
old_prepare = command_contract_module.preparation.prepare
old_restore = command_contract_module.preparation.restore
try:
    command_contract_module.build_diagnostics = lambda adapter: {"diagnostics": True}
    command_contract_module.subprocess.run = (
        lambda argv, **kwargs: system_events.append((list(argv), dict(kwargs)))
    )
    command_contract_module.preparation.prepare = lambda data_dir: {"prepared": True, "dataDir": data_dir}
    command_contract_module.preparation.restore = lambda data_dir: {"restored": True, "dataDir": data_dir}

    assert contract.dispatch("diagnostics", {}, "diag") == {"diagnostics": True}

    probe.calls.clear()
    contract.dispatch("launch", {}, "launch")
    assert system_events[-1][0] == ["/usr/bin/open", "steam://run/2300"]
    assert probe.calls == [("scan",)]

    probe.runtime.live = False
    probe.calls.clear()
    prepared = contract.dispatch("prepare", {}, "prepare")
    assert prepared == {"route": "scan", "args": (), "operation": {"prepared": True, "dataDir": probe.context.data_dir}}
    probe.calls.clear()
    restored = contract.dispatch("restore", {}, "restore")
    assert restored == {"route": "scan", "args": (), "operation": {"restored": True, "dataDir": probe.context.data_dir}}
    probe.runtime.live = True
    expect_error("prepare", {}, "请断开连接并退出游戏后操作。")
finally:
    command_contract_module.build_diagnostics = old_build_diagnostics
    command_contract_module.subprocess.run = old_subprocess_run
    command_contract_module.preparation.prepare = old_prepare
    command_contract_module.preparation.restore = old_restore


# One final presentation-key funnel owns Hades player-facing error identity.
try:
    contract.dispatch("not_a_command", {}, "unknown-request")
except PresentableError as error:
    assert error.presentation == "hades2.error.invalidCommand"
    assert error.diagnostic == "未知命令。"
else:
    raise AssertionError("unknown Host command was accepted")

print("hades2_command_contract_ok")
