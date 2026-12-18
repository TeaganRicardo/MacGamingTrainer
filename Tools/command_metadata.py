"""Build-time Swift command declarations. No runtime backend dependencies."""

from __future__ import annotations

from dataclasses import dataclass
import json
import sys
from pathlib import Path
import re


class CommandMetadataError(ValueError):
    pass


@dataclass(frozen=True)
class CommandContractSpec:
    # Provenance for the generated-file header, never executed here.
    # The Reference fixture uses the named passive input instead of a Python callable.
    metadata: str
    enum_name: str
    default_timeout_seconds: float


def _positive_seconds(value):
    return type(value) in (int, float) and 0 < value <= sys.float_info.max


def parse_command_contract(manifest: dict) -> CommandContractSpec | None:
    if "commandContract" not in manifest:
        return None
    raw = manifest["commandContract"]
    if not isinstance(raw, dict):
        raise CommandMetadataError("commandContract must be an object.")
    extra = set(raw) - {"metadata", "enumName", "defaultTimeoutSeconds"}
    if extra:
        raise CommandMetadataError(f'commandContract contains unknown keys: {", ".join(sorted(extra))}.')
    metadata = raw.get("metadata")
    if not (manifest.get("id") == "reference_fixture" and metadata == "commands.json"):
        if not isinstance(metadata, str) or ":" not in metadata:
            raise CommandMetadataError("commandContract.metadata must look like games.<id>.<module>:<callable>.")
        module, attr = metadata.split(":", 1)
        game_id = manifest["id"]
        if (not module.startswith(f"games.{game_id}.")
                or not all(part.isidentifier() for part in module.split("."))
                or not attr.isidentifier()):
            raise CommandMetadataError(f"commandContract.metadata must stay inside games.{game_id}.")
    frontend = manifest.get("frontend")
    swift_module = frontend.get("swiftModule") if isinstance(frontend, dict) else None
    if not isinstance(swift_module, str) or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", swift_module):
        raise CommandMetadataError("frontend.swiftModule must be a Swift module identifier.")
    enum_name = raw.get("enumName", f"{swift_module}Command")
    if not isinstance(enum_name, str) or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", enum_name):
        raise CommandMetadataError("commandContract.enumName must be a Swift type identifier.")
    timeout = raw.get("defaultTimeoutSeconds", 6.0)
    if not _positive_seconds(timeout):
        raise CommandMetadataError("commandContract.defaultTimeoutSeconds must be a finite positive number.")
    return CommandContractSpec(metadata, enum_name, float(timeout))


def read_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise CommandMetadataError(f"{path}: cannot read JSON: {error}") from error


def swift_case(name: str) -> str:
    parts = name.split("_")
    return parts[0] + "".join(part[:1].upper() + part[1:] for part in parts[1:])


def swift_string(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def load_command_rows(manifest_path: Path) -> list[dict]:
    path = manifest_path.resolve().with_name("commands.json")
    if path.is_symlink():
        raise CommandMetadataError(f"{path}: command metadata must not use symlinks.")
    rows = read_json(path)
    if not isinstance(rows, list) or not rows:
        raise CommandMetadataError(f"{path}: expected a nonempty list of commands.")
    flags = {"requiresTrustedTarget", "supportsOfflineIntent", "requiresTargetOwnership"}
    fields = {"name", "timeoutSeconds"} | flags
    seen: set[str] = set()
    for row in rows:
        if not isinstance(row, dict) or not fields <= row.keys() or row.keys() - fields - {"controls"}:
            raise CommandMetadataError(f"{path}: invalid command fields.")
        name = row["name"]
        if not isinstance(name, str) or not re.fullmatch(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*", name) or swift_case(name) in seen:
            raise CommandMetadataError(f"{path}: invalid or duplicate Swift command name: {name!r}.")
        seen.add(swift_case(name))
        if not _positive_seconds(row["timeoutSeconds"]):
            raise CommandMetadataError(f"{path}: {name} has invalid timeoutSeconds.")
        if any(type(row[flag]) is not bool for flag in flags):
            raise CommandMetadataError(f"{path}: {name} requires boolean admission flags.")
        if row["supportsOfflineIntent"] and not row["requiresTrustedTarget"]:
            raise CommandMetadataError(f"{path}: {name} supports offline intent but does not require a trusted target.")
    return rows
