"""Matched SB calls via the Python shipped in the comparison App."""

import resource
import subprocess
import sys
import time

sys.path.insert(0, sys.argv[1])
import lldb  # noqa: E402

arch = sys.argv[2]
init = lldb.SBDebugger.InitializeWithErrorHandling()
if init.Fail():
    raise RuntimeError(str(init))
with subprocess.Popen(["./heartbeat"]) as child:
    try:
        debugger = lldb.SBDebugger.Create(False)
        debugger.SetAsync(True)
        settings = [
            "symbols.enable-external-lookup false",
            "target.preload-symbols " + ("true" if arch == "arm64" else "false"),
            "target.load-script-from-symbol-file false",
            "symbols.load-on-demand true",
            "script-lang none",
        ]
        if arch == "x86_64":
            settings.append("target.process.memory-cache-line-size 4096")
        for setting in settings:
            result = lldb.SBCommandReturnObject()
            debugger.GetCommandInterpreter().HandleCommand("settings set " + setting, result)
            if not result.Succeeded():
                raise RuntimeError(result.GetError())
        listener = debugger.GetListener()
        print("ready", int(sys.implementation.name == "cpython"), flush=True)
        for expected in sys.stdin:
            target = debugger.CreateTarget("")
            error = lldb.SBError()
            start = time.monotonic()
            process = target.AttachToProcessWithID(listener, child.pid, error)
            elapsed = time.monotonic() - start
            try:
                if error.Fail() or not process.IsValid():
                    raise RuntimeError(str(error))
                image = target.GetModuleAtIndex(0)
                match = (
                    process.GetProcessID() == child.pid
                    and image.GetUUIDString() == expected.strip()
                    and image.GetTriple().startswith(arch + "-")
                )
                modules = target.GetNumModules()
            finally:
                if process.IsValid() and process.Detach().Fail():
                    raise RuntimeError("release_failed")
                if not debugger.DeleteTarget(target):
                    raise RuntimeError("delete_target_failed")
            print(
                "released" if match else "incompatible",
                elapsed,
                modules,
                resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                flush=True,
            )
        lldb.SBDebugger.Destroy(debugger)
        lldb.SBDebugger.Terminate()
    finally:
        child.terminate()
