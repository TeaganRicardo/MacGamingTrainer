"""Read source command declarations; the native generator validates them."""

from dataclasses import dataclass
import json
from pathlib import Path


@dataclass(frozen=True)
class CommandContractSpec:
    metadata: str
    enum_name: str
    default_timeout_seconds: float
    portable_numeric_test: str | None


def parse_command_contract(manifest: dict) -> CommandContractSpec | None:
    raw = manifest.get("commandContract")
    if raw is None:
        return None
    return CommandContractSpec(raw["metadata"], raw.get("enumName", "PackCommand"),
                               float(raw.get("defaultTimeoutSeconds", 6.0)), raw.get("portableNumericTest"))


def load_command_rows(manifest_path: Path) -> list[dict]:
    return json.loads(manifest_path.resolve().with_name("commands.json").read_bytes())
