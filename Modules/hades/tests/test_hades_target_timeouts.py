"""Hades I subprocess calls carry finite timeouts and surface timeouts cleanly."""

import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapterContext  # noqa: E402
from core.module_manifest import GameModuleManifest  # noqa: E402
from core.target_probe import BoundedCommandTimeoutError  # noqa: E402
from games.hades.adapter import HadesAdapter  # noqa: E402
from games.hades.preferences import HadesPreferenceStore  # noqa: E402
from games.hades.recovery import process_identity  # noqa: E402

HADES_MANIFEST = GameModuleManifest.load(ROOT / "Modules/hades/module.json")

with tempfile.TemporaryDirectory(prefix="mgt-hades-timeouts-") as tmp:
    base = Path(tmp)
    context = GameAdapterContext.from_manifest(HADES_MANIFEST, home=base)
    adapter = HadesAdapter(context, preferences=HadesPreferenceStore(base / "prefs.json"))

    with patch("core.target_probe.subprocess.run", side_effect=subprocess.TimeoutExpired(["/bin/ps"], 2)):
        try:
            adapter.dispatch("connect", {}, "connect-timeout")
        except BoundedCommandTimeoutError as error:
            assert error.budget > 0
        else:
            raise AssertionError("Hades I process probe timeout was swallowed")

    with patch("core.target_probe.subprocess.run", side_effect=subprocess.TimeoutExpired(["/usr/bin/open"], 10)):
        try:
            adapter.dispatch("launch", {}, "launch-timeout")
        except BoundedCommandTimeoutError as error:
            assert error.budget == 10.0
        else:
            raise AssertionError("Hades I launch timeout was swallowed")

    with patch("core.target_probe.subprocess.run", side_effect=subprocess.TimeoutExpired(["/bin/ps"], 2)):
        try:
            process_identity(42)
        except BoundedCommandTimeoutError:
            pass
        else:
            raise AssertionError("Hades I recovery process_identity timeout was swallowed")

print("hades_target_timeouts_ok")
