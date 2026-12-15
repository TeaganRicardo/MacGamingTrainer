# Hades II Direct runtime & packaging evidence (#1503–#1509)

2026-12-15 · Apple Silicon (`macOS 27.0.1`, Build `26A434`, `arm64`, `Apple Swift 6.4.2`) · **Build-host verification on disposable owned fixtures and locally built ad-hoc archives.** Neither a separate clean runtime Mac without Xcode/CLT nor a real installed Hades II game process was attached in this verification pass.

## Packaged App verification (#1509)

Switching `Modules/hades2/module.json` to `"swiftWorker": true` and removing `"lldbPython": true` removes the last `lldbPython` requirement across all shipping modules (`hades2` and `hades` both use native Swift Direct workers; `deadcells` uses Python without LLDB).

| Selection | Archive | Size | SHA-256 | Worker probe (`verify_module_build.py --probe-local-workers`) | `Backend/debugger` |
| --- | --- | --- | --- | --- | --- |
| `hades2` (standalone) | `hades2.zip` | 5.6 MB | `888e8d22fba6d73a3389b6783393aa78f38d2e1e63f379f36d8c6cf49915e4db` | `hades2 (Swift, local slice): extracted worker hello and shutdown verified` | Absent |
| `all` (unified: `hades2`, `hades`, `deadcells`) | `all.zip` | 38 MB | `67b896c8eb1bdd89664faa5eed06c4a333dcb1a175523d5864953d27dba2ed14` | `hades2 (Swift)`, `hades (Swift)`, `deadcells (arm64)` hello and shutdown verified | Absent |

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

| Verification dimension | Status | Notes |
| --- | --- | --- |
| Clean runtime Mac without Xcode (`CLT only`) | Unverified | Build host has Xcode / developer toolchain installed. |
| Clean runtime Mac without Xcode or CLT | Unverified | Needs relocation of a signed archive onto an independent clean runtime Mac. |
| Developer ID signed & notarized archive | Unverified | Local packaging verification used ad-hoc signing; CI/release signs with configured credentials. |
| Real installed Hades II Steam game process | Unverified | Unattended smoke tests do not attach to or inject code into a real game process. Real-game first connect, reconnect, actions, Time Warp, and clean shutdown remain for interactive owner acceptance. |
