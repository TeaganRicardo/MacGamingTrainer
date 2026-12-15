# Hades II Direct runtime & packaging evidence (#1503–#1509)

2026-12-15 · Apple Silicon (`macOS 27.0.1`, Build `26A434`, `arm64`, `Apple Swift 6.4.2`) · **Build-host verification on disposable owned fixtures and locally built ad-hoc archives.** This pass did not verify a real Hades II game session or an independent runtime Mac without full Xcode.

## Packaged App verification (#1509)

Switching `Modules/hades2/module.json` to `"swiftWorker": true` and removing `"lldbPython": true` removes the last `lldbPython` requirement across all shipping modules (`hades2` and `hades` both use native Swift Direct workers; `deadcells` uses Python without LLDB).

| Selection | Archive | Size | SHA-256 | Worker probe (`verify_module_build.py --probe-local-workers`) | `Backend/debugger` |
| --- | --- | --- | --- | --- | --- |
| `hades2` (standalone) | `hades2.zip` | 5.6 MB | `888e8d22fba6d73a3389b6783393aa78f38d2e1e63f379f36d8c6cf49915e4db` | `hades2 (Swift, local slice): extracted worker hello and shutdown verified` | Absent |
| `all` (unified: `hades2`, `hades`, `deadcells`) | `all.zip` | 38 MB | `67b896c8eb1bdd89664faa5eed06c4a333dcb1a175523d5864953d27dba2ed14` | `hades2 (Swift)`, `hades (Swift)`, `deadcells (arm64)` hello and shutdown verified | Absent |

The local archive probes establish that each selected worker answers `hello` and shuts down after extraction. They do not establish that the unified Host workflow works with another module active. In [#1648’s hosted PR run](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49531480169), the Hades II diagnostic build passed and the unified App job was skipped.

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

## Evidence still missing / not verified here

[#1509](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1509) calls for more than package and worker startup checks.

| Verification dimension | Status | Notes |
| --- | --- | --- |
| Standalone versus unified Host workflow | Unverified | The archive probes do not exercise Hades II through the Host with a sibling module active. |
| Previous-release rollback between sessions | Unverified | The [offline source round trip](#offline-data-rollback) passed; this is not a previous-release archive check. |
| Performance versus the optimized Python baseline | Unverified | The fixture timings are not a matched comparison of startup, cold and warm connection, first ready, action p50/p95, or peak memory. |
| Independent runtime Mac without Xcode (`CLT only`) | Unverified | The build host had Xcode. Record CLT, Rosetta where applicable, and other prerequisites separately. |
| Independent runtime Mac without Xcode or CLT | Unverified | No relocated signed archive was verified in this environment. |
| Developer ID signed and notarized archive | Not produced by the current workflow | Local archives were signed ad hoc. The [release workflow](../../../.github/workflows/release.yml) verifies a fresh extraction of the ad-hoc signed build and publishes that ZIP unchanged; it does not add Developer ID signing or notarization. |
| Real installed Hades II Steam game process | Unverified | Unattended smoke tests do not attach to or inject code into a real game process. Real-game first connect, reconnect, actions, Time Warp, and clean shutdown remain for interactive owner acceptance. |

## Offline data rollback

On macOS, run [the opt-in fixture](../tests/hades2_offline_rollback.py) with a separate checkout of the parent of #1648:

```sh
git worktree add --detach ../mgt-before-hades2-switch 896282642617025184940cc90fb443c4172999c6
python3 Modules/hades2/tests/hades2_offline_rollback.py ../mgt-before-hades2-switch
```

At `b6788a0f`, the Host received 44 successful replies across six sequential worker sessions. Each case shared one disposable home across Swift → pre-switch Python → Swift. The workers loaded each other's profiles and shortcuts after changing the active preference to the opposite value. Both selected and opened `Profile2_Temp.sav` with the expected SHA-256 when its validation marker was one nanosecond newer than the main file.

The two cases seeded unknown and confirmed recovery records. With synthetic process presence, both versions reported `restart_required` with the original outcome and request ID. Passive observation did not surface a stale action. Save files and journal stayed byte-identical after each session. This checks Host replies, not rendered UI, game actions, Save writes, live recovery or signed release artifacts.
