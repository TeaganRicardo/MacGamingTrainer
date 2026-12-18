"""Native-shaped game stubs for disposable Lua tests; no Python game adapter."""

from hashlib import sha256
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path.insert(0, str(ROOT / "tests"))
from lua_runtime_support import require_lua52  # noqa: E402

LUA = require_lua52("Hades desired-state replay")


def resident_asset():
    manifest = json.loads((MODULE / "module.json").read_bytes())
    for asset in manifest["appResources"]:
        if asset["destination"] == "backend/runtime.lua":
            return MODULE / asset["source"]
    # Before runtime assets moved, the same source was declared in the Lua build list.
    return MODULE / manifest["backend"]["sourceDirectory"] / manifest["buildRequirements"]["luaScripts"][0]


def resident_revision_source():
    raw = resident_asset().read_bytes()
    revision = sha256(raw).hexdigest()
    return raw.decode("utf-8").replace("__MGT_RESIDENT_SOURCE_SHA256__", revision), revision


def lua_literal(value):
    """Encode known fixture values as Lua literals, never as runtime source."""
    if value is None:
        return "nil"
    if type(value) is bool:
        return str(value).lower()
    if type(value) in (int, float):
        return json.dumps(value, allow_nan=False)
    if isinstance(value, str):
        return '"' + "".join(
            chr(byte) if 32 <= byte < 127 and byte not in (34, 92) else f"\\{byte:03d}"
            for byte in value.encode("utf-8")
        ) + '"'
    if isinstance(value, dict):
        entries = (f"[{lua_literal(key)}]={lua_literal(item)}" for key, item in value.items())
        return "{" + ",".join(entries) + "}"
    raise TypeError(type(value))


def world_definitions():
    rewards = json.loads((MODULE / "data/world_catalog.json").read_bytes())["rewards"]
    presentation = {"names", "group", "section", "sectionNames"}
    return {name: {key: value for key, value in row.items() if key not in presentation}
            for name, row in rewards.items()}


NATIVE = r'''
SaveIgnores = {}
GameState = { Resources = { MetaPoints = 5 } }
function UpdateHealthUI() end
function UpdateMoneyUI(value) end
function UpdateRerollUI(value) end
function UpdateResourceUI(name, value) end
function ValidateMaxHealth() end
function AddOutgoingDamageModifier(unit, modifier) table.insert(unit.OutgoingDamageModifiers, modifier) end
function AddIncomingDamageModifier(unit, modifier) table.insert(unit.IncomingDamageModifiers, modifier) end
local thingProperties = {}
function GetThingDataValue(args) return thingProperties[args.Property] or false end
function SetThingProperty(args) thingProperties[args.Property] = args.Value end
function SetPlayerInvulnerable(flag) CurrentRun.Hero.InvulnerableFlags[flag]=true; CurrentRun.InvulnerableFlags[flag]=true end
function SetPlayerVulnerable(flag) CurrentRun.Hero.InvulnerableFlags[flag]=nil; CurrentRun.InvulnerableFlags[flag]=nil end
-- Native spending refreshes the HUD, which is where the resident enforces a gold lock.
function SpendMoney(amount) CurrentRun.Money = CurrentRun.Money - amount; UpdateMoneyUI(CurrentRun.Money) end
CurrentRun = { Hero = { ObjectId = 40000, Health = 50, MaxHealth = 50, Traits = {}, InvulnerableFlags = {},
  OutgoingDamageModifiers = {}, IncomingDamageModifiers = {} }, Money = 100, NumRerolls = 3, InvulnerableFlags = {} }
'''
