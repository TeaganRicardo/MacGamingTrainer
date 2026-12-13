#!/usr/bin/env python3
"""Generate Swift Host-command metadata from module.json commandContract declarations."""

from __future__ import annotations

import argparse
import json
import math
import re
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))
from module_inventory import ModuleInventoryError, discover_module_ids  # noqa: E402
from module_support import BuildManifest, ManifestError, load_manifest, swift_string  # noqa: E402
from package_app import stage_runtime  # noqa: E402
from product_support import diagnostic_selection  # noqa: E402


_READ_STAGED_COMMANDS = """
import json
import sys
from contextlib import redirect_stdout
from importlib import import_module

sys.path.insert(0, sys.argv[1])
module_name, attr_name = sys.argv[2].split(':', 1)
with redirect_stdout(sys.stderr):
    rows = list(getattr(import_module(module_name), attr_name)())
print(json.dumps(rows))
"""


def swift_case(name: str) -> str:
    parts = name.split("_")
    return parts[0] + "".join(part[:1].upper() + part[1:] for part in parts[1:])


def load_command_rows(metadata_ref: str, manifest: BuildManifest) -> list[dict]:
    selection = diagnostic_selection(manifest).normalized()
    with TemporaryDirectory(prefix="mgt-command-metadata-") as temporary:
        resources = Path(temporary) / "Contents/Resources"
        stage_runtime(selection, ROOT, resources)
        completed = subprocess.run(
            [sys.executable, "-I", "-B", "-c", _READ_STAGED_COMMANDS, resources / "Backend", metadata_ref],
            capture_output=True,
            text=True,
        )
    if completed.returncode:
        raise ManifestError(f"{metadata_ref}: {completed.stderr.strip()}")
    rows = json.loads(completed.stdout)
    if not rows:
        raise ManifestError(f"{metadata_ref} returned no commands.")
    seen: set[str] = set()
    validated: list[dict] = []
    for row in rows:
        if not isinstance(row, dict):
            raise ManifestError(f"{metadata_ref} entry must be an object.")
        name = row.get("name")
        if not isinstance(name, str) or not name or name in seen:
            raise ManifestError(f"{metadata_ref} has invalid or duplicate command name: {name!r}")
        seen.add(name)
        timeout = row.get("timeoutSeconds")
        if type(timeout) not in (int, float) or isinstance(timeout, bool) or not math.isfinite(timeout) or timeout <= 0:
            raise ManifestError(f"{metadata_ref}.{name} has invalid timeoutSeconds: {timeout!r}")
        trusted = row.get("requiresTrustedTarget")
        offline = row.get("supportsOfflineIntent")
        owner = row.get("requiresTargetOwnership")
        if type(trusted) is not bool or type(offline) is not bool or type(owner) is not bool:
            raise ManifestError(
                f"{metadata_ref}.{name} requires boolean requiresTrustedTarget, supportsOfflineIntent"
                " and requiresTargetOwnership."
            )
        if offline and not trusted:
            raise ManifestError(
                f"{metadata_ref}.{name} cannot declare supportsOfflineIntent when requiresTrustedTarget is false."
            )
        validated.append(row)
    return validated


def _flag_property(signature: str, matching: list[str], total: int, value: bool) -> list[str]:
    """A Bool property that is `value` for the `matching` cases and the opposite otherwise."""
    literal, other = ("true", "false") if value else ("false", "true")
    if len(matching) in (0, total):
        return ["", f"    {signature} {{", f"        return {literal if matching else other}", "    }"]
    return [
        "",
        f"    {signature} {{",
        "        switch self {",
        f"        case {', '.join(matching)}: return {literal}",
        f"        default: return {other}",
        "        }",
        "    }",
    ]


def render_controls(enum_name: str, rows: list[dict]) -> list[str]:
    """Emit compile-time constants and typed request payloads, not an adapter or second catalog."""
    controls = []
    identifiers: set[str] = set()
    shortcuts: set[str] = set()
    for row in rows:
        for item in row.get("controls", ()):
            identity, kind, default = item["id"], item["kind"], item["default"]
            if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", identity):
                raise ManifestError(f"Invalid generated control ID: {identity!r}")
            name = identity[:1].upper() + identity[1:]
            if name in identifiers:
                raise ManifestError(f"Duplicate generated control ID: {identity}")
            identifiers.add(name)
            param, fixed = item["valueParam"], item["fixedParams"]
            if not param or param in fixed or not all(isinstance(value, str) for value in fixed.values()):
                raise ManifestError(f"Invalid standard action for {identity}")
            bounds = item["bounds"]
            if kind == "toggle" and type(default) is bool and bounds is None:
                swift_type = "Bool"
            elif (kind == "value" and type(default) is int and isinstance(bounds, (tuple, list)) and len(bounds) == 2
                  and all(type(n) is int and -(2**63) <= n < 2**63 for n in bounds)
                  and bounds[0] <= default <= bounds[1]):
                swift_type = "Int"
            else:
                raise ManifestError(f"Invalid standard kind, range or default for {identity}")
            fields = [f"{swift_string(key)}: {swift_string(value)}" for key, value in sorted(fixed.items())]
            fields.append("valueParam: value")
            controls.extend([
                "",
                f"    enum {name} {{",
                f"        static let id = {swift_string(identity)}",
                f"        static let command = {enum_name}.{swift_case(row['name'])}",
                f"        static let valueParam = {swift_string(param)}",
                f"        static let defaultValue = {json.dumps(default)}",
            ])
            if (label_key := item["labelKey"]) is not None:
                controls.append(f"        static let labelKey = {swift_string(label_key)}")
            if bounds is not None:
                controls.append(f"        static let bounds = {bounds[0]} ... {bounds[1]}")
            if (shortcut := item["shortcutId"]) is not None:
                if shortcut in shortcuts:
                    raise ManifestError(f"Duplicate generated shortcut ID: {shortcut}")
                shortcuts.add(shortcut)
                controls.append(f"        static let shortcutID = {swift_string(shortcut)}")
            controls.extend([
                f"        static func params(_ value: {swift_type}) -> [String: Any] {{",
                f"            [{', '.join(fields)}]",
                "        }",
                "    }",
            ])
    return controls


def render_commands(game_id: str, *, worker: bool = False) -> str:
    manifest = load_manifest(game_id)
    if manifest.command_contract is None:
        raise ManifestError(f"Game module {game_id!r} does not declare commandContract.")
    spec = manifest.command_contract
    module_ref = spec.metadata.split(":", 1)[0]
    rows = load_command_rows(spec.metadata, manifest)
    default_timeout = float(spec.default_timeout_seconds)

    lines = [
        f"// Generated from {module_ref}. Do not edit.",
        "import Foundation",
        *([] if worker else ["import TrainerCore"]),
        "",
        f"enum {spec.enum_name}: String" + (" {" if worker else ", TrainerCommandContract {"),
    ]
    for row in rows:
        lines.append(f'    case {swift_case(row["name"])} = "{row["name"]}"')

    timeout_cases = [row for row in rows if float(row["timeoutSeconds"]) != default_timeout]
    if not timeout_cases:
        lines.extend(
            [
                "",
                "    var timeout: TimeInterval {",
                f"        return {default_timeout!r}",
                "    }",
            ]
        )
    else:
        lines.extend(
            [
                "",
                "    var timeout: TimeInterval {",
                "        switch self {",
            ]
        )
        for row in timeout_cases:
            timeout = float(row["timeoutSeconds"])
            lines.append(f"        case .{swift_case(row['name'])}: return {timeout!r}")
        if len(timeout_cases) < len(rows):
            lines.append(f"        default: return {default_timeout!r}")
        lines.extend(
            [
                "        }",
                "    }",
            ]
        )

    def cases(flag: str, value: bool) -> list[str]:
        return [f".{swift_case(row['name'])}" for row in rows if row[flag] is value]

    lines += _flag_property("var supportsOfflineIntent: Bool", cases("supportsOfflineIntent", True), len(rows), True)
    lines += _flag_property(
        "var requiresTargetOwnership: Bool", cases("requiresTargetOwnership", True), len(rows), True
    )
    lines += _flag_property(
        "private var baseRequiresTrustedTarget: Bool", cases("requiresTrustedTarget", False), len(rows), False
    )

    lines.extend(
        [
            "",
            "    func offlineIntent(connected: Bool) -> Bool {",
            "        !connected && supportsOfflineIntent",
            "    }",
            "",
            "    func requiresTrustedTarget(connected: Bool) -> Bool {",
            "        baseRequiresTrustedTarget && !offlineIntent(connected: connected)",
            "    }",
            *render_controls(spec.enum_name, rows),
            "}",
            "",
        ]
    )
    return "\n".join(lines)


def default_output_path(game_id: str) -> Path:
    manifest = load_manifest(game_id)
    if manifest.command_contract is None:
        raise ManifestError(f"Game module {game_id!r} does not declare commandContract.")
    return (
        ROOT
        / manifest.frontend.source_directory
        / "Generated"
        / f"{manifest.command_contract.enum_name}.generated.swift"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("game_id", nargs="?", help="Game module ID, or pass --all.")
    parser.add_argument("output", nargs="?", help="Output Swift file path when generating one module.")
    parser.add_argument(
        "--all", action="store_true", help="Write checked-in command bindings for all declaring modules."
    )
    parser.add_argument("--check", action="store_true", help="Verify checked-in files match rendered output.")
    args = parser.parse_args(argv)

    try:
        if args.all or args.check:
            if args.game_id or args.output:
                parser.error("--all/--check cannot be combined with positional arguments.")
            targets = [gid for gid in discover_module_ids(ROOT) if load_manifest(gid).command_contract is not None]
            if not targets:
                raise ManifestError("No game modules declare commandContract.")
            for gid in targets:
                rendered = render_commands(gid)
                target = default_output_path(gid)
                if args.check:
                    if not target.is_file() or target.read_text(encoding="utf-8") != rendered:
                        raise ManifestError(f"{target.relative_to(ROOT)} is missing or out of date.")
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text(rendered, encoding="utf-8")
            return 0

        if not args.game_id:
            parser.error("Provide <game_id> [output] or --all.")
        rendered = render_commands(args.game_id)
        target = Path(args.output) if args.output else default_output_path(args.game_id)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(rendered, encoding="utf-8")
    except (ModuleInventoryError, ManifestError, OSError, subprocess.CalledProcessError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
