# Hades II on the bundled LLDB (#1238)

> **Historical record:** This evidence describes the retired bundled LLDB worker. The current Hades II product uses the Swift Direct Worker; the measurements below are retained as recorded.

When a build bundles the locally provisioned LLDB 23.1.7 ([provisioning](../../../hades/evidence/1263-rosetta-cache/README.md)), the Hades II worker runs on the App's Python with that binding and the active Xcode's debugserver. Builds without it keep the Xcode Python worker. The LLDB settings and the speculative prewarm are the same on both routes.

## Fixture measurements (2026-12-10)

Apple Silicon, macOS 27.0.1, Xcode 27.2 (`lldb-2103.0.34.407`), unified App built from this change. The owned arm64 fixture links 24 system frameworks at launch (1,192 loaded images), is ad-hoc signed with `get-task-allow`, and runs sandboxed with a temporary `HOME` while printing a 10 ms heartbeat. Each sample starts a fresh fixture and a fresh worker process running the App's packaged Hades II transport. The sample attaches with `AttachToProcessWithID`, checks the main image UUID and triple, and loads two probe dylibs with `SBProcess.LoadImage` through the standard native-image loader, which checks their slice UUIDs and ABI calls. The production detach then releases the fixture, and every cycle saw at least six heartbeats after it. A second attach from the same debugger and a fresh worker attaching to the same PID follow. There were four samples per row, in rotated order. Values are medians with ranges.

| Route | Prewarm (background) | Cold attach | Freeze (largest heartbeat gap) | Same PID, fresh worker | Same debugger, re-attach |
| --- | ---: | ---: | ---: | ---: | ---: |
| Xcode LLDB | — | 2.93 s (2.80–3.07) | 3.00 s (2.87–3.14) | 2.94 s (2.80–3.04) | 0.38 s (0.37–0.39) |
| Bundled LLDB 23.1.7 | — | 1.97 s (1.81–2.01) | 2.05 s (1.88–2.08) | 1.98 s (1.81–2.04) | 0.38 s (0.36–0.39) |
| Xcode LLDB | 2.55 s (2.40–2.67) | 0.42 s (0.41–0.44) | 0.49 s (0.48–0.51) | 2.88 s (2.70–2.95) | 0.37 s (0.36–0.41) |
| Bundled LLDB 23.1.7 | 1.44 s (1.40–1.55) | 0.38 s (0.37–0.40) | 0.46 s (0.44–0.47) | 1.93 s (1.86–2.01) | 0.37 s (0.35–0.39) |

The same-PID fresh worker did not prewarm. Starting the worker and importing LLDB took 0.37 s on the bundled route and 0.31 s with Xcode. This happens before attach and is not part of the freeze.

## Settings

Eager symbol preload stays on. Measured on the bundled route without it, attach took 0.44 s, but the first `LoadImage` took 7.95 s (7.92–8.07) and the freeze 8.40 s. The `__lldb_dlopen_wrapper` utility then resolves its symbols across every image. The faster no-preload result reported in #1238 used a diagnostic LLDB that also preferred Darwin's system libraries for that utility; the runtime provisioned for #1263 does not carry that change. `symbols.load-on-demand` made no measurable difference either way. The bundled build has no Bounds Safety instrumentation plugin, so there is nothing to disable.

The prewarm stays on both routes. On the bundled route it cuts the freeze from 2.05 s to 0.46 s, and it is ready about a second sooner than with Xcode.

The real game, Connect-to-ready, and the rendered App were not measured.
