# Hades runtime packaging evidence (#1524)

[Source snapshot](https://github.com/TeaganRicardo/MacGamingTrainer/tree/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc) · 2026-12-13 · **Packaging audit made before the candidate existed.** No signed Direct build or clean runtime Mac was tested. Removing the full Xcode runtime dependency is sufficient benefit; report any performance regression separately.

## What the existing checks establish

- [Selection](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/product_support.py#L184-L210): `hades` builds a diagnostic App using the build host architecture unless specified. `all` builds the arm64 product with Hades II, Hades and Dead Cells. The Hades game architecture (x86_64) does not determine the Host architecture. Both selections currently request LLDB Python.
- [Staging](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/package_app.py#L241-L273): the shared debugger package is included when **any** selected module requests it. In a Linux in-memory comparison, clearing only Hades’s requirement removed that shared dependency from the Hades-only plan but not the unified one (Hades II still requests it). Both plans still included Hades’s Python backend. An isolated import of `games.hades.adapter` succeeded normally and failed with `ModuleNotFoundError` when the debugger package was simulated absent: [adapter.py:18](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/adapter.py#L18) imports [config.py:21](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/config.py#L21) before Connect. A unified-only check can therefore hide a standalone startup failure. This was not an archive run.
- [Host startup](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/TrainerBackendSession.swift#L485-L499) resolves `Backend/core/server.py` and [defaults to bundled Python](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/BackendProcess.swift#L72-L80). A development worker swap does not establish packaged selection. [Python diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/diagnostics.py#L121-L129) report LLDB, its Python binding and Rosetta separately; [detached Swift diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/worker/HadesDetachedDiagnostics.swift#L53) mark all three unavailable. Neither demonstrates Direct readiness.
- [CI](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/build2-macos.yml#L95-L104) and [Release](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/release.yml#L56-L60) archive the unified product. Diagnostic build verification is not an extracted Hades-only ZIP run. [Archive verification](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/verify_module_build.py#L353-L395) checks a fresh extraction and signature. Its optional trusted-local `--probe-local-workers` runs only the extracted Python server’s hello and shutdown. It cannot identify a Direct connection or prove a Swift worker was selected. The verifier itself uses build tools; do not treat those as player requirements.

## Owned Rosetta process (#1489, #1492)

2026-12-14 · Apple silicon, macOS 27.0 · an owned Intel process, **not the game**. The ordinary Hades Swift worker makes the first connection itself, through the `debugserver` that macOS installs with Rosetta (`/Library/Apple/usr/libexec/oah/debugserver`). Neither LLDB, Python, Xcode nor Command Line Tools is loaded. The worker runs the connection in a short-lived copy of itself, so nothing else is packaged.

| Optimized worker, 150 new processes | Median | p95 | Max |
| --- | --- | --- | --- |
| Connect to first acknowledged status | 397 ms | 406 ms | 971 ms |
| Process stopped, summed over its missed frames | 313 ms | 318 ms | 332 ms |

Another 150 attach, call and release cycles in one process took 363 ms (median). None of the 300 failed, hung or ended the process. Reconnecting uses the mailbox already in the process and does not attach: 18 ms in the same worker and 21 ms in a new one (debug build, three runs). Xcode's LLDB with the shipping settings needed 17.0–17.6 s for an equivalent first connection to a similar process. A real game loads more images, so its times will differ.

`test_hades_direct_session.py` keeps these outcomes fixed:

- Missing `debugserver`, an update function that doesn't match the verified build, no frame within 3 s, and a library that declines all release the process without a mailbox and leave no recovery record. A library that declines stays loaded but inactive. The image UUID is checked too, but no case here covers a wrong one.
- A signal the process handles while attached reaches it once, and the connection continues.
- A call that never returns is interrupted after 8 s. A worker killed while attached still releases the process. Both stay unknown: that process is never attached again, and a restarted one connects normally.
- If the library itself faults, Rosetta ends the process once the debugger lets it go. Xcode's LLDB has the same result, so this is not specific to Direct.
- Never signal `debugserver`. Killing it while attached kills the process; closing its socket releases it.

Known limits, found by forcing them on the same kind of process: a signal still pending at the moment of release can end it (about half the runs under a 200 Hz signal timer), and so can a frame that lands within about a millisecond of the 3 s limit. The second is reported as unknown.

Still unverified: the real game, whether it uses signal timers, Game Mode, a Mac without Xcode or Command Line Tools, whether macOS asks for permission on a Mac that never debugged anything, and the signed App.

## Evidence still missing

On the **build Mac**, record revision, OS, SDK, architecture, signing identity, package inventory, archive bytes and SHA-256 for each selection. Preserve a known-good prior release. On a separate **runtime Mac**, record OS, architecture, available tools and Rosetta independently. Use the same signed archive for each selection across environments, relocated outside the checkout. Report a re-signed smoke copy separately from the unchanged artifact.

| Runtime without full Xcode | Rosetta | Hades-only | Unified with another context |
| --- | --- | --- | --- |
| CLT only | Available | Unverified | Unverified |
| CLT only | Absent | Unverified | Unverified |
| Neither Xcode nor CLT | Available | Unverified | Unverified |
| Neither Xcode nor CLT | Absent | Unverified | Unverified |

Use only disposable, owned fixtures and isolated data. For each available cell:

1. Record what the launched App actually selects. Distinguish packaged files from dependencies loaded by Hades. Account for sibling-only dependencies separately. Check for LLDB, its binding, LLVM, Xcode Python and build-machine paths. Bundled Python for an unmigrated worker is a separate question from Xcode independence.
2. With prerequisites present, record first verified ready, reconnect and clean shutdown. Separate fixture-observed pause from client elapsed time. Include memory, sample counts and failures. With missing prerequisites, capture the actionable Hades-specific result and confirm offline access and the unrelated context still work.
3. Keep interrupted runs separate. End the session before returning to the known-good version. Verify unresolved outcomes remain unresolved for the same owner and that no command is replayed or retried through another route. Record the prior release identity and recovery result.

Unavailable environments remain unverified. No real-game acceptance or default switch is implied.
