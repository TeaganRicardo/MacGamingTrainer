"""Portable data views of the native module metadata contract."""

import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple, Union

# Host protocol covers only the JSONL envelope and request semantics. Each game
# module has its own independent protocol/schema version exposed alongside it.
# Keep this test/maintenance tooling portable: read the literal declaration
# from Core's shared Swift contract without compiling a tool or defining a
# second version. The BuildSupport path is a symlink to the Core source.
_contract_text = (Path(__file__).resolve().parent / "BuildSupport/ModuleManifestContract.swift").read_text(
    encoding="utf-8"
)
(_host_protocol_version,) = re.findall(
    r"(?m)^    static let hostProtocolVersion = ([1-9][0-9]*)$",
    _contract_text,
)
HOST_PROTOCOL_VERSION = int(_host_protocol_version)
(_minimum_host_protocol_version,) = re.findall(
    r"(?m)^    static let minimumHostProtocolVersion = ([1-9][0-9]*|hostProtocolVersion)$",
    _contract_text,
)
MINIMUM_HOST_PROTOCOL_VERSION = (
    HOST_PROTOCOL_VERSION
    if _minimum_host_protocol_version == "hostProtocolVersion"
    else int(_minimum_host_protocol_version)
)


class ManifestError(ValueError):
    pass


@dataclass(frozen=True)
class AppResource:
    source: str
    destination: str


def resolved_resource_source(value: str, build: Optional[dict]) -> str:
    if not value.startswith("@supportedBuild/"):
        return value
    if build is None:
        raise ManifestError("appResources references supportedBuild without a declaration")
    reference = Path(build["referenceDirectory"])
    relative = Path(value.removeprefix("@supportedBuild/"))
    if (
        not relative.parts
        or reference.is_absolute()
        or relative.is_absolute()
        or ".." in (*reference.parts, *relative.parts)
    ):
        raise ManifestError("appResources supportedBuild reference must be contained")
    return (reference / relative).as_posix()


@dataclass(frozen=True)
class SaveRootSpec:
    id: str
    path: str
    include: Tuple[str, ...]


@dataclass(frozen=True)
class SaveManagementSpec:
    roots: Tuple[SaveRootSpec, ...]
    hot_backup: bool
    restore_policy: str
    staged_restore: bool


@dataclass(frozen=True)
class HostCapabilitiesSpec:
    recovers_lost_outcomes: bool
    quit_reset_settings_paths: Tuple[str, ...]
    presentation_key_prefix: str
    sidebar_icon_resource: Optional[str] = None
    workbench: Optional[str] = None
    resident_resources: Tuple[str, ...] = ()


@dataclass(frozen=True)
class GameModuleManifest:
    id: str
    display_name: str
    pack_version: str
    module_protocol_version: int
    process_name: str
    bundle_identifier: str
    source_path: Path
    metadata: dict
    save_management: Optional[SaveManagementSpec] = None
    executable_path_suffix: str = ""
    steam_app_id: Optional[str] = None
    app_resources: Tuple[AppResource, ...] = ()
    host_capabilities: Optional[HostCapabilitiesSpec] = None

    @classmethod
    def load(cls, path: Union[str, Path]) -> "GameModuleManifest":
        if __package__:
            from .native_build_tool import ROOT, native_run
        else:
            from native_build_tool import ROOT, native_run

        source = Path(path).resolve()
        result = native_run(ROOT, "module-metadata", source, check=False)
        if result.returncode:
            raise ManifestError(result.stderr.strip())
        record = json.loads(result.stdout)
        metadata = record["metadata"]
        target = metadata["targetApplication"]
        save = metadata.get("saveManagement")
        caps = record.get("hostCapabilities")
        return cls(
            id=metadata["id"],
            display_name=metadata["displayName"],
            pack_version=metadata["packVersion"],
            module_protocol_version=metadata["protocolVersion"],
            process_name=target["processName"],
            bundle_identifier=target["bundleIdentifier"],
            source_path=source,
            metadata={key: value for key, value in metadata.items() if key != "packVersion"},
            save_management=SaveManagementSpec(
                tuple(
                    SaveRootSpec(root["id"], root["path"].strip(), tuple(item.strip() for item in root["include"]))
                    for root in record["saveRoots"]
                ),
                save["hotBackup"],
                save["restorePolicy"],
                save["stagedRestore"],
            )
            if save
            else None,
            executable_path_suffix=target.get("executablePathSuffix", ""),
            steam_app_id=record.get("steamAppId"),
            app_resources=tuple(AppResource(**item) for item in record["resources"]),
            host_capabilities=HostCapabilitiesSpec(
                caps["recoversLostOutcomes"],
                tuple(caps["quitResetSettingsPaths"]),
                caps["presentationKeyPrefix"],
                caps.get("sidebarIconResource"),
                caps.get("workbench"),
                tuple(caps.get("residentResources", [])),
            )
            if caps
            else None,
        )

    def module_resource_path(self, destination: str) -> Path:
        resource = next((item for item in self.app_resources if destination == item.destination), None)
        if resource is None:
            raise LookupError(f"{self.id}: undeclared appResources destination {destination!r}.")
        module_dir = self.source_path.parent.resolve()
        target = (module_dir / resource.source).resolve()
        if module_dir not in target.parents:
            raise ManifestError(f"{self.id}: resource escapes its directory: {destination!r}.")
        return target

    @property
    def steam_launch_url(self) -> Optional[str]:
        return f"steam://run/{self.steam_app_id}" if self.steam_app_id else None

    def public_metadata(self) -> dict:
        return self.metadata
