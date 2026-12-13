# Hades runtime packaging evidence (#1524)

[Source snapshot](https://github.com/TeaganRicardo/MacGamingTrainer/tree/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc) · 2026-12-13 · **Pre-candidate audit only.** No signed Direct build or clean runtime Mac was tested. [#1492](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1492) supplies the candidate. Removing the full Xcode runtime dependency is sufficient benefit; report any performance regression separately.

## What the existing checks establish

- [Selection](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/product_support.py#L184-L210): `hades` builds a diagnostic App using the build host architecture unless specified. `all` builds the arm64 product with Hades II, Hades and Dead Cells. The Hades game architecture (x86_64) does not determine the Host architecture. Both selections currently request LLDB Python.
- [Staging](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/package_app.py#L241-L273): the shared debugger package is included when **any** selected module requests it. In a Linux in-memory comparison, clearing only Hades’s requirement removed that shared dependency from the Hades-only plan but not the unified one (Hades II still requests it). Both plans still included Hades’s Python backend. An isolated import of `games.hades.adapter` succeeded normally and failed with `ModuleNotFoundError` when the debugger package was simulated absent: [adapter.py:18](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/adapter.py#L18) imports [config.py:21](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/config.py#L21) before Connect. A unified-only check can therefore hide a standalone startup failure. This was not an archive run.
- [Host startup](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/TrainerBackendSession.swift#L485-L499) resolves `Backend/core/server.py` and [defaults to bundled Python](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/BackendProcess.swift#L72-L80). A development worker swap does not establish packaged selection. [Python diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/diagnostics.py#L121-L129) report LLDB, its Python binding and Rosetta separately; [detached Swift diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/worker/HadesDetachedDiagnostics.swift#L53) mark all three unavailable. Neither demonstrates Direct readiness.
- [CI](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/build2-macos.yml#L95-L104) and [Release](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/release.yml#L56-L60) archive the unified product. Diagnostic build verification is not an extracted Hades-only ZIP run. [Archive verification](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/verify_module_build.py#L353-L395) checks a fresh extraction and signature. Its optional trusted-local `--probe-local-workers` runs only the extracted Python server’s hello and shutdown. It cannot identify a Direct connection or prove a Swift worker was selected. The verifier itself uses build tools; do not treat those as player requirements.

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
