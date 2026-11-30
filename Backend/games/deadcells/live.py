"""Run the Dead Cells live asset with the Steam installation's usual save paths."""

from __future__ import annotations

import base64
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from core.adapter import AdapterError
from core.target_probe import target_process_running

from .live_fields import (
    DECIMAL_SCALE, DISABLE_EFFECTS, EDITABLE, FIELDS, REPLY_SECONDS, REQUEST_HEADER, SESSION_PLACEHOLDER,
    SPAWN_EQUIPMENT, STATE_REPLY_SECONDS,
)


def _error(code, key, detail=None):
    return AdapterError(code, "deadcells.live." + key, diagnostic=detail)


def assemble_live_asset(original: bytes, patch: dict, session: Path) -> bytes:
    if hashlib.sha256(original).hexdigest() != patch["sourceSHA256"]:
        raise _error("unsupported_build", "unsupportedBuild")
    marker = SESSION_PLACEHOLDER.encode()
    session_path = os.fsencode(session)
    if len(session_path) != len(marker):
        raise ValueError("Live session path has the wrong encoded length.")
    result = bytearray()
    cursor = 0
    for start, end, encoded in patch["patches"]:
        if not cursor <= start <= end <= len(original):
            raise ValueError("Live asset patch range is invalid.")
        payload = base64.b64decode(encoded, validate=True)
        result.extend(original[cursor:start])
        result.extend(payload.replace(marker, session_path))
        cursor = end
    result.extend(original[cursor:])
    return bytes(result)


class DeadCellsLiveSession:
    def __init__(self, context, game_directory: Path):
        self.context = context
        self.game_directory = game_directory
        self.process: subprocess.Popen | None = None
        self.directory: Path | None = None
        self.sequence = 0
        self.run_id: int | None = None
        self.uncertain = False

    def _installation(self):
        executable = self.game_directory / self.context.process_name
        boot = self.game_directory / "hlboot.dat"
        try:
            manifest = json.loads((self.context.module_dir / "module.json").read_bytes())
            supported = manifest["supportedBuild"]
            if hashlib.sha256(executable.read_bytes()).hexdigest() != supported["originalExecutableSHA256"]:
                raise _error("unsupported_build", "unsupportedBuild")
            patch = json.loads((self.context.module_dir / "live_boot_patch.json").read_bytes())
            original = boot.read_bytes()
        except FileNotFoundError as error:
            raise _error("live_install_missing", "installMissing", str(error)) from error
        return executable, manifest, patch, original

    def build_check(self):
        try:
            _, manifest, patch, original = self._installation()
            if hashlib.sha256(original).hexdigest() != patch["sourceSHA256"]:
                raise _error("unsupported_build", "unsupportedBuild")
        except AdapterError as error:
            return False, error.presentation, []
        except OSError:
            return False, "deadcells.live.ioError", []
        return True, "deadcells.diagnostics.buildID", [manifest["supportedBuild"]["steamBuildID"]]

    def launch(self):
        if sys.platform != "darwin":
            raise _error("unsupported_platform", "unsupportedPlatform")
        if target_process_running(self.context.process_name, self.context.executable_path_suffix):
            raise _error("game_running", "alreadyRunning")
        self.close()
        executable, manifest, patch, original = self._installation()
        supported = manifest["supportedBuild"]

        directory = Path(tempfile.mkdtemp(prefix="mgt-dc-", dir="/private/tmp"))
        try:
            asset = directory / "DeadCellsTrainer.hl"
            asset.write_bytes(assemble_live_asset(original, patch, directory))
            app_id = manifest["steamAppId"]
            self.process = subprocess.Popen(
                ["/usr/bin/arch", "-" + supported["architecture"], str(executable), str(asset)],
                cwd=self.game_directory,
                env={**os.environ, "SteamAppId": app_id, "SteamGameId": app_id},
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except BaseException:
            shutil.rmtree(directory)
            raise
        self.directory = directory
        self.sequence = 0
        self.run_id = None
        self.uncertain = False
        return self._waiting()

    def state(self):
        if self.process is None or self.process.poll() is not None:
            self.close()
            return {"phase": "stopped", "rows": []}
        if self.uncertain:
            raise _error("outcome_unknown", "unknownOutcome")
        return self._request(0, 0)

    def _waiting(self):
        return {"phase": "waiting", "pid": self.process.pid, "rows": []}

    def change(self, identifier, value):
        if not isinstance(identifier, str) or identifier not in EDITABLE:
            raise ValueError("Unknown Dead Cells live control.")
        index, field = EDITABLE[identifier]
        field.validate(value)
        self._require_ready()
        argument = round(value * DECIMAL_SCALE) if field.kind == "number" else int(value)
        result = self._request(index, argument)
        if identifier == "heroInfection" and not any(row["id"] == identifier for row in result["rows"]):
            raise _error("malaise_unavailable", "malaiseUnavailable")
        return result

    def spawn(self, item_id: str, level: int):
        if type(level) is not int or not 1 <= level <= 50:
            raise ValueError("Dead Cells equipment level must be between 1 and 50.")
        self._require_ready()
        receipt = self._request(SPAWN_EQUIPMENT, level, item_id.encode("ascii"))
        if receipt.get("spawnedItem") != item_id:
            raise _error("spawn_unavailable", "spawnUnavailable")
        return receipt

    def disable_effects(self):
        self._require_ready()
        return self._request(DISABLE_EFFECTS, 0)

    def _require_ready(self):
        if self.uncertain:
            raise _error("outcome_unknown", "unknownOutcome")
        if self.process is None or self.process.poll() is not None or self.run_id is None:
            raise _error("runtime_unavailable", "waitingForRun")

    def _request(self, operation: int, value: int, payload: bytes = b""):
        if self.directory is None or self.process is None:
            raise _error("runtime_unavailable", "waitingForRun")
        self.sequence += 1
        request = self.directory / "request"
        pending = self.directory / "pending"
        issued_run = self.run_id
        pending.write_bytes(REQUEST_HEADER.pack(self.sequence, operation, value, issued_run or 0) + payload)
        os.replace(pending, request)
        response = self.directory / "response"
        deadline = time.monotonic() + (REPLY_SECONDS if operation else STATE_REPLY_SECONDS)
        while time.monotonic() < deadline and self.process.poll() is None:
            try:
                numbers = response.read_text(encoding="ascii").split()
                if len(numbers) == len(FIELDS) + 4 and int(numbers[0]) == self.sequence:
                    observed_run = int(numbers[1])
                    rows = []
                    for field, raw in zip(FIELDS, numbers[2:]):
                        if field.name == "heroInfection" and raw == "-":
                            continue
                        if field.kind == "boolean":
                            value = {"true": True, "false": False}[raw]
                        elif field.kind == "number":
                            value = float(raw)
                            if not math.isfinite(value):
                                raise ValueError("Non-finite observation")
                        else:
                            value = int(raw)
                        rows.append({**field.row(field.name, value), "editable": field.name in EDITABLE})
                    item, level = numbers[-2], int(numbers[-1])
                    self.run_id = observed_run
                    if operation and issued_run != observed_run:
                        raise _error("stale_run", "staleRun")
                    return {
                        "phase": "ready", "pid": self.process.pid, "runId": observed_run, "rows": rows,
                        "spawnedItem": None if item == "-" else item,
                        "spawnedLevel": level if item != "-" else None,
                    }
            except (FileNotFoundError, UnicodeError, ValueError, KeyError):
                pass
            except OSError:
                if not operation:
                    raise
                break
            time.sleep(0.025)
        self.run_id = None
        if operation:
            self.uncertain = True
            raise _error("outcome_unknown", "unknownOutcome")
        return self._waiting() if self.process.poll() is None else {"phase": "stopped", "rows": []}

    def close(self):
        if self.directory is not None and (self.process is None or self.process.poll() is not None):
            shutil.rmtree(self.directory, ignore_errors=True)
        self.directory = None
        self.process = None
        self.run_id = None
