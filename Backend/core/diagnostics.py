"""Shared structured diagnostic report builder for game adapters."""

from __future__ import annotations

from pathlib import Path
import platform
import sys
from typing import Any, Literal, Optional, Sequence

from core.module_manifest import SaveManagementSpec
from core.protocol import APP_BACKEND_VERSION, HOST_PROTOCOL_VERSION
from core.save_resolution import SaveResolutionError, check_save_root


class DiagnosticReportBuilder:
    """Collects Host-compatible diagnostic check rows and builds the report envelope."""

    def __init__(self) -> None:
        self.checks: list[dict[str, Any]] = []

    def add(
        self,
        check_id: str,
        name: str,
        ok: bool,
        detail: Any = "",
        *,
        status: Literal["passed", "warning", "failed", "unknown"] | None = None,
        name_arguments: Optional[Sequence[Any]] = None,
        detail_arguments: Optional[Sequence[Any]] = None,
    ) -> dict[str, Any]:
        """Append one structured check row and return it."""
        row: dict[str, Any] = {
            "id": str(check_id),
            "name": name,
            "ok": status == "passed" if status is not None else bool(ok),
            "detail": str(detail),
        }
        if status is not None:
            row["status"] = status
        if name_arguments:
            row["nameArguments"] = [str(arg) for arg in name_arguments]
        if detail_arguments:
            row["detailArguments"] = [str(arg) for arg in detail_arguments]
        self.checks.append(row)
        return row

    def add_save_directory_check(self, name: str, spec: Optional[SaveManagementSpec]) -> None:
        """Report declared directory presence without claiming there are usable save slots."""
        if spec is None:
            self.add("saves", name, False, status="unknown")
            return
        roots = [Path(row.path).expanduser() for row in spec.roots]
        try:
            present = all(check_save_root(root) for root in roots)
        except (OSError, SaveResolutionError):
            present = False
        self.add("saves", name, present, " · ".join(map(str, roots)))

    def add_protocol_check(
        self,
        check_id: str,
        name: str,
        detail_key: str,
        *,
        module_protocol_version: int,
    ) -> dict[str, Any]:
        """Append a standardized protocol/version check row."""
        return self.add(
            check_id,
            name,
            True,
            detail_key,
            detail_arguments=[HOST_PROTOCOL_VERSION, module_protocol_version, APP_BACKEND_VERSION],
        )

    def add_runtime_environment_check(
        self,
        check_id: str,
        name: str,
        *,
        include_executable: bool = True,
    ) -> dict[str, Any]:
        """Append Python/OS environment check row."""
        detail = f"{sys.version.split()[0]} · {platform.platform()}"
        if include_executable:
            detail = f"{detail} · {sys.executable}"
        return self.add(check_id, name, True, detail)

    def build(
        self,
        *,
        module_protocol_version: Optional[int] = None,
        include_counts: bool = True,
        **extra: Any,
    ) -> dict[str, Any]:
        """Build the final diagnostics payload preserving passed checks and metadata."""
        payload: dict[str, Any] = {"checks": list(self.checks)}
        if include_counts:
            payload["passed"] = sum(1 for item in self.checks if item["ok"])
            payload["total"] = len(self.checks)
        if module_protocol_version is not None:
            payload["protocolVersion"] = HOST_PROTOCOL_VERSION
            payload["moduleProtocolVersion"] = module_protocol_version
            payload["backendVersion"] = APP_BACKEND_VERSION
        reserved = payload.keys() & extra.keys()
        if reserved:
            raise ValueError(
                "Diagnostic metadata cannot override reserved report fields: " + ", ".join(sorted(reserved))
            )
        payload.update(extra)
        return payload
