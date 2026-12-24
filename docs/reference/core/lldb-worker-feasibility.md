# Isolated LLDB worker: attach-only pilot (#1369)

> **Historical record:** The Python/LLDB worker pilot scripts referenced below (`Tools/bundled_lldb_runtime.py`, `Tools/native_lldb_candidate.py`, `tests/fixtures/lldb_worker/{baseline,measure,survival}.py`, and `Modules/hades2/tests/fixtures/speed_worker.py`) have been retired and removed (#1728 / #1944 / #1946). The remaining obsolete C++ sidecar, fixtures and CMake toolchain were subsequently removed (#2121, F2). The reproduction commands are historical and refer to [the recorded checkout](https://github.com/TeaganRicardo/MacGamingTrainer/tree/01d781bf589d1fc9a7b8df81bb32231f38a47cf1).

**Decision:** use a separate Python-disabled build of the optimized LLDB for
native debugger work. Keep both shipping bindings until consumer parity.
Removing the plugin alone failed: the original C++ control mapped
`libpython3.15.dylib` on both architectures despite an empty Python search
environment and a debugger archive containing no Python package.

LLDB's `source/API/SystemInitializerFull.cpp` calls the runtime loader during
initialization, before the worker can select `script-lang none`. The loader
in `source/Host/common/PythonRuntimeLoader.cpp` can open the build machine's
interpreter library directly. It leaves no ordinary Mach-O link to Python.

## Reproduce

For a clean rebuild, use the [Apple Silicon dependency environment](../../../Modules/hades/evidence/1263-rosetta-cache/README.md#provision-once-on-apple-silicon)
for both LLDB builds and every dependency prefix. Re-export it in this shell
if you left that environment to build the App. A prebuilt library retains its
own deployment target regardless of the worker's compiler flags.

Use a signed Apple Silicon App with the [provisioned debugger](../../../Modules/hades/evidence/1263-rosetta-cache/README.md),
its matching CMake build tree and patched sources, Xcode and Rosetta. The
driver and original control use Python. Build a second `liblldb` in a clean
directory using the same patched source tree, dependency prefixes and compiler
as the first build. For a deployment candidate, build **all** dependencies
(including LLVM and Clang) and the matching App debugger at the product
target first. Lowering just the probe's target cannot lower a library's
minimum. With the variables in the provisioning instructions:

```sh
minimum=$(python3.15 -c 'import json; print(json.load(open("app.json"))["minimumMacOS"])')
cmake -G Ninja -S "$LLVM_SOURCE/lldb" -B "$NATIVE_BUILD" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum" \
  -DLLVM_DIR="$DEPS/llvm/lib/cmake/llvm" -DClang_DIR="$DEPS/llvm/lib/cmake/clang" \
  -DCMAKE_PREFIX_PATH="$DEPS/zstd;$DEPS/z3;$DEPS/xz" \
  -DLLVM_LINK_LLVM_DYLIB=ON -DCLANG_LINK_CLANG_DYLIB=ON \
  -DLLDB_ENABLE_PYTHON=OFF -DLLDB_ENABLE_SWIG=OFF -DLLDB_ENABLE_DYNAMIC_SCRIPTINTERPRETERS=OFF \
  -DLLDB_ENABLE_BOUNDS_SAFETY_RUNTIME=OFF -DLLDB_INCLUDE_TESTS=OFF \
  -DLLDB_ENABLE_LIBEDIT=OFF -DLLDB_ENABLE_CURSES=OFF -DLLDB_ENABLE_LUA=OFF
cmake --build "$NATIVE_BUILD" --target liblldb --parallel 2
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" --samples 1 > control.jsonl
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" \
  --native-build "$NATIVE_BUILD" --samples 4 > samples.jsonl
```

Both runs verify the App and original library's build UUID. Only the second
substitutes the relocated and re-signed library, retaining the packaged LLVM,
Clang, compression and solver dependencies. The driver zips the signed probe
and libraries, deletes the staging copy and extracts to another path. It checks
signatures, SHA-256 identities, dependency paths, runpaths and undefined
CPython symbols. The local digest preflight rejects absent files and swapped
worker/library identities before launch.

The probe calls `InitializeWithErrorHandling` and checks its own mapped images
at initialization, after debugger creation, during each attach and after each
detach. The Python-disabled candidate rejects the runtime loader symbol and
any observed Python mapping. The driver sets scratch homes and passes no
Python environment to either route.

In the timing runs each worker starts its own signed heartbeat child. It receives only an
expected image UUID, never a PID. It checks the child PID, UUID and architecture,
detaches, reconnects to the same process and then rejects a deliberately wrong
UUID. Each result requires six subsequent heartbeats. One extra C++ worker per
architecture is killed **after release**. The supervisor then starts fresh
workers, alternating between C++ and the App's Python binding.

## Same-target survival

```sh
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" \
  --native-build "$NATIVE_BUILD" --survival
```

Here the supervisor owns the signed heartbeat, not the debugger. The C++
probe finds that one sibling by its exact executable path in the private
fixture directory. The supervisor verifies the PID and a stopped 10 ms
heartbeat before killing the worker either at that stop or after confirmed
detach. Each case requires six new ticks **before** the original packaged
Python binding observes the same target, checks its image and detaches,
then six more. The unreaped child and Core process-start identity must match
throughout. No resume signal, mutation or receipt replay is sent.

On the same test Mac both interruption points passed on arm64 and Rosetta.
This checks OS release and read-only reattachment. The adapter still owns
the result of any interrupted mutation and may not infer it from liveness.

## Measurements

Apple Silicon, macOS 27.0.1, Xcode 27.2. Four fresh processes per cell, medians
in milliseconds except peak worker RSS (MiB). Ready is spawn to the worker
greeting. Cold and warm time the SB attach call with a new target on the
first and second request. Gap is the largest target-side interval around the
first request (10 ms nominal). Shutdown runs from input EOF to worker exit.
The same framework-linked fixture and LLDB settings are used within each
architecture. Eager symbols are enabled on arm64, disabled on Rosetta.
Neither side prewarms or loads a game helper.

| Fixture | Binding | Ready | Cold | Gap | Warm | Shutdown | Peak RSS |
|---|---|---:|---:|---:|---:|---:|---:|
| arm64, 467 images | Python | 171.5 | 555.8 | 549.9 | 126.6 | 27.2 | 1053.2 |
| arm64, 467 images | C++ / Python off | 61.0 | 524.6 | 522.1 | 131.5 | 17.4 | 995.5 |
| Rosetta, 427 images | Python | 164.5 | 507.2 | 504.7 | 428.4 | 18.7 | 166.4 |
| Rosetta, 427 images | C++ / Python off | 62.7 | 496.6 | 494.9 | 433.8 | 8.9 | 106.0 |

The new C++ worker ran without a mapped Python image on both architectures.
Its debugger subtree was 295,756,665 bytes including the 48,336-byte probe,
versus 300,486,237 bytes originally. Its ZIP was 92,502,797 bytes. The App's
Python runtime itself is outside that comparison. The binding-only C++
control measured earlier with the original LLDB had median cold times of
546 ms (arm64) and 496 ms (Rosetta), with Python still loaded. The evidence
supports a worker startup and RSS reduction, not a real-game Connect-to-ready
claim. Attach performance stays with #1238 and #1263.

## What still depends on Python

- The original binding's native extension is a symlink to the dynamic Python
  script plugin (141 undefined CPython entries on this build). The six
  remaining debugger libraries had none, yet the original LLDB still loaded
  Python dynamically. The pilot omits the plugin and Python package and uses
  the separate Python-disabled library. Retain the original toolchain for
  consumers that still use the Python binding.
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

## Sidecar boundary: file discovery before process ownership

The first integration uses Hades II because its existing client already has
a read-only prewarm request. The C++ worker accepts the selected image
architecture and UUID at startup. It uses the same sequential JSONL request
IDs, result/error envelope, release state and 8 MiB line bound as
`core.sidecar`. File-only mode has no process owner. No Host IPC changes or
additional intermediary are needed.

Run with the same App and SDKs as above, including the LLVM headers matching
the packaged LLVM image:

```sh
python3.15 -B Modules/hades2/tests/fixtures/prewarm_worker.py \
  "$APP" "$LLDB_BUILD" --native-build "$NATIVE_BUILD"
```

The moved signed worker passed the existing `_LLDBWorkerClient` handshake,
parsed an owned signed arm64 file with a non-ASCII path once, and rejected a
missing file, wrong architecture and wrong UUID. The test also exercised an
exact-limit frame, oversized line followed by valid input, malformed JSON,
unsupported requests, EOF and explicit shutdown. After killing an idle
native worker, a fresh session parsed the fixture with the original App's
Python binding and the unmodified module worker. The session switch is
explicit; it never retries a failed command.

### Read-only attach through the Hades II client

Add `--attach` to the preceding command. Only the test executable supplies an
entry point. It selects the signed arm64 heartbeat among its supervisor's
children by executable path and Core UTC start time. It retains the kernel
start microseconds as well. A v1 `transport.attach` PID can only refer to
that owner. No request accepts an address, expression or script.

The same prewarmed worker attaches, verifies the lifetime, architecture,
UUID and mapped Mach-O header, and resumes before replying. The supervisor
checks the original start time and new ticks while attached and after release.
macOS can transfer wait ownership to debugserver during tracing. The test
uses an open supervisor pipe, not the target's current parent PID, to
control its lifetime.

The signed, re-extracted worker passed reuse, detach and reattach, explicit
close, EOF, stale identity, wrong UUID and architecture, target exit during
cleanup, and rejection of a replacement until a fresh session. EOF released
the target but the client correctly reported an unconfirmed release when
it received no receipt. In a separate session the packaged Python worker
attached, rejected the non-game image as incompatible and released it.
The tiny fixture's three prewarmed LLDB attaches took 261, 72 and 88 ms
in the recorded run. These times exclude game initialization.

### Already-resident mailbox handoff

Add `--handoff` to the fixture command, optionally alongside `--attach`.
The signed heartbeat opens its own fixed test helper before its first tick.
The Hades II v1 client calls `transport.bootstrap_mailbox` with the selected
PID, Core process identity and socket path. The worker verifies the exact
lifetime and executable, the mapped helper path, UUID and architecture, and
the presence of the expected socket. It detaches and rechecks the lifetime
before replying. Both attach methods reject floating-point PIDs, including
integral values. A different owner or endpoint fails before attach. A
wrong helper UUID, missing socket, or on-disk helper and socket without a
mapped helper fails at the stop and releases the original heartbeat.

The supervisor waits for the C++ worker to exit before starting the Swift
Reference worker with the Core mailbox test adapter. Swift verifies the
peer and both image identities. Two identical requests produce one mutation
and a count of one. A second Swift process exits after receiving completion
but before acknowledging it. The next process gets `restartRequired` on the
same heartbeat; the complete consumer trace is `mutation:1`, `count:1`,
`mutation:2`. The supervisor checks the original start and new ticks between
sessions. This covers the resident path only; the fixture supplies no
cold helper loader or product route.

### Hades II direct Time Warp

```sh
python3.15 -B Modules/hades2/tests/fixtures/speed_worker.py \
  "$APP" "$LLDB_BUILD" --native-build "$NATIVE_BUILD"
```

The owned heartbeat opens the signed App's Core Time Warp helper and its
own consumer before the first tick. The consumer uses the same control
receiver as the game module. The C++ worker rejects a wrong Time Warp
UUID, verifies both resident paths and images, detaches and exits before
the supervisor starts the Swift client. The test adapter binds the
heartbeat's actual executable and PID/start to a session. Each control
checks the session and process start again.

On the signed, relocated arm64 fixture, one lease carried seven controls
from the same Swift worker. Each payload was a native Double and 16 UUID
bytes. The observed monotonic clock ratios were 1× → 2× → 1×; both EOF
after a second 2× set and explicit disconnect in a separate session reset
to 1×. A repeated request ID produced one set. Wrong owner, absent socket,
retired session and mismatched helper did not change the clock.

Hades II returns control readback immediately, with no separate speed ACK.
After either a mismatched readback or a response delayed past the socket
deadline, the clock ran at 2×. Each consumer recorded exactly one set.
The Swift journal retained the unknown mutation, blocked a fresh client
on the same process and allowed a new heartbeat to start at 1×. This
covers direct controls on an existing lease; the product adapter and
cold bootstrap remain separate work.

### Consumer handoff

- **Hades II** (`transport_client.py`, `lldb_worker.py`): the fixture exercises
  `hello`, `transport.prewarm`, read-only `transport.attach`, `transport.alive`,
  `transport.detach` and `transport.close`. The client checks only the
  protocol version. Keep product selection unchanged until native query
  preparation, game symbol verification and all consumer operations work.
- The remaining Hades II calls are
  cold `transport.bootstrap_mailbox`, `transport.set_tainted`, `transport.execute`,
  `transport.acknowledge_result`, and `time_warp.{configure,current_speed,set_speed,reset}`.
  An initial lost attach can be retried only on an explicit later connection.
  Lost bootstrap, execute, set-speed or reset replies can mean unknown
  outcomes. The client quarantines unconfirmed release; a cleared PID alone
  is insufficient while cleanup or OS resume is pending.
- **Hades** (`client.py`, `direct_mailbox.py`, `time_warp_worker.py`):
  there is no prewarm or hello. The temporary worker handles
  `bootstrap_mailbox(pid, executable, socketPath)` and returns
  `{"bootstrapped":true}`. The legacy worker also handles `connect`, `status`,
  `disconnect`, `acknowledge_result`, both `time_warp.{current_speed,set_speed}`
  and all `schema.MUTATING_COMMANDS`. Keep that command vocabulary, durable
  intent, exact acknowledgement sequence/method/ID and speed reset on
  disconnect or EOF in the adapter. Even a status call can mutate state.
- **Shared destination**: keep the #1365 Swift backend as the Host's only
  peer. The adapter owns the process-lifetime journal and #1368 endpoint.
  Establish the supported running image and exact process start independently
  of file prewarm. Require debugger release before installing a direct slot;
  keep normal operations on the mailbox. A fresh worker cannot clear an
  unknown receipt on a surviving process.

### Provisioning decision before distribution

The fixture SDK is not a release artifact. On the tested macOS 27.0.1 Mac,
`vtool -show-build` reported minimum OS 27.2 for LLVM and Clang, 27.0 for
LLDB, zstd, z3 and xz, versus 26.0 in the tested App manifest. Successful
local execution does not establish the lower deployment target.

To check a candidate without running a debugger or heartbeat, use:

```sh
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" \
  --native-build "$NATIVE_BUILD" --check-deployment
```

This links the probe for the minimum in `app.json`, then reads the actual
macOS load command on the worker and each debugger library after extraction.
The final JSON line lists the required versions and all images newer than the
product target. A non-empty list fails the check; rebuild those dependencies
at the declared target. Passing only verifies this deployment constraint,
not release provenance, runtime compatibility or either game connection.
Ordinary timing runs still allow local-only toolchains.

Build the payload once per SDK revision, outside normal PR jobs. Pin the
source archives and hashes for every dependency, the two patch digests,
compiler/SDK, architecture, CMake options and deployment target from
`app.json`. Build the dependency closure at that target, including LLVM
and Clang. Pair the generated headers with the matching signed runtime
images, licenses and a file-hash inventory. Keep this payload separate from
the Python-enabled debugger until the last binding consumer migrates.

Use one archive digest and staging path for local builds, CI and Release.
Verify the digest before extraction, compare each image's minimum OS,
architecture and identity, and run the moved signed archive probe against
the exact staged libraries. A build explicitly requesting that payload
should report a missing or mismatched archive before packaging. No workflow,
product default or deployment target changes in this slice.

## Retain one checked pilot for comparison (#1486)

The [source lock](../../../Modules/hades/evidence/1263-rosetta-cache/native_lldb_sources.json) names upstream release
assets, their published SHA-256 values, the two patch files and the exact
notices from those archives. Obtain the four **release assets**, not GitHub's
automatic source snapshots. Keep their basenames in `$ARCHIVES`. No tool
downloads, executes or patches upstream sources for you.

```sh
python3.15 -B Tools/native_lldb_candidate.py sources "$ARCHIVES"
export CC="$(xcrun --find clang)" CXX="$(xcrun --find clang++)"
```

Use those sources in the clean Apple Silicon builds above. Use the selected
Xcode for every prefix and set the compilers **before** the first configure.
Keep the original LLVM tree, with the Clang license and both LLDB patches.
After rebuilding the App and the Python-disabled library, choose a **new**
output directory under an existing parent:

```sh
python3.15 -B tests/fixtures/lldb_worker/measure.py "$APP" "$LLDB_BUILD" \
  --native-build "$NATIVE_BUILD" --check-deployment \
  --source-archives "$ARCHIVES" --export-candidate "$CANDIDATE"
```

Only this export adds Clang's own notice to the pilot. The original ZIP
and `candidate.json` are retained after extraction, signature, dependency
and deployment checks. The receipt binds the input lock, worker source,
toolchain file, current compiler and SDK build, native CMake cache digest,
each linked image's SHA-256, minimum OS and SDK, and the ZIP digest. Compare
the printed `receiptSHA256` out of band and pin it independently of the
download. Do not regenerate it from a candidate received for inspection.

Use one selection command in a local, CI or release **qualification** checkout:

```sh
python3.15 -B Tools/native_lldb_candidate.py select "$CANDIDATE" \
  --receipt-sha256 "$REVIEWED_RECEIPT_SHA256"
```

This prints only the path to the matching ZIP, before extraction. A mismatch
is an error, not an invitation to select the local Python build. No automated
job or product build requests this candidate. This is the fixture worker,
not a shipping executable. A source lock identifies the required inputs;
it does not prove a prebuilt dependency came from them. Keep clean build
logs for every prefix. The actual signed, relocated Apple Silicon and
Rosetta runs, on the product floor and without a development prefix, remain
required. An archive digest does not replace signature or runtime checks.
