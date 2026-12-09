"""Core native tool-path allowlist contract."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from module_contract_helpers import check_native_tool_paths  # noqa: E402

check_native_tool_paths({
    "Backend/debugger/lldb_python.py": {"check_output": ["/usr/bin/xcrun", "/usr/bin/xcrun"]},
    "Backend/debugger/lldb_time_warp.py": {"check_output": ["/usr/bin/xcrun"]},
})

core_time_warp = (ROOT / "Backend/core/process_time_warp.py").read_text(encoding="utf-8")
assert "/usr/bin/xcrun" not in core_time_warp, (
    "Core Process Time Warp must remain debugger-agnostic; concrete tool discovery belongs to the game/runtime driver"
)

print("native_tool_path_contract_ok")
