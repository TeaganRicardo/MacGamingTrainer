# mgt-portable: isolated
"""Compile the shipped Hades II resident and measure Lua 5.2 local headroom.

The unchanged production source must compile. A main-chunk probe prefixes
synthetic locals to measure reserve at the most constrained point in the
initializer. Additional probes inject synthetic locals into each named private
factory so each factory's independent Lua 5.2 local budget remains governed.
"""

from concurrent.futures import ThreadPoolExecutor
import os
import subprocess
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from lua_local_reserve import (
    discover_top_level_factories,
    inject_factory_locals,
    measure_local_reserve,
    require_minimum_reserve,
)
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
RUNTIME = ROOT / "Modules/hades2/runtime/hades.lua"
LUA = require_lua52("resident-runtime compile verification")
MINIMUM_LOCAL_RESERVE = 16

version_proc = subprocess.run(
    [LUA, "-e", "io.write(_VERSION)"],
    text=True,
    capture_output=True,
    timeout=30,
)
if version_proc.returncode != 0 or version_proc.stdout.strip() != "Lua 5.2":
    actual_version = (
        version_proc.stdout.strip()
        or version_proc.stderr.strip()
        or "no version output"
    )
    raise SystemExit(
        "resident-runtime compile verification requires Lua 5.2; "
        f"got {actual_version}"
    )


def compile_file(path: Path):
    command = f"local f,e=loadfile({str(path)!r}); if not f then error(e) end"
    return subprocess.run(
        [LUA, "-e", command],
        cwd=ROOT,
        text=True,
        capture_output=True,
        timeout=30,
    )


proc = compile_file(RUNTIME)
if proc.returncode != 0:
    print(proc.stdout)
    print(proc.stderr)
    raise SystemExit(proc.returncode)
print("hades2_runtime_compile_ok")

source = RUNTIME.read_text(encoding="utf-8")
factories = discover_top_level_factories(source)
RECOMMENDED_MAIN_CHUNK_RESERVE = 24
MINIMUM_FACTORY_RESERVE = 16

# Compile all binary-search probes through one Lua 5.2 process using `load`
# (the same Lua 5.2 parser and 200-local limit as `loadfile`) without spawning
# ~200 short-lived processes and rewriting the source file for every probe.
LUA_PROBE_DRIVER = (
    "while true do "
    "local n = io.read('*l'); if not n then break end; "
    "local len = tonumber(n); "
    "if not len or len < 0 then io.write('ERR:invalid probe length\\n'); io.flush(); break end; "
    "local chunk = len == 0 and '' or io.read(len); "
    "if not chunk or #chunk ~= len then io.write('ERR:truncated probe\\n'); io.flush(); break end; "
    "local fn, err = load(chunk, '@hades.lua', 't'); "
    "if fn then io.write('OK\\n') else io.write('ERR:' .. tostring(err):gsub('[\\r\\n]+', ' ') .. '\\n') end; "
    "io.flush(); "
    "end"
)

def measure_batch(scopes: list[tuple[str, object]]) -> list[tuple[str, int]]:
    probe_proc = subprocess.Popen(
        [LUA, "-e", LUA_PROBE_DRIVER],
        cwd=ROOT,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert probe_proc.stdin is not None and probe_proc.stdout is not None and probe_proc.stderr is not None

    def compiles(probe_source: str) -> bool:
        payload = probe_source.encode("utf-8")
        probe_proc.stdin.write(f"{len(payload)}\n".encode("ascii"))
        probe_proc.stdin.write(payload)
        probe_proc.stdin.flush()
        reply = probe_proc.stdout.readline().decode("utf-8", errors="replace").rstrip("\r\n")
        if reply == "OK":
            return True
        if reply.startswith("ERR:"):
            detail = reply[4:]
            if "too many local variables (limit is 200)" in detail:
                return False
            raise SystemExit(
                "Lua 5.2 local-reserve probe failed for an unexpected reason:\n"
                + detail
            )
        stderr_text = probe_proc.stderr.read().decode("utf-8", errors="replace")
        raise SystemExit(
            "Lua 5.2 local-reserve probe driver exited unexpectedly:\n"
            + (reply or stderr_text or "no output")
        )

    try:
        return [
            (
                name,
                measure_local_reserve(
                    (lambda declarations: declarations + source)
                    if scope is None
                    else (lambda declarations, target=scope: inject_factory_locals(source, target, declarations)),
                    compiles,
                    "main_chunk" if scope is None else f"factory_{name}",
                ),
            )
            for name, scope in scopes
        ]
    finally:
        try:
            probe_proc.stdin.close()
        except OSError:
            pass
        try:
            probe_proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            probe_proc.kill()
            probe_proc.wait()
        if probe_proc.returncode not in (0, None):
            err_out = probe_proc.stderr.read().decode("utf-8", errors="replace")
            raise SystemExit(f"Lua 5.2 local-reserve probe driver failed ({probe_proc.returncode}): {err_out}")


all_scopes: list[tuple[str, object]] = [("__main__", None), *((factory.name, factory) for factory in factories)]
worker_count = min(4, len(all_scopes), os.cpu_count() or 1)
batches = [all_scopes[index::worker_count] for index in range(worker_count)]
measured: dict[str, int] = {}
with ThreadPoolExecutor(max_workers=worker_count) as pool:
    for batch_results in pool.map(measure_batch, batches):
        measured.update(batch_results)

main_available = measured["__main__"]
factory_available = {factory.name: measured[factory.name] for factory in factories}

try:
    require_minimum_reserve("main chunk", main_available, MINIMUM_LOCAL_RESERVE)
    for scope_name, available in factory_available.items():
        require_minimum_reserve(scope_name, available, MINIMUM_FACTORY_RESERVE)
except ValueError as error:
    raise SystemExit(str(error))

if main_available < RECOMMENDED_MAIN_CHUNK_RESERVE:
    print(
        f"hades2_runtime_local_headroom_warning available={main_available} "
        f"recommended={RECOMMENDED_MAIN_CHUNK_RESERVE} minimum={MINIMUM_LOCAL_RESERVE}"
    )
else:
    print(
        f"hades2_runtime_local_headroom_ok available={main_available} "
        f"minimum={MINIMUM_LOCAL_RESERVE} recommended={RECOMMENDED_MAIN_CHUNK_RESERVE}"
    )
for scope_name, available in factory_available.items():
    print(
        f"hades2_runtime_factory_local_headroom_ok scope={scope_name} "
        f"available={available} required={MINIMUM_FACTORY_RESERVE}"
    )
