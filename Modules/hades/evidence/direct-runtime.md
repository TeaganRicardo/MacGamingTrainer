# Hades runtime packaging evidence (#1524)

[Source snapshot](https://github.com/TeaganRicardo/MacGamingTrainer/tree/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc) · 2026-12-13 · **Packaging audit made before the candidate existed.** No signed Direct build or clean runtime Mac was tested. Removing the full Xcode runtime dependency is sufficient benefit; report any performance regression separately.

## What the existing checks establish

- [Selection](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/product_support.py#L184-L210): `hades` builds a diagnostic App using the build host architecture unless specified. `all` builds the arm64 product with Hades II, Hades and Dead Cells. The Hades game architecture (x86_64) does not determine the Host architecture. Both selections requested LLDB Python in this pre-cutover snapshot.
- [Staging](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/package_app.py#L241-L273): the shared debugger package is included when **any** selected module requests it. In a Linux in-memory comparison, clearing only Hades’s requirement removed that shared dependency from the Hades-only plan but not the unified one (Hades II still requests it). Both plans still included Hades’s Python backend. An isolated import of `games.hades.adapter` succeeded normally and failed with `ModuleNotFoundError` when the debugger package was simulated absent: [adapter.py:18](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/adapter.py#L18) imports [config.py:21](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/config.py#L21) before Connect. A unified-only check can therefore hide a standalone startup failure. This was not an archive run.
- [Host startup](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/TrainerBackendSession.swift#L485-L499) resolves `Backend/core/server.py` and [defaults to bundled Python](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Sources/Core/Runtime/BackendProcess.swift#L72-L80). A development worker swap does not establish packaged selection. [Python diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/backend/diagnostics.py#L121-L129) report LLDB, its Python binding and Rosetta separately; [detached Swift diagnostics](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Modules/hades/worker/HadesDetachedDiagnostics.swift#L53) mark all three unavailable. Neither demonstrates Direct readiness.
- [CI](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/build2-macos.yml#L95-L104) and [Release](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/.github/workflows/release.yml#L56-L60) archive the unified product. Diagnostic build verification is not an extracted Hades-only ZIP run. [Archive verification](https://github.com/TeaganRicardo/MacGamingTrainer/blob/9045def9b7f5d0375d2f91724aaa7d47cbaff9dc/Tools/verify_module_build.py#L353-L395) checks a fresh extraction and signature. Its optional trusted-local `--probe-local-workers` runs only the extracted Python server’s hello and shutdown. It cannot identify a Direct connection or prove a Swift worker was selected. The verifier itself uses build tools; do not treat those as player requirements.

## Owned Rosetta process (#1489, #1492)

2026-12-14 · Apple silicon · an owned Intel process, **not the game**. The ordinary Hades Swift worker makes the first connection itself, through the `debugserver` that macOS installs with Rosetta (`/Library/Apple/usr/libexec/oah/debugserver`). Neither LLDB, Python, Xcode nor Command Line Tools is loaded. The worker runs the connection in a short-lived copy of itself, so nothing else is packaged.

| Optimized worker, one new process per run | Runs | Median | Max |
| --- | --- | --- | --- |
| macOS 27.0.1: connect to first acknowledged status | 150 | 397 ms | 971 ms |
| macOS 27.0.1: process stopped, summed over its missed frames | 150 | 313 ms | 332 ms |
| macOS 26.7.3 (hosted runner): connect to first acknowledged status | 40 | 401 ms | 673 ms |
| macOS 26.7.3 (hosted runner): process stopped | 40 | 348 ms | 552 ms |

On macOS 27.0.1, another 150 attach, call and release cycles in one process took 363 ms (median). None of these 340 runs failed, hung or ended the process. Reconnecting uses the mailbox already in the process and does not attach: about 20 ms in the same worker or a new one (debug build). Xcode's LLDB with the shipping settings needed 17.0–17.6 s for an equivalent first connection to a similar process on macOS 27.0.1. A real game loads more images, so its times will differ.

### Approval to attach

macOS checks for approval before an attach, and may ask the person at the Mac, unless the target has the `com.apple.security.get-task-allow` entitlement. `codesign -d --entitlements -` shows it on the supported Hades executable (SHA-256 recorded in [#565](https://github.com/TeaganRicardo/MacGamingTrainer/issues/565)), and the test process is now signed the same way. With the entitlement, macOS 27.0.1 made no approval check, and the hosted runner connected without a window. The macOS 27.0.1 figures above used an unsigned process on a Mac where the check passed without asking.

Without it, on macOS 26.7.3, `debugserver` waited in `task_for_pid` behind the approval window until the limit. The worker then reports `attach_denied`, ends the waiting server once the kernel shows that it never attached, and leaves the process running. While it waited, a newly built Intel program did not start, and that program was still stuck about 18 minutes later, after the server had been ended. In another run, five further connections made after the server was ended waited until their limit too, although their process had the entitlement. The unanswered window is the likely reason; nobody checked that it was still open. The wait probably also explains the stuck attaches to an unsigned helper in #565.

### Outcomes

`test_hades_direct_session.py` keeps these outcomes fixed:

- Missing `debugserver`, an update function that doesn't match the verified build, no frame within 3 s, and a library that declines all release the process without a mailbox and leave no recovery record. A library that declines stays loaded but inactive. The image UUID is checked too, but no case here covers a wrong one.
- A signal the process handles while attached reaches it once, and the connection continues.
- A call that never returns is interrupted after 8 s. A worker killed while attached still releases the process. Both stay unknown: that process is never attached again, and a restarted one connects normally.
- If the library itself faults, Rosetta ends the process once the debugger lets it go. Xcode's LLDB has the same result, so this is not specific to Direct.
- An attach that never gets approval is reported as denied, and its server does not stay behind.
- Never kill `debugserver` while it is attached: the process dies too. Closing its socket releases the process.

Known limits, found by forcing them on the same kind of process: a signal still pending at the moment of release can end it (half or more of the runs under a 200 Hz signal timer), and so can a frame that lands within about a millisecond of the 3 s limit. Both are reported as unknown.

Not covered here: whether the game uses signal timers, Game Mode, a Mac without Xcode or Command Line Tools, and a connection made by the signed App itself. [#1565](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1565) reports first connections to the real game by the worker from the signed App’s ZIP.

## After the Hades I cutover (#1499)

[#1565](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1565) switched Hades I to Swift. It recorded three owner-approved main-menu connections using the worker extracted from a signed diagnostic ZIP, with no gameplay edits. A separate restricted run started and shut down the offline worker on a build Mac that still had Xcode installed. Neither check qualifies a clean runtime Mac or a full in-run Host workflow.

| Verification dimension | What passed | What remains |
| --- | --- | --- |
| Diagnostic and unified archives | The actual worker from a [relocated Hades-only ZIP](https://github.com/TeaganRicardo/MacGamingTrainer/blob/710c02096414504efe896ee9bfeff207de6e3801/docs/reference/core/shipped-python-footprint.md#relocated-hades-i-diagnostic-archive) read Save fixtures without modifying them ([#1674](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1674)). One [offline Host harness](management-parity.md#unified-app-offline-co-load-1499-1509) used both packaged Hades workers from the signed unified CI ZIP; same-name profiles and Save writes stayed separate, and reopening Hades I did not reset Hades II ([#1673](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1673)). | Matched standalone and unified App journeys, including rendered UI, live edits and recovery with another module active. |
| Between-session rollback to v0.5.1 | [Packaged workers on disposable data](management-parity.md#offline-rollback-to-v051-1499) reproduced a preset schema mismatch with an App-only swap. The recorded round trip with a verified preference/preset pair for each version preserved Save data and the unresolved receipt ([#1668](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1668)). [#1685](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1685) added preservation of the original pair before the first incompatible write. | No automatic profile merge; changing versions does not settle an unresolved action. This is not live recovery. |
| Timing | The [paired offline startup check](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1499#issuecomment-7727803315) measured Worker launch to verified hello, not game Connect or pause. | Matched product measurements on representative workloads; no speedup threshold. |

The signed December candidate and the [published v0.5.1 ZIP](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.5.1) used for rollback are distinct artifacts. The unified owner run below adds actual Connect and command timings on the candidate, not a matched baseline, rendered diagnostic-versus-unified comparison, or a test with another connected module.

## Evidence still missing

[The #1524 closure](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1524#issuecomment-7729581836)
removed the separate no-Xcode live retest from Hades I acceptance after the
signed selection showed no Xcode prerequisite in either UI language. It did not
test the clean-machine configurations below and does not waive Hades II acceptance.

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

## Unified Signed App Real-Game Qualification (#1725) · 2026-12-17 — **PASS (Windowed / Game Mode Off)**

- **Date:** 2026-12-17
- **Host:** `Gaos-MacBook-Pro.local`, Apple Silicon (`arm64`), `macOS 27.0.1` (`BuildVersion 26A434`), `DevToolsSecurity -status`: `Developer mode is currently disabled` (build host with Xcode installed; separate clean runtime Mac without Xcode/CLT remains unverified).
- **Commit & Artifact Under Test:**
  - Commit: `d26893a5` (`main`)
  - Unified App: `Mac Gaming Trainer.app` (`hades2`, `hades`, `deadcells` — all Swift workers, verified Python-free via `Tools/verify_module_build.py all --probe-local-workers --require-python-free`)
  - Unified App ZIP SHA-256: `ea98a4096554a82a051d19bef21926ce385fc19c1c6ca312984c2c306ef682c6`
- **Target Process:** Hades I launched independently via Steam (`steam://rungameid/1145360`), `pid=77624`, `version=38284`, `x86_64` UUID `BA8CE510-EB7F-3E65-96B6-574608EA4550`. Tested first on `main_menu` and then in-run (`scene="run"`, `room="B_Wrapping01"`, `heroReady=true`, `resourcesReady=true`, `hp=50/50`, `money=269`, `rerolls=15`).

| Check | Result | Measured Timing / Details |
| --- | --- | --- |
| Main-menu cold `connect` | PASS | `628.94 ms` (`ok=true`, `scene="main_menu"`, zero macOS debugging approval prompt) |
| Main-menu warm reconnect (Worker 2) | PASS | `28.13 ms` (`ok=true`, `connected=true`, no second attach) |
| Main-menu Time Warp (`gameSpeed` `1.25` → `1.0`) | PASS | `8.56 ms` (`actual=1.25, active=true`) / `4.38 ms` (`actual=1, active=false`) |
| In-run `hello` + `connect` (`room=B_Wrapping01`) | PASS | `22.24 ms` / `34.92 ms` (`heroReady=true`, `resourcesReady=true`) |
| Sustained in-run `status` reads (`n=10`) | PASS | median `12.69 ms` (min `11.95 ms`, max `14.49 ms`) |
| In-run `set_feature` (`moveSpeedMultiplier=1.25`, `damageMultiplier=1.5`, `gameSpeed=1.25`) | PASS | `11.13 ms` / `9.19 ms` / `5.77 ms` (all verified on read-back) |
| In-run `set_value money` (`269 → 369 → 269`) | PASS | `22.54 ms` / `14.85 ms` (`ok=true`, cleanly restored) |
| In-run `lock_vital health` (lock → unlock) | PASS | `12.48 ms` (`locked=true`) / `11.77 ms` (`locked=false`) |
| `disable_all` (Time Warp + feature reset) | PASS | `11.48 ms` (`ok=true`, `gameSpeed` reset to `desired=1, actual=1, active=false`) |
| Connected `diagnostics` | PASS | `13.77 ms` (`ok=true`) |
| Save Editor inventory (read-only) | PASS | `83.84–85.23 ms` (`6` sources, default `Profile1.sav`) |
| `disconnect` + post-disconnect warm reconnect (Worker 2) | PASS | `2.98 ms` / `28.22 ms` (`connected=true`, `scene="run"`, `money=269`) |

- **Scope & Remaining Gaps:** Tested windowed/borderless with Game Mode Off on the owner's build Mac. Game Mode On, destructive Save Editor write/reload, and an independent clean runtime Mac without Xcode/CLT remain unverified.

## Worker crash during a command, real game · 2026-12-23 and 24 — **PASS**

- **App:** unified App built from `d1ccaf2c`, started with `open`. Its Hades and shared code is the same as `main` at `1758d9d5`.
- **Host:** Apple Silicon, macOS 27.3 (`26C62`). Hades version `38284`, windowed, launched from the App's sidebar.
- **Method:** a script outside the trainer waited for the command's recovery record, let the game finish the command, then killed the Hades worker with `SIGKILL` before it read the result. To do so it paused the game for about 55 ms. It did not touch the game's data. "Proven" means that the Host logged `Outcome recovery proved request …`, the recovery record was cleared and no command was sent again. The owner played the game and reported the drops, gold and speed.

| Check | Result |
| --- | --- |
| Launch from the App and automatic connect; gold shown against the game | Pass. Connected in 0.74 s; both showed 2524. |
| Worker killed during `spawn_reward` (obols), three times | Pass. Each outcome was proven within 1 s and the game kept running. |
| Reconnect | With the trainer in front, by itself in about 1 s (two runs). With it in the background, only once it came to the front (one run). |
| Each reward is given once | Pass. The first two crash runs and one ordinary spawn between them took gold from 2524 to 2824, at 100 a drop. The third crash run started from an empty floor: one drop, 2824 to 2924. |
| Game speed 2×, quit to the main menu, continue the run | Pass. The game was still fast after the load. |
| Worker then killed while idle, with the trainer in the background ([#2098](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2098)) | Pass. The game was back at normal speed and no worker had reconnected. |
| Trainer brought to the front, speed set to 1×, disconnect | Pass. The trainer's stored settings were then byte-identical to the copy taken before the test. |

Drops from repeated spawns land on the same spot and can look like one, so count by gold.

Not covered: a crash before the game finishes the command, the other seven recoverable commands, a crash during a setting change, a crash in which the game reports an error, and a crash between a save load and the first status read in play, where #2098 says the speed can stay changed. Speed was judged by eye, and the time until it returned to normal was not measured.
