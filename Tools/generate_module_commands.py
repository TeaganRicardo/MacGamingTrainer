#!/usr/bin/env python3
"""Independent command/binding oracle for tests. Production uses generate_module_commands.sh."""

from __future__ import annotations

import argparse
from collections import Counter
from itertools import zip_longest
import json
import re
import subprocess
from pathlib import Path
import sys

TOOLS_DIR = Path(__file__).resolve().parent
ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))
from command_metadata import (  # noqa: E402
    CommandContractSpec, CommandMetadataError, load_command_rows, parse_command_contract, read_json, swift_case, swift_string,
)
from module_inventory import (  # noqa: E402
    ModuleInventoryError, discover_module_ids, discover_module_manifests, find_module_manifest,
)
from numeric_control import check_paired_controls, render_numeric_control  # noqa: E402


def _module(game_id: str):
    path = find_module_manifest(game_id, ROOT)
    raw = read_json(path)
    if not isinstance(raw, dict) or raw.get("id") != game_id:
        raise CommandMetadataError(f"{path}: module ID must match {game_id!r}.")
    return path, raw, parse_command_contract(raw)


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


def render_controls(enum_name: str, rows: list[dict], *, worker: bool = False) -> list[str]:
    """Emit compile-time constants and typed request payloads, not an adapter or second catalog."""
    controls = []
    definitions: dict[str, dict] = {}
    identifiers: set[str] = set()
    shortcuts: set[str] = set()
    required = {"id", "kind", "default", "valueParam", "fixedParams", "bounds", "labelKey", "shortcutId"}
    for row in rows:
        declared = row.get("controls", [])
        if not isinstance(declared, list):
            raise CommandMetadataError(f"{row['name']}: controls must be a list.")
        for item in declared:
            if not isinstance(item, dict) or not required <= item.keys():
                raise CommandMetadataError(f"{row['name']}: invalid generated control fields.")
            identity, kind, default = item["id"], item["kind"], item["default"]
            optional = {"numeric"} if kind == "value" else {"valueId"} if kind == "toggle" else set()
            if extras := item.keys() - required - optional:
                raise CommandMetadataError(f"{identity}: unexpected generated control fields {sorted(extras)}.")
            if not isinstance(identity, str) or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", identity):
                raise CommandMetadataError(f"Invalid generated control ID: {identity!r}")
            name = identity[:1].upper() + identity[1:]
            if name in identifiers:
                raise CommandMetadataError(f"Duplicate generated control ID: {identity}")
            identifiers.add(name)
            definitions[identity] = item
            param, fixed = item["valueParam"], item["fixedParams"]
            if (not isinstance(param, str) or not param or not isinstance(fixed, dict) or param in fixed
                    or not all(isinstance(value, str) for value in fixed.values())
                    or any(value is not None and (not isinstance(value, str) or not value)
                           for value in (item["labelKey"], item["shortcutId"]))):
                raise CommandMetadataError(f"Invalid standard action for {identity}")
            bounds = item["bounds"]
            if kind == "toggle" and type(default) is bool and bounds is None:
                swift_type = "Bool"
            elif (kind == "value" and type(default) is int and isinstance(bounds, (tuple, list)) and len(bounds) == 2
                  and all(type(n) is int and -(2**63) <= n < 2**63 for n in bounds)
                  and bounds[0] <= default <= bounds[1]):
                swift_type = "Int"
            elif (kind == "value" and type(default) is float and -sys.float_info.max <= default <= sys.float_info.max
                  and isinstance(bounds, (tuple, list)) and len(bounds) == 2
                  and all(type(n) in (float, int) and -sys.float_info.max <= n <= sys.float_info.max for n in bounds)
                  and bounds[0] <= default <= bounds[1]):
                swift_type = "Double"
                bounds = [float(n) for n in bounds]
            else:
                raise CommandMetadataError(
                    f"{identity}: encoded kind, type, range or default; expected a Bool toggle or a "
                    f"number inside bounds of the same encoding, got {kind!r}, {default!r}, {bounds!r}."
                )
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
                controls += render_numeric_control(item, swift_type, worker=worker)
            if (shortcut := item["shortcutId"]) is not None:
                if shortcut in shortcuts:
                    raise CommandMetadataError(f"Duplicate generated shortcut ID: {shortcut}")
                shortcuts.add(shortcut)
                controls.append(f"        static let shortcutID = {swift_string(shortcut)}")
            controls.extend([
                f"        static func params(_ value: {swift_type}) -> [String: Any] {{",
                f"            [{', '.join(fields)}]",
                "        }",
                "    }",
            ])
    check_paired_controls(definitions)
    return controls


def render_commands(game_id: str, *, worker: bool = False) -> str:
    path, manifest, spec = _module(game_id)
    if spec is None:
        raise CommandMetadataError(f"Game module {game_id!r} does not declare commandContract.")
    return render_manifest_commands(path, manifest, spec, worker=worker)


def render_manifest_commands(path: Path, manifest: dict, spec: CommandContractSpec, *, worker: bool = False) -> str:
    rows = load_command_rows(path)
    result = render_contract(spec, rows, worker=worker)
    # Control labels were previously validated as a side effect of importing
    # the Python catalog. Verify the declared source tables directly.
    labels = {item["labelKey"] for row in rows for item in row.get("controls", ()) if item["labelKey"] is not None}
    if labels:
        main = path.parent.resolve()
        resources = {entry["destination"]: entry["source"] for entry in manifest.get("appResources", ())}
        for language in ("zh-CN", "en"):
            name = f'{manifest["id"]}.{language}.json'
            source = resources.get(name)
            if source is None:
                raise CommandMetadataError(f"{path}: undeclared control localization {name}.")
            file = (main / source).resolve()
            if main not in file.parents:
                raise CommandMetadataError(f"{path}: control localization must stay inside the module.")
            table = read_json(file)
            entries = table.get("entries") if isinstance(table, dict) else None
            if not isinstance(entries, dict):
                raise CommandMetadataError(f"{file}: missing control localization entries.")
            for key in sorted(labels):
                text = entries.get(key)
                if not isinstance(text, str) or not text.strip():
                    raise CommandMetadataError(f"{file}: missing or empty label {key}.")
    return result


def render_contract(spec: CommandContractSpec, rows: list[dict], *, worker: bool = False) -> str:
    default_timeout = float(spec.default_timeout_seconds)

    lines = [
        f"// Generated from {spec.metadata}. Do not edit.",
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
        return [f".{swift_case(row['name'])}" for row in rows if row.get(flag, False) is value]

    lines += _flag_property("var supportsOfflineIntent: Bool", cases("supportsOfflineIntent", True), len(rows), True)
    lines += _flag_property("var pureObservation: Bool", cases("pureObservation", True), len(rows), True)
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
            *render_controls(spec.enum_name, rows, worker=worker),
            "}",
            "",
        ]
    )
    return "\n".join(lines)


def default_output_path(game_id: str) -> Path:
    path, manifest, spec = _module(game_id)
    if spec is None:
        raise CommandMetadataError(f"Game module {game_id!r} does not declare commandContract.")
    return generated_output_path(path, manifest, spec)


def generated_output_path(path: Path, manifest: dict, spec: CommandContractSpec) -> Path:
    source = manifest["frontend"].get("sourceDirectory")
    if not isinstance(source, str) or Path(source).is_absolute():
        raise CommandMetadataError(f"{path}: frontend.sourceDirectory must be a relative path.")
    frontend = (path.parent / source).resolve()
    if path.parent not in frontend.parents or not frontend.is_dir():
        raise CommandMetadataError(f"{path}: frontend.sourceDirectory must exist inside the module.")
    return frontend / "Generated" / f"{spec.enum_name}.generated.swift"


# Hand-built editors can share one generic Worker command and never appear
# in generated value rows. Track uses of known Core types without inferring
# the semantics of arbitrary Swift.
_NUMERIC_CORE_REFERENCES = frozenset({
    "TrainerPercentField", "TrainerNumberField", "TrainerTimeWarpRow", "TrainerMappedSlider",
    "TrainerPercentageSettingRow", "TrainerVitalMetricCard", "TrainerAmountMetricCard",
    "TrainerCounterMetricCard", "TrainerStatMetricCard", "TrainerMultiplierMetricCard",
    "TrainerCheatMultiplierCard", "TrainerCheatMultiplierRow",
})
_NUMERIC_REFERENCE_NODE = re.compile(
    r'^\s*\((?:[a-z_]+=)?(?:unresolved_(?:decl_ref|dot|member)_expr|type_(?:un)?qualified_ident)'
    r' [^\n]*?\b(?:name|field|id)="([^"]+)"',
)


def source_numeric_references(parsed: str):
    processed_init_indent = None
    for line in parsed.splitlines():
        node = line.lstrip()
        indent = len(line) - len(node)
        if processed_init_indent is not None and indent > processed_init_indent:
            continue
        processed_init_indent = None
        if node.startswith("(processed_init="):
            # The parser emits both an original and a processed initializer.
            # Inventory the handwritten reference only once.
            processed_init_indent = indent
            continue
        ref = _NUMERIC_REFERENCE_NODE.match(node)
        if ref and ref[1] in _NUMERIC_CORE_REFERENCES:
            yield ref[1]


def frontend_numeric_inventory(root: Path, generated: Path) -> dict[str, dict[str, int]]:
    frontend = generated.parent.parent
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--", str(frontend.relative_to(root))], cwd=root,
    ).decode().split("\0")
    inventory = {}
    for name in tracked:
        source = root / name
        # Generated controls are checked against their declarations separately.
        if source == generated or source.suffix != ".swift" or not source.is_file():
            continue
        contents = source.read_text(encoding="utf-8")
        if not any(component in contents for component in _NUMERIC_CORE_REFERENCES):
            continue
        parsed = subprocess.run(["swiftc", "-frontend", "-dump-parse", str(source)],
                                cwd=root, capture_output=True, text=True)
        if parsed.returncode:
            raise CommandMetadataError(f"{name}: cannot parse numeric editor uses: {parsed.stderr.strip()}")
        # The compiler emits named prefixes for nodes such as result types
        # and initializers. Match node lines, never a printed literal's value.
        counts = Counter(source_numeric_references(parsed.stdout))
        if counts:
            inventory[source.relative_to(frontend).as_posix()] = dict(sorted(counts.items()))
    return inventory


def check_shared_numeric_editor_inventory(contract: dict, actual: dict[str, dict[str, int]]) -> None:
    key = "sharedNumericEditorInventory"
    expected = contract.get(key, {})
    if not isinstance(expected, dict):
        raise CommandMetadataError(f"commandContract.{key}: expected a map of frontend files to shared references.")
    for path, counts in expected.items():
        if not isinstance(counts, dict) or not counts or any(
            kind not in _NUMERIC_CORE_REFERENCES or type(count) is not int or count <= 0
            for kind, count in counts.items()
        ):
            raise CommandMetadataError(f"{path}: expected positive counts of known shared numeric references.")
    for path in sorted(expected.keys() | actual.keys()):
        wanted, observed = expected.get(path, {}), actual.get(path, {})
        for kind in sorted(wanted.keys() | observed.keys()):
            want, got = wanted.get(kind, 0), observed.get(kind, 0)
            if want != got:
                raise CommandMetadataError(
                    f"{path}: {kind}: shared numeric editor inventory expected {want}, got {got}. "
                    f"Update commandContract.{key} and the independent field coverage in the scoped fixture."
                )


def check_portable_numeric_fixture(root: Path, scope: str, manifest: Path, spec: CommandContractSpec) -> None:
    data = read_json(manifest)
    contract = data["commandContract"]
    pure = "frontend" not in data
    generated = None if pure else generated_output_path(manifest, data, spec)
    if spec.portable_numeric_test is None:
        values = [
            control["id"]
            for row in load_command_rows(manifest)
            for control in row.get("controls", ())
            if control["kind"] == "value"
        ]
        if values:
            raise CommandMetadataError(
                f"{', '.join(values)}: expected commandContract.portableNumericTest, got no portable numeric fixture."
            )
        if pure and data["hostCapabilities"].get("workbench"):
            raise CommandMetadataError("A declared workbench requires commandContract.portableNumericTest in its module scope.")
        inventory = frontend_numeric_inventory(root, generated) if generated is not None else {}
        if inventory:
            path, counts = next(iter(inventory.items()))
            kind = next(iter(counts))
            source = generated.parent.parent / path
            raise CommandMetadataError(
                f"{source.relative_to(root)}: {kind}: expected commandContract.portableNumericTest "
                "for a custom numeric editor, got none."
            )
        if "portableNumericTest" not in contract:
            raise CommandMetadataError(
                "numeric scope: expected commandContract.portableNumericTest, got no declaration; "
                "use an explicit null only for a module without editable numeric controls."
            )
        check_shared_numeric_editor_inventory(contract, inventory)
        return
    parent = "tests" if scope == "core" else f"Modules/{scope}/tests"
    test = f"{parent}/{spec.portable_numeric_test}"

    def selected(platform):
        result = subprocess.run(
            ["bash", str(root / "Tools/test_platform.sh"), platform, "--scope", scope],
            cwd=root, capture_output=True, text=True,
        )
        if result.returncode:
            raise CommandMetadataError(f"Cannot discover {platform} tests: {result.stderr.strip()}")
        return result.stdout.splitlines()

    if test not in selected("linux"):
        if test in selected("macos"):
            raise CommandMetadataError(f"{test}: expected a portable numeric test, got platform 'macos'.")
        raise CommandMetadataError(f"{test}: expected a tracked portable numeric test in {scope}, got no tracked entry point.")
    if generated is not None:
        check_shared_numeric_editor_inventory(contract, frontend_numeric_inventory(root, generated))


def render_source_commands(path: Path, manifest: dict, spec: CommandContractSpec) -> tuple[str, Path | None]:
    pure = "frontend" not in manifest
    if pure:
        if not isinstance(manifest.get("hostCapabilities"), dict):
            raise CommandMetadataError("A standalone pack requires hostCapabilities.")
        if "sharedNumericEditorInventory" in manifest["commandContract"]:
            raise CommandMetadataError("A standalone pack must not declare a frontend numeric editor inventory.")
    return render_manifest_commands(path, manifest, spec, worker=pure), None if pure else generated_output_path(path, manifest, spec)


def check_scoped_bindings(root: Path, scope: str, *, require_portable_numeric: bool = False) -> list[str]:
    """Run in every selected portable scope; Reference belongs to Core, not app.json."""
    targets = []
    if scope in ("core", "all"):
        targets.append(("reference_fixture", root / "ContractFixtures/reference_module/module.json"))
    if scope != "core":
        available = discover_module_manifests(root)
        if scope not in ("all", *available):
            raise CommandMetadataError(f"Unknown command check scope: {scope!r}.")
        targets.extend(available.items() if scope == "all" else [(scope, available[scope])])
    for identity, path in targets:
        try:
            manifest = read_json(path)
            if not isinstance(manifest, dict) or manifest.get("id") != identity:
                raise CommandMetadataError(f"{path}: expected manifest ID {identity!r}.")
            spec = parse_command_contract(manifest)
            if spec is None:
                raise CommandMetadataError("commandContract is required for structured control declarations.")
            expected, target = render_source_commands(path, manifest, spec)
            actual = target.read_text(encoding="utf-8") if target is not None and target.is_file() else None
            if target is not None and expected != actual:
                actual_lines = actual.splitlines(keepends=True) if actual is not None else []
                number, want, found = next(
                    (line, want, found)
                    for line, (want, found) in enumerate(
                        zip_longest(expected.splitlines(keepends=True), actual_lines), start=1
                    ) if want != found
                )
                raise CommandMetadataError(
                    f"{target.relative_to(root)}:{number}: generated binding mismatch; "
                    f"expected {want!r}, got {found!r}."
                )
            if require_portable_numeric:
                owner = "core" if path == root / "ContractFixtures/reference_module/module.json" else identity
                check_portable_numeric_fixture(root, owner, path, spec)
        except (OSError, CommandMetadataError) as error:
            raise CommandMetadataError(f"{identity}: {error}") from error
    return [identity for identity, _ in targets]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("game_id", nargs="?", help="Game module ID, or pass --all.")
    parser.add_argument("output", nargs="?", help="Output Swift file path when generating one module.")
    parser.add_argument(
        "--all", action="store_true", help="Write checked-in command bindings for all declaring modules."
    )
    parser.add_argument("--check", action="store_true", help="Verify checked-in files match rendered output.")
    parser.add_argument("--scope", help="when checking, select core (Reference), all, or one discovered module.")
    parser.add_argument("--require-portable-numeric", action="store_true",
                        help="also verify registered portable numeric tests in the selected scope")
    args = parser.parse_args(argv)
    if args.require_portable_numeric and args.scope is None:
        parser.error("--require-portable-numeric requires --check --scope")

    try:
        if args.scope is not None:
            if not args.check or args.all or args.game_id or args.output:
                parser.error("--scope requires --check without other arguments.")
            selected = check_scoped_bindings(ROOT, args.scope, require_portable_numeric=args.require_portable_numeric)
            print(f"Checked command and numeric declarations: {', '.join(selected)}")
            return 0
        if args.all or args.check:
            if args.game_id or args.output:
                parser.error("--all/--check cannot be combined with positional arguments.")
            targets = [gid for gid in discover_module_ids(ROOT) if _module(gid)[2] is not None]
            if not targets:
                raise CommandMetadataError("No game modules declare commandContract.")
            for gid in targets:
                rendered, target = render_source_commands(*_module(gid))
                if target is None:
                    continue
                if args.check:
                    if not target.is_file() or target.read_text(encoding="utf-8") != rendered:
                        raise CommandMetadataError(f"{target.relative_to(ROOT)} is missing or out of date.")
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text(rendered, encoding="utf-8")
            return 0

        if not args.game_id:
            parser.error("Provide <game_id> [output] or --all.")
        path, manifest, spec = _module(args.game_id)
        if spec is None:
            raise CommandMetadataError(f"Game module {args.game_id!r} does not declare commandContract.")
        rendered, default_target = render_source_commands(path, manifest, spec)
        target = Path(args.output) if args.output else default_target
        if target is not None:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(rendered, encoding="utf-8")
    except (ModuleInventoryError, OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
