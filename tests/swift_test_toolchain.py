"""Compiler and SDK identity for Swift fixture and CI caches."""
from __future__ import annotations

from functools import lru_cache
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
from typing import Mapping

JOB_TOOLCHAIN_ENV_VAR = "MGT_SWIFT_TEST_JOB_TOOLCHAIN"
_CLT_SDK_PREFIX = "/Library/Developer/CommandLineTools/"


def resolve_swiftc(swiftc: str | None = None) -> str:
    """Return a working swiftc executable path or abort cleanly."""
    candidate = swiftc or shutil.which("swiftc")
    if not candidate:
        raise SystemExit("swiftc required")
    return candidate


@lru_cache(maxsize=16)
def _probe_toolchain_cached(
    swiftc: str,
    cleaned_sdk: str,
    developer_dir: str,
    path_env: str,
) -> dict[str, str]:
    env: dict[str, str] = {}
    if path_env:
        env["PATH"] = path_env
    if developer_dir:
        env["DEVELOPER_DIR"] = developer_dir
    # Apple's /usr/bin/python3 shim injects CommandLineTools SDKROOT into child
    # processes; ignore that shim path so xcrun discovers the selected Xcode SDK
    # (which includes SwiftUIMacros/Xcode plugins) instead of failing on CLT.
    if cleaned_sdk and not cleaned_sdk.startswith(_CLT_SDK_PREFIX):
        env["SDKROOT"] = cleaned_sdk
        resolved_sdk = cleaned_sdk
    else:
        resolved_sdk = ""
    resolved_swiftc = str(Path(swiftc).resolve())
    version = subprocess.check_output(
        [swiftc, "--version"], text=True, stderr=subprocess.STDOUT, env=env
    ).strip()

    sdk_version = ""
    xcrun_swiftc = ""
    if os.uname().sysname == "Darwin":
        try:
            xcrun_swiftc = subprocess.check_output(
                ["xcrun", "--find", "swiftc"],
                text=True, stderr=subprocess.DEVNULL, env=env,
            ).strip()
        except (OSError, subprocess.CalledProcessError):
            xcrun_swiftc = ""
        if not resolved_sdk:
            try:
                resolved_sdk = subprocess.check_output(
                    ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                    text=True, stderr=subprocess.DEVNULL, env=env,
                ).strip()
            except (OSError, subprocess.CalledProcessError):
                resolved_sdk = cleaned_sdk
        if not resolved_sdk and cleaned_sdk:
            resolved_sdk = cleaned_sdk
        try:
            args = ["xcrun"]
            if resolved_sdk:
                args += ["--sdk", resolved_sdk]
            else:
                args += ["--sdk", "macosx"]
            args.append("--show-sdk-version")
            sdk_version = subprocess.check_output(
                args, text=True, stderr=subprocess.DEVNULL, env=env
            ).strip()
        except (OSError, subprocess.CalledProcessError):
            sdk_version = ""

    return {
        "swiftc": swiftc,
        "resolved_swiftc": resolved_swiftc,
        "xcrun_swiftc": xcrun_swiftc,
        "swiftc_version": version,
        "sdk_path": resolved_sdk,
        "sdk_version": sdk_version,
        "developer_dir": developer_dir,
        "arch": platform.machine(),
    }


def _probe_request(
    swiftc: str, sdk_root: str, developer_dir: str, env: Mapping[str, str],
) -> tuple[str, str, str, str]:
    return (
        swiftc,
        (sdk_root or env.get("SDKROOT", "")).strip(),
        (developer_dir or env.get("DEVELOPER_DIR", "")).strip(),
        env.get("PATH", os.environ.get("PATH", "")),
    )


def job_toolchain_snapshot() -> dict:
    """Resolve the default hosted toolchain once before launching test drivers."""
    request = _probe_request(resolve_swiftc(), "", "", os.environ)
    return {"request": request, "identity": _probe_toolchain_cached(*request)}


def probe_toolchain(
    swiftc: str,
    sdk_root: str = "",
    developer_dir: str = "",
    *,
    environ: Mapping[str, str] | None = None,
) -> dict[str, str]:
    """Capture compiler and macOS SDK identity strings for cache keying."""
    base_env = os.environ if environ is None else environ
    request = _probe_request(swiftc, sdk_root, developer_dir, base_env)
    snapshot = base_env.get(JOB_TOOLCHAIN_ENV_VAR)
    if snapshot:
        record = json.loads(snapshot)
        identity = record["identity"]
        if (
            record["request"] == list(request)
            and identity["resolved_swiftc"] == str(Path(swiftc).resolve())
            and identity["arch"] == platform.machine()
        ):
            return identity
    return _probe_toolchain_cached(*request)


probe_toolchain.cache_clear = _probe_toolchain_cached.cache_clear
