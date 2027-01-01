#!/usr/bin/env python3
"""Generate the durable feature data tables for Swift and Lua from feature_bindings.json."""
import argparse
import json
from pathlib import Path

_BINDINGS = json.loads((Path(__file__).resolve().parents[1] / "data/feature_bindings.json").read_text(encoding="utf-8"))
TOGGLES = tuple(_BINDINGS["toggles"])
MULTIPLIER_RULES = _BINDINGS["multipliers"]

LUA_BEGIN = "  -- BEGIN GENERATED DURABLE FEATURE TABLES"
LUA_END = "  -- END GENERATED DURABLE FEATURE TABLES"
SWIFT_BEGIN = "    // BEGIN GENERATED DURABLE FEATURE TABLES"
SWIFT_END = "    // END GENERATED DURABLE FEATURE TABLES"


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


def render_lua_tables():
    toggles = [f"{key} = false" for key in TOGGLES]
    lines = [LUA_BEGIN, "  M.desiredFeatures = {"]
    lines.extend("    " + ", ".join(toggles[i:i + 3]) + "," for i in range(0, len(toggles), 3))
    lines.extend(["  }", "  runtimeConfig.residentMultipliers = {"])
    for key, default, minimum, maximum, owner in _validated_multipliers():
        if owner == "resident":
            lines.append(f"    {key} = {{ default = {_lua_number(default)}, min = {_lua_number(minimum)}, max = {_lua_number(maximum)} }},")
    return "\n".join([*lines, "  }", LUA_END])


def render_swift_tables():
    toggles = [f'"{key}"' for key in TOGGLES]
    lines = [SWIFT_BEGIN, "    static let toggles = ["]
    lines.extend("        " + ", ".join(toggles[i:i + 4]) + "," for i in range(0, len(toggles), 4))
    lines.extend([
        "    ]",
        "    private static let multiplierSpecs: [String: (defaultValue: Double, bounds: ClosedRange<Double>)] = [",
        *(f'        "{key}": ({_lua_number(default)}, {_lua_number(minimum)}...{_lua_number(maximum)}),'
          for key, default, minimum, maximum, _ in _validated_multipliers()),
        "    ]",
        "    static let multipliers = multiplierSpecs.mapValues { $0.defaultValue }",
        SWIFT_END,
    ])
    return "\n".join(lines)


def _replace_block(source, begin, end, replacement):
    start = source.index(begin)
    finish = source.index(end, start) + len(end)
    return source[:start] + replacement + source[finish:]


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--lua-source", required=True, type=Path)
    parser.add_argument("--swift-source", type=Path)
    args = parser.parse_args(argv)
    lua = args.lua_source
    swift = args.swift_source or lua.parent.parent / "worker/Hades2Preferences.swift"
    lua_source = _replace_block(lua.read_text(encoding="utf-8"), LUA_BEGIN, LUA_END, render_lua_tables())
    swift_source = _replace_block(swift.read_text(encoding="utf-8"), SWIFT_BEGIN, SWIFT_END, render_swift_tables())
    lua.write_text(lua_source, encoding="utf-8")
    swift.write_text(swift_source, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
