# Hades II Save Editor: F16 source separation

Scope: the Hades II Host model portion of [#2121, F16](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2121). This is a preparatory refactor, not [#2116](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2116)'s shared Save Editor or [#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077)'s Stage 1 boundary proof.

## Current separation

- `Hades2SaveEditorTypes.swift`: document, path, row, action, receipt, coverage and draft values.
- `Hades2SaveInvestigationDetail.swift`: narrative condition, source, evidence and detail values.
- `Hades2SaveEditorWire.swift`: the existing summary, row, review and verified Apply-receipt decoding rules, without observable document state.
- `Hades2SaveEditorModel.swift`: one MainActor observable owner for selection, navigation, draft lifetime, request admission and receipt application. It applies decoded summaries/reviews in the same order as before. No observable setters or lifecycle state were moved to a wider access scope.

The model is 1,250 lines rather than 1,933. No command, payload, recovery gate, search timing, view, Worker, Save codec or live runtime changed. The decoder is an internal translation of today's Hades II replies, not a versioned pack schema.

## Remaining work and ownership

| Responsibility still in the Host model | Next owner / decision |
| --- | --- |
| Inventory, source/target selection, close requests, discard prompts and workspace handoff | Move shared lifecycle/chrome to Core through #2116; preserve private draft ownership and the existing accepted-reply/close-revision rules. |
| Repair selection, preview, one-use confirmation, receipt/unknown-result handling | #2116 should own this once for Core. Hades II still gates selection on busy/recovery state, while Hades I also blocks pending edits; that behavior difference is deliberately not changed here. |
| Domain/scope selection, accepted page scope, search debounce and query/detail retirement | Stage 1 should separate Core interaction state from game-dependent Worker queries. Preserve the accepted workspace/baseline and stale-page checks before changing pagination or search behavior. |
| Typed text, Lua-tagged values, membership drafts and draft reconciliation | Core owns unsubmitted text/focus/draft lifetime. The Stage 1 proof must determine the bounded native representation for Hades II's advanced values, nested paths and narrative evidence instead of making opaque game UI part of a pack. Worker rules still determine legal edits. |
| Stage, unstage, review, cancel, Apply and receipt application | Core shares request admission and presentation over `TrainerStructuredSaveEditorClient`; Worker remains authoritative for validated operations, effects, preview, commit and recovery. Prove the distinct source/target and typed-edit journey before versioning any pack contract. |

Do not split this remaining state into cross-file model extensions by widening private setters merely to reduce line count. The next meaningful separation is the shared Core lifecycle/recovery in #2116 followed by the #2077 Stage 1 end-to-end proof; decide any remaining Hades II-specific presentation gap explicitly. F16's other findings (large Hades II resident script and Dead Cells native/tooling files) remain separate. The Worker source-only follow-up below separates its existing reader class, not its behavior or dispatch design.

## Verification of this refactor

On Linux with Swift 6.2.3: all four Swift files parsed; the existing module contract and six existing offline Save contract groups passed. The native fixture source layout included all four split files. Separately compiled the actual decoder/value declarations and their portable Core dependencies with targeted strict concurrency and warnings-as-errors, then compared legacy and new decoding of synthetic existing fixture replies plus malformed cases (11 summaries, 9 entries, 8 reviews, 8 receipts), including nested narrative decoding. No additional routine CI entry was added. The full native macOS model/UI and player journeys remain the applicable hosted verification; Linux checks do not prove SwiftUI or real-game behavior.

## Mechanical Worker follow-up

`Hades2SnapshotReader` is now in `worker/Hades2SnapshotReader.swift`. The two files' original declarations can be rejoined byte-for-byte (apart from duplicating the two imports for the new file): the original Worker source was 80,481 bytes, and its 1,575 lines are now 1,089 Worker lines plus 488 reader lines. Adapter identity, dispatch and the reader's observation/receipt/recovery and transport interfaces are unchanged. No state or access modifier, command, live path, or native code changed.

The indexed Worker compiler source selection includes each file once, and existing source-content cache inputs include the newly indexed path. Both files parse on Swift 6.2.3; the existing portable observation/receipt/text test (3 XCTest methods; 29 observations/catalog/page cases plus label and error cases) and module contract passed. These are pure contract checks; they do not build or launch the actual game Worker, exercise a real game, or replace hosted macOS Worker/Host tests. The remaining 1,089-line dispatch owner, resident Lua and Dead Cells files are not completed by this move.
