# Isolated LLDB worker: attach-only pilot (#1369)

**Decision:** carry the C++ SB API forward for the debugger boundary. Keep both
shipping bindings in place. A separate executable can check a disposable
process's identity and release it using the existing optimized LLDB libraries
without loading a Python interpreter. The Python control and C++ probe had
similar attach times; the smaller worker starts sooner.

## Reproduce

Use a signed Apple Silicon App with the [provisioned debugger](../../../Modules/hades/evidence/1263-rosetta-cache/README.md),
the matching CMake build tree (including its source directory), Xcode and
Rosetta. The driver and comparison route use Python; the native archive does
not. From the repository root:

```sh
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" --samples 4 > samples.jsonl
```

The driver compares the original build's liblldb UUID with the packaged
library, checks the SDK version against the runtime owner, compiles and signs
the probe, zips it, removes the staging copy and extracts to another path.
It checks binary identities and signatures there, rejects missing and
mispaired binaries before launch, and inspects dependencies, runpaths and
undefined CPython symbols. No PID is accepted. Each worker starts its own
signed heartbeat child and takes an expected image UUID per input line.

Each session checks the child PID, UUID and architecture, detaches, reconnects
to the same process and then rejects a deliberately wrong UUID. Each result
requires six subsequent heartbeats. An extra worker per architecture is killed
**after release**; the supervisor then starts fresh workers and alternates
between C++ and the App's Python binding. No session touches a game or a save.

## Measurements

Apple Silicon, macOS 27.0.1, Xcode 27.2. Four fresh processes per cell, medians
in milliseconds except peak worker RSS (MiB). Ready is spawn to the worker
greeting. Cold and warm time the SB attach call with a new target on the
first and second request. Gap is the largest target-side interval around the
first request (10 ms nominal). Shutdown runs from input EOF to worker exit.
The same framework-linked fixture and LLDB settings are used for both bindings
within each architecture. Eager symbols are enabled on arm64, disabled on
Rosetta. Neither side prewarms or loads a game helper.

| Fixture | Binding | Ready | Cold | Gap | Warm | Shutdown | Peak RSS |
|---|---|---:|---:|---:|---:|---:|---:|
| arm64, 467 images | Python | 175 | 545 | 535 | 126 | 33 | 1051 |
| arm64, 467 images | C++ | 68 | 546 | 538 | 131 | 20 | 994 |
| Rosetta, 427 images | Python | 164 | 499 | 496 | 434 | 19 | 166 |
| Rosetta, 427 images | C++ | 66 | 496 | 494 | 439 | 9 | 109 |

The debugger subtree alone went from 300,486,237 to 295,917,513 bytes
including the 47,888-byte probe. Its ZIP was 92,544,735 bytes. The Python
runtime itself is outside that comparison. Toolchain and per-sample identities
and timings are emitted by the driver. Timing ownership stays with #1238 and
#1263; this measures binding overhead, not real-game Connect-to-ready.

## What still depends on Python

- The packaged binding's native extension is a symlink to the dynamic Python
  script plugin (141 undefined CPython entries on this build). The six
  remaining debugger libraries had none. The pilot omits the plugin and
  Python package but keeps Clang resources and license notices.
- The packaged `lldb-argdumper` still references the build machine's absolute
  LLVM/Clang paths and an absolute RPATH. It is not needed to attach to an
  existing child. Before supporting LLDB launch, relocate and re-sign it and
  prove launch from a moved build. This pilot does not remove it from the App.
- Both Hades manifests request `lldbPython`. The build checks Xcode Python,
  packaging stages an optional local debugger inside the Python tree, and
  verification expects Python sources. Ordinary CI and Release invoke the
  same build without provisioning that optional toolchain. Ship a single
  provenance-checked debugger payload independent of Python before cutover;
  compare the extracted local, CI and release artifacts. The active Xcode
  debugserver and Rosetta remain system dependencies.

## Consumer parity still needed

| Boundary | Existing behavior that must survive |
|---|---|
| Host and sidecar | Keep the Swift Host IPC separate from the debugger. The current bounded JSONL sidecar matches request IDs and carries state with results or errors; malformed or lost replies are terminal. The probe's UUID lines are test input only. |
| Identity and recovery | Bind a session to the exact process lifetime and supported image. Exercise replacement, stale responses, failed release and a crash during an operation. A worker restart alone cannot clear unknown outcomes, replay a mutation or retire pending cleanup. |
| Hades | The actual entry is the time-warp worker extending the game worker. Preserve bootstrap, matching receipt acknowledgement, speed reset on disconnect, EOF cleanup and tainted-process handling in the game adapter. |
| Hades II | Preserve the transport handshake, prewarm cancellation, bootstrap, separate time-warp calls and explicit cleanup state including pending resume. Keep initial attach loss distinct from an uncertain command. |
| Ordinary commands | Use the direct mailbox after bootstrap. Compare the adapters independently before a default switch. Test switching back between sessions with a pending receipt, not just the clean-session binding alternation above. |
