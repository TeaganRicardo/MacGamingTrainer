"""Portable data views of the native module metadata contract."""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import cache
from pathlib import Path
from typing import Optional, Tuple, Union

if __package__:
    from .native_build_tool import ROOT, native_run
else:
    from native_build_tool import ROOT, native_run


@cache
def host_protocol() -> dict[str, int]:
    """Read the compiled protocol owner only when a fixture needs it."""
    return json.loads(native_query("host-protocol"))


def __getattr__(name: str) -> int:
    if name == "HOST_PROTOCOL_VERSION":
        return host_protocol()["maximum"]
    if name == "MINIMUM_HOST_PROTOCOL_VERSION":
        return host_protocol()["minimum"]
    raise AttributeError(name)


class ManifestError(ValueError):
    pass


def native_query(*arguments: str | Path, payload: Optional[dict] = None) -> str:
    result = native_run(ROOT, *arguments, check=False, input=json.dumps(payload) if payload is not None else None)
    if result.returncode:
        raise ManifestError(result.stderr.strip())
    return result.stdout


@dataclass(frozen=True)
class AppResource:
    source: str
    destination: str


def resolved_resource_source(value: str, build: Optional[dict]) -> str:
    return json.loads(native_query("resource-source", payload={"source": value, "supportedBuild": build}))["source"]


@dataclass(frozen=True)
class SaveRootSpec:
    id: str
    path: str


@dataclass(frozen=True)
class SaveManagementSpec:
    roots: Tuple[SaveRootSpec, ...]


@dataclass(frozen=True)
class HostCapabilitiesSpec:
    resident_resources: Tuple[str, ...]


@dataclass(frozen=True)
class GameModuleManifest:
    id: str
    pack_version: str
    module_protocol_version: int
    source_path: Path
    metadata: dict
    save_management: Optional[SaveManagementSpec] = None
    steam_app_id: Optional[str] = None
    app_resources: Tuple[AppResource, ...] = ()
    host_capabilities: Optional[HostCapabilitiesSpec] = None

    @classmethod
    def load(cls, path: Union[str, Path]) -> "GameModuleManifest":
        source = Path(path).resolve()
        record = json.loads(native_query("module-metadata", source))
        metadata = record["metadata"]
        caps = record.get("hostCapabilities")
        return cls(
            id=metadata["id"],
            pack_version=metadata["packVersion"],
            module_protocol_version=metadata["protocolVersion"],
            source_path=source,
            metadata={key: value for key, value in metadata.items() if key != "packVersion"},
            save_management=SaveManagementSpec(
                tuple(SaveRootSpec(root["id"], root["path"].strip()) for root in record["saveRoots"])
            )
            if metadata.get("saveManagement")
            else None,
            steam_app_id=record.get("steamAppId"),
            app_resources=tuple(AppResource(**item) for item in record["resources"]),
            host_capabilities=HostCapabilitiesSpec(tuple(caps.get("residentResources", []))) if caps else None,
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

    def public_metadata(self) -> dict:
        return self.metadata
