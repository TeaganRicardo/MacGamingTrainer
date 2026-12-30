#!/usr/bin/env python3
"""Generate durable Hades II feature projections from data/feature_bindings.json."""
import argparse
import json
from pathlib import Path

_BINDINGS = json.loads((Path(__file__).resolve().parents[1] / "data/feature_bindings.json").read_text(encoding="utf-8"))
TOGGLES = tuple(_BINDINGS["toggles"])
MULTIPLIER_RULES = _BINDINGS["multipliers"]

LUA_STATE_BEGIN = "    -- BEGIN GENERATED DURABLE FEATURE STATE"
LUA_STATE_END = "    -- END GENERATED DURABLE FEATURE STATE"
LUA_DESIRED_BEGIN = "    -- BEGIN GENERATED DURABLE DESIRED FEATURES"
LUA_DESIRED_END = "    -- END GENERATED DURABLE DESIRED FEATURES"
LUA_MULTIPLIER_BEGIN = "      -- BEGIN GENERATED DURABLE MULTIPLIER DISPATCH"
LUA_MULTIPLIER_END = "      -- END GENERATED DURABLE MULTIPLIER DISPATCH"


def _lua_number(value):
    number = float(value)
    if number.is_integer():
        return str(int(number))
    return repr(number)


def _validated_multipliers():
    rows = []
    for key, rule in MULTIPLIER_RULES.items():
        owner = rule.get("runtime")
        if owner not in ("resident", "core"):
            raise ValueError(f"{key} has invalid runtime owner {owner!r}")
        minimum = float(rule["min"])
        maximum = float(rule["max"])
        default = float(rule["default"])
        if minimum > maximum or not minimum <= default <= maximum:
            raise ValueError(f"{key} has invalid default/range")
        rows.append((key, default, minimum, maximum, owner))
    if dict((key, owner) for key, _, _, _, owner in rows).get("gameSpeed") != "core":
        raise ValueError("gameSpeed must remain Core-owned")
    return rows


def _resident_multiplier_rows():
    return [
        row for row in _validated_multipliers()
        if row[4] == "resident"
    ]


def render_lua_state():
    lines = [LUA_STATE_BEGIN]
    for key, default, _, _, _ in _resident_multiplier_rows():
        lines.append(f"    {key} = {_lua_number(default)},")
    lines.append(LUA_STATE_END)
    return "\n".join(lines)


def render_lua_desired_defaults():
    lines = [
        LUA_DESIRED_BEGIN,
        "    desiredFeatures = {",
    ]
    for key in TOGGLES:
        lines.append(f"      {key} = false,")
    lines.extend([
        "    },",
        LUA_DESIRED_END,
    ])
    return "\n".join(lines)


def render_lua_multiplier_dispatch():
    lines = [LUA_MULTIPLIER_BEGIN]
    for key, _, minimum, maximum, _ in _resident_multiplier_rows():
        lo = _lua_number(minimum)
        hi = _lua_number(maximum)
        lines.extend([
            f'      if feature == "{key}" then',
            f'        if not finite(value) or value < {lo} or value > {hi} then error("Multiplier must be {lo}..{hi}") end',
        ])
        if key == "damageMultiplier":
            lines.extend([
                "        local locked = params.locked",
                "        if locked == nil then locked = value ~= 1 end",
                '        if type(locked) ~= "boolean" then error("Feature value must be boolean") end',
                "        local previous, wasLocked = M.damageMultiplier, M.damageMultiplierLocked",
                "        M.damageMultiplier, M.damageMultiplierLocked = value, locked",
                "        M.featureErrors.damageMultiplier = nil",
                '        local ok, message = pcall(function() reconcileDesired(true, "damageMultiplier") end)',
                "        if not ok then",
                "          if M.terminalActionUnknown then error(message) end",
                "          M.damageMultiplier, M.damageMultiplierLocked = previous, wasLocked",
                "          M.featureErrors.damageMultiplier = nil",
                '          reconcileDesired(false, "damageMultiplier")',
                '          error("Feature unavailable: " .. tostring(message))',
                "        end",
                "        if anyDesired() then installGuard()",
                "        elseif not anyRuntimeActive() then releaseGuard() end",
                "        runtimeState.markMutation()",
                "        return state(params.includeCatalogs)",
            ])
        else:
            lines.extend([
                "        runtimeState.markMutation()",
                f"        M.{key} = value",
                "        return state(params.includeCatalogs)",
            ])
        lines.append("      end")
    lines.append(LUA_MULTIPLIER_END)
    return "\n".join(lines)


def lua_projection_blocks():
    return [
        (LUA_STATE_BEGIN, LUA_STATE_END, render_lua_state()),
        (LUA_DESIRED_BEGIN, LUA_DESIRED_END, render_lua_desired_defaults()),
        (LUA_MULTIPLIER_BEGIN, LUA_MULTIPLIER_END, render_lua_multiplier_dispatch()),
    ]


def _replace_block(source, begin, end, replacement):
    start = source.index(begin)
    finish = source.index(end, start) + len(end)
    return source[:start] + replacement + source[finish:]


def replace_lua_projections(source):
    for begin, end, replacement in lua_projection_blocks():
        source = _replace_block(source, begin, end, replacement)
    return source


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lua-source", required=True)
    args = parser.parse_args(argv)
    path = Path(args.lua_source)
    path.write_text(replace_lua_projections(path.read_text(encoding="utf-8")), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
