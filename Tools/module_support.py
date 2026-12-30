"""View the native normalized build manifest for fixture scripts."""

from dataclasses import dataclass
import json

from command_metadata import CommandContractSpec, parse_command_contract
from manifest_contract import AppResource, GameModuleManifest, ManifestError
from module_inventory import find_module_manifest
from native_build_tool import ROOT, native_run


@dataclass(frozen=True)
class BuildRequirements:
    debugger_entitlement: bool
    entitlements: str
    process_time_warp: bool
    lua_scripts: tuple
    swift_worker: bool
    architectures: tuple
    minimum_macos: str


@dataclass(frozen=True)
class BuildManifest:
    runtime: GameModuleManifest
    raw: dict
    normalized: dict
    requirements: BuildRequirements
    app_resources: tuple
    command_contract: CommandContractSpec | None

    @property
    def frontend(self):
        return self.normalized.get("frontend")

    @property
    def module_directory(self):
        return self.normalized["moduleDirectory"]


def load_manifest(game_id: str) -> BuildManifest:
    path = find_module_manifest(game_id, root=ROOT)
    result = native_run(ROOT, "validate-module", game_id, "--json", check=False)
    if result.returncode:
        raise ManifestError(result.stderr.strip())
    normalized = json.loads(result.stdout)
    raw = json.loads(path.read_bytes())
    req = normalized["buildRequirements"]
    return BuildManifest(
        GameModuleManifest.load(path), raw, normalized,
        BuildRequirements(req["debuggerEntitlement"], req["entitlements"], req["processTimeWarp"],
                          tuple(req.get("luaScripts", [])), req["swiftWorker"],
                          tuple(req["architectures"]), req["minimumMacOS"]),
        tuple(AppResource(**entry) for entry in normalized["appResources"]),
        parse_command_contract(raw),
    )


def normalized_manifest(manifest: BuildManifest) -> dict:
    return manifest.normalized
