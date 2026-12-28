# Hades II Direct runtime & packaging evidence (#1503–#1509)

2026-12-15 · Apple Silicon (`macOS 27.0.1`, Build `26A434`, `arm64`, `Apple Swift 6.4.2`) · **Build-host verification on disposable owned fixtures and locally built ad-hoc archives.** This pass did not verify a real Hades II game session or an independent runtime Mac without full Xcode.

## Packaged App verification (#1509)

Switching `Modules/hades2/module.json` to `"swiftWorker": true` and removing `"lldbPython": true` removes the last `lldbPython` requirement across all shipping modules (`hades2` and `hades` both use native Swift Direct workers; `deadcells` uses Python without LLDB).

| Selection | Archive | Size | SHA-256 | Worker probe (`verify_module_build.py --probe-local-workers`) | `Backend/debugger` |
| --- | --- | --- | --- | --- | --- |
| `hades2` (standalone) | `hades2.zip` | 5.6 MB | `888e8d22fba6d73a3389b6783393aa78f38d2e1e63f379f36d8c6cf49915e4db` | `hades2 (Swift, local slice): extracted worker hello and shutdown verified` | Absent |
| `all` (unified: `hades2`, `hades`, `deadcells`) | `all.zip` | 38 MB | `67b896c8eb1bdd89664faa5eed06c4a333dcb1a175523d5864953d27dba2ed14` | `hades2 (Swift)`, `hades (Swift)`, `deadcells (arm64)` hello and shutdown verified | Absent |

The local archive probes establish that each selected worker answers `hello` and shuts down after extraction. The probes did not exercise the Host; the separate offline co-load check below did. In [#1648’s hosted PR run](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49531480169), the Hades II diagnostic build passed and the unified App job was skipped.

Checked properties on extracted archives:

- **Entitlements**: `codesign --display --entitlements :-` confirmed `com.apple.security.cs.debugger = true` on `Contents/Helpers/hades2-worker` (both standalone and unified) and `Contents/Helpers/hades-worker` (unified).
- **Dynamic linkage**: `otool -L Contents/Helpers/hades2-worker` resolves strictly to macOS system libraries and frameworks (`/usr/lib/libSystem.B.dylib`, `CoreFoundation`, `CryptoKit`, `Foundation`, `libcompression`, `libobjc.A`, `libz.1`, `/usr/lib/swift/*`). Zero Xcode, LLDB, Python, or build-machine paths appear.
- **Standalone isolation**: standalone `hades2` ships no Python runtime, no `Backend/core/server.py`, no `Backend/debugger/`, and no `.py` files under `Modules/hades2/backend/`. It stages `Modules/hades2/module.json`, `Modules/hades2/backend/runtime/hades.lua`, `Modules/hades2/backend/symbols.json`, `Modules/hades2/ui_terminology.json`, `Modules/hades2/hades2.installed_source_hashes.json`, `Modules/hades2/native/libMGTCommandMailbox.dylib`, `Modules/hades2/native/libMGTNativeEffectQuery.dylib`, and `Backend/core/native/libMGTTimeWarp.dylib`.
- **Module contracts**: `Modules/hades2/tests/test_hades2_module_contracts.py` verifies `load_selection("hades2")` and `load_selection("all")` both default to `swiftWorkerIDs` containing `"hades2"`, exclude `"hades2"` from `python_ids`, exclude `Backend/debugger`, and stage all required Lua/terminology/symbol resources.

## Owned arm64 Direct attach, session, and parity checks (#1503–#1506)

All measurements below were collected on Apple Silicon (`macOS 27.0.1`, Build `26A434`, `arm64`) against disposable owned test fixtures — **not the real game**.

| Suite | Scope | Key results |
| --- | --- | --- |
| `test_hades2_direct_attach_macos.py` | 10-trial Mach task attach + frame-boundary hijack + fault/kill survival (`codePagesEnforced: true`, `developerModeEnabled: false`) | Attach median `13.705 ms` (max `15.138 ms`); target frame gap median `0.787 ms` (max `0.804 ms`); `killsAfterConnect: 17/24` |
| `test_hades2_direct_session_macos.py` | End-to-end Swift `hades2-worker` + Mach attach + `libMGTCommandMailbox.dylib` + real `libMGTTimeWarp.dylib` (`fishhook` on `clock_gettime`) | Cold connect `33.286 ms`; warm reconnect (5 trials) median `19.141 ms` (max `19.235 ms`); live `2.0x` speed apply, clean disconnect reset to `1.0x`, and warm reconnect `1.0x` observation passed |
| `test_hades2_worker_connected_settings_macos.py` | Live Lua 5.2 Swift-vs-Python parity for connected preferences, profiles, values, locks, reconciliation, and persisted `desired-state.json` | `41` commands compared + `15` edge-case steps passed |
| `test_hades2_worker_actions_and_time_warp_macos.py` | Live Lua 5.2 Swift-vs-Python parity for `#1504/#1505` actions + Trait Tray, `outcome_unknown`, and `#1506` Process Time Warp lifecycle | `44` parity commands + `10` lifecycle checks passed |

## Release acceptance evidence and gaps

[#1509](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1509) calls for more than package and worker startup checks.

| Verification dimension | Status | Notes |
| --- | --- | --- |
| Standalone versus unified Host workflow | Partial: offline only | The [relocated diagnostic worker](https://github.com/TeaganRicardo/MacGamingTrainer/blob/710c02096414504efe896ee9bfeff207de6e3801/docs/reference/core/shipped-python-footprint.md#relocated-hades-ii-diagnostic-archive) read disposable Save files without changing them ([#1672](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1672)). A separate [Host harness](../../hades/evidence/management-parity.md#unified-app-offline-co-load-1499-1509) used both packaged Hades workers from the signed unified CI ZIP: same-name profiles and Save writes stayed separate, and reopening Hades I did not reset the Hades II session ([#1673](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1673)). Neither test covers the rendered or connected App workflows. |
| Previous-release rollback between sessions | Partial: version-specific offline rollback verified | The [source round trip](#offline-data-rollback) ([#1667](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1667)) and a distinct [packaged v0.5.1 round trip](offline-release-rollback.md) ([#1669](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1669)) passed on disposable data. Switching the App alone failed; restoring the verified old preference/profile pair and preserving the newer marker and data made the version-specific round trip work. Save bytes and recovery records stayed identical. This did not verify Save writes or live recovery; it does not establish that v0.5.1 enforces newer receipt semantics. |
| Performance versus the optimized Python baseline | Unverified | The fixture timings are not a matched comparison of startup, cold and warm connection, first ready, action p50/p95, or peak memory. |
| Independent runtime Mac without Xcode (`CLT only`) | Unverified | The build host had Xcode. Record CLT, Rosetta where applicable, and other prerequisites separately. |
| Independent runtime Mac without Xcode or CLT | Unverified | No relocated signed archive was verified in this environment. |
| Developer ID signed and notarized archive | Not produced by the current workflow | Local archives were signed ad hoc. The [release workflow](../../../.github/workflows/release.yml) verifies a fresh extraction of the ad-hoc signed build and publishes that ZIP unchanged; it does not add Developer ID signing or notarization. |
| Real installed Hades II Steam game process | Signed unified candidate, partial in-run pass | [#1793](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1793) records owner-run qualification for [#1725](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1725) on the exact signed December ZIP below. This supersedes the earlier separate-worker smoke as the best candidate evidence. It is not a matched diagnostic/unified workflow, a newer published release, or an independent clean-Mac result. |

## Offline data rollback

This is the source compatibility check from [#1667](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1667). For the separate release-archive check and the later pre-migration backup from [#1687](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1687), see [offline release rollback](offline-release-rollback.md).

This comparison used a pre-switch Python checkout. [#1944](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1944) retired the opt-in comparator with the Python backend, so the recorded run below is historical, not a check available on current `main`.

At `b6788a0f`, the Host received 44 successful replies across six sequential worker sessions. Each case shared one disposable home across Swift → pre-switch Python → Swift. The workers loaded each other's profiles and shortcuts after changing the active preference to the opposite value. Both selected and opened `Profile2_Temp.sav` with the expected SHA-256 when its validation marker was one nanosecond newer than the main file.

The two cases seeded unknown and confirmed recovery records. With synthetic process presence, both versions reported `restart_required` with the original outcome and request ID. Passive observation did not surface a stale action. Save files and journal stayed byte-identical after each session. This checks Host replies, not rendered UI, game actions, Save writes, live recovery or signed release artifacts.

## Unified Signed App Real-Game Qualification (#1725) · 2026-12-17 — **PASS (Partial In-Run / Game Mode Off)**

- **Date:** 2026-12-17
- **Host:** `Gaos-MacBook-Pro.local`, Apple Silicon (`arm64`), `macOS 27.0.1` (`BuildVersion 26A434`), `DevToolsSecurity -status`: `Developer mode is currently disabled` (build host with Xcode installed; separate clean runtime Mac without Xcode/CLT remains unverified).
- **Commit & Artifact Under Test:**
  - Commit: `d26893a5` (`main`)
  - Unified App: `Mac Gaming Trainer.app` (`hades2`, `hades`, `deadcells` — all Swift workers, verified Python-free via `Tools/verify_module_build.py all --probe-local-workers --require-python-free`)
  - Unified App ZIP SHA-256: `ea98a4096554a82a051d19bef21926ce385fc19c1c6ca312984c2c306ef682c6`
- **Target Process:** Hades II launched independently via Steam (`steam://rungameid/1145350`), `pid=83156`, `arm64` UUID `35CD2E50-2D78-3A63-835B-3EB1224C6D65` (pre-prepared ad-hoc binary with `com.apple.security.get-task-allow=true`). Tested in-run (`scene="run"`).

| Check | Result | Measured Timing / Details |
| --- | --- | --- |
| Packaged `hades2-worker` `hello` + `scan` | PASS | `24.55 ms` / `3.10 ms` (`ok=true`) |
| Cold `connect` (in-run, Mach attach) | PASS | `437.54 ms` (`ok=true`, `pid=83156`, `scene="run"`, zero macOS debugging approval prompt) |
| Sustained in-run `status` reads (`n=10`) | PASS | median `32.12 ms` (min `26.51 ms`, max `34.07 ms`) |
| `set_desired` (`invincibility=true`, Process Time Warp `gameSpeed=1.25`) | PASS | `22.71 ms` / `5.21 ms` (`ok=true`) |
| `disable_all` | PASS | `26.92 ms` (`ok=true`) |
| Connected `diagnostics` | PASS | `212.58 ms` (`ok=true`) |
| Save Editor inventory (read-only) | PASS | `26.41 ms` (`3` sources, default `Profile1_Temp.sav`) |
| `disconnect` + post-disconnect warm reconnect (Worker 2) | PASS | `3.01 ms` / `473.73 ms` (`ok=true`, `connected=true`, `scene="run"`) |

- **Scope & Remaining Gaps:** Tested windowed/borderless with Game Mode Off on the owner's build Mac. In-run `set_vital`/`lock_vital` were skipped by the test script's status field lookup (`orig_hp=None`); main-menu cold connect, Trait Tray mutation, destructive Save Editor write/reload, Game Mode On, and an independent clean runtime Mac without Xcode/CLT remain unverified.

## Worker crash during a command, real game · 2026-12-23 — **PASS**

- **App:** unified App built from `304d2b66` (`main`, 0.5.1 build 10), started with `open`; the games were launched from its sidebar.
- **Host:** Apple Silicon, macOS 27.3 (`26C62`).
- **Method:** a script outside the trainer waited for the named command's recovery record, let the game finish the command, then killed that game's worker with `SIGKILL` before it read the result. To do so it paused the game for about 55 ms. It did not touch the game's data. What the game showed was read from screenshots. "Proven" means that the Host logged `Outcome recovery proved request …`, the recovery record was cleared and no command was sent again.

| Check | Result |
| --- | --- |
| Launch from the App, then connect at the main menu | Pass. No main-menu cold connect had been recorded before. The pause it causes was not measured. |
| Values shown against the game; `spawn_reward`; Invincibility on | Pass. The effect of Invincibility in play was not checked. |
| Worker killed during `spawn_reward`, three times | Pass. Each outcome was proven and the game kept running. |
| Reconnect | With the trainer in front, by itself in about 1 s (two runs). With it in the background, only once it came to the front (one run), as [the connection policy](../../../Sources/Core/Host/TrainerConnectionPolicy.swift) intends. |
| The reward is given once | Pass, checked for the third crash only. Gold went from 1999 to 2019 for one +20 pickup. The run's own `DoubleRewardBoon` was removed before that run, because it can duplicate a pickup, so the first two runs cannot show this. |
| `remove_trait`, then giving the boon back | Pass |
| After quitting | `Profile1.sav`, `Profile1_Temp.sav` and the trainer's stored settings were byte-identical to the copies taken before the test. |

Not covered: a crash before the game finishes the command, recoverable commands other than `spawn_reward`, a crash during a setting change, and a crash in which the game reports an error.
