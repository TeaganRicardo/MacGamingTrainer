# DAVE THE DIVER on Apple Silicon

The [manifest](../module.json) selects the exact [Steam build evidence](v1.0.6.790.mac-27054572/acceptance.md).
The sidebar opens the native Steam title with **启动游戏** (Launch Game).
Discovery and launch leave the game installation unchanged. An unmodified
running game (whose stock signature lacks `com.apple.security.get-task-allow`)
is detected as `verified`, but live controls remain unavailable and no injection
or file mutation occurs.

A compatible debug signature is the prerequisite for ARM64 Direct cold
connection to the supported build. No earlier MGT Prepare action, preparation
receipt, Unity plug-in, or MGT-owned launch is required. **游戏管理** (Game
Management) offers **准备调试签名** (Prepare Debug Signature) as a utility
when the game lacks that signature and is stopped. It backs up the original
game executable under the module's data directory and applies an ad-hoc
Hardened Runtime signature with `com.apple.security.get-task-allow`,
`com.apple.security.cs.disable-library-validation`, and
`com.apple.security.cs.disable-executable-page-protection`, without editing
`globalgamemanagers` or installing a Unity plug-in. An already running game
with the compatible debug signature can be discovered and cold-connected via
the shared `Arm64MachBootstrap` (`--bootstrap-mailbox` ->
`MGTCommandMailboxDirectEntry`) regardless of whether Steam, Finder, or MGT
launched it. Core decides when to connect and respects a manual disconnect
during the same game lifetime. The source path without an MGT preparation
receipt is verified; the positive native cold-connection fixture used MGT
preparation. The [current acceptance tracker](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2190)
records the remaining real-game launch-order checks.

**全部关闭** (Disable All) releases the armed switches, numeric locks and
game speed changes owned by this session. Disconnect also releases these effects.
Numeric lock targets restore only for the same loaded save instance, including
after a worker reconnect. A different instance clears the targets before they
can be written; ordinary switches and rates keep their reconnect behavior.
The instance receipt is local to a running game, not a persistent slot identity,
so closing the game ends the numeric locks. After a restart the player locks
values again, even in the same save.
The receipt requires the game's loaded-state readback and distinguishes both the save
object and its identity hash. When a reset leaves a recoverable numeric-lock
plan, the existing native tick observes only that save identity until the
plan is resolved or discarded; an idle trainer without such a receipt
needs no extra reads. A connected Disable All also revokes that recovery
receipt, while Disconnect preserves it only for the confirmed instance.
Disable All while disconnected clears the worker's saved plan without a
game command; the identity-only observation may continue until a new owner
or plan is observed, but no cleared settings will be restored. A confirmed unload retires the receipt; a
temporarily unavailable read cannot authorize a numeric write. No persistent
in-game slot identifier is established by the current evidence. An unobserved
reload that rewrites the same object in place remains outside that proof.
One-time edits and promoted catches stay in the current game state. A later
game autosave can retain them. See the [scene checks and limits](v1.0.6.790.mac-27054572/acceptance.md#single-session-manual-checks). **还原游戏文件** (Restore Game Files) is separate, runs with the game
stopped, restores the backed-up original executable signature, and also removes
any earlier MGT Unity plug-in (`globalgamemanagers` + `MGTDaveUnity.bundle`) if
present. Save backup and restore are separate Core Save operations.

## How this uses Direct

| Layer | Shared with other MGT modules | Dave-specific work |
| --- | --- | --- |
| Host | Target observation, connection policy, command admission and status, search, metric cards, shortcut settings and Time Warp slider | Refresh confirmed snapshots on connection, target changes, eligible Host activation, manual refresh and command receipts; no periodic Host-to-Worker startup or scene queries. Only confirmed effects get the active color. Invalidate numeric drafts when an observation withdraws their owner or generation. |
| Worker | BackendTargetProbe, SteamBundleInstall, DebugSignaturePreparation, WorkerSteamLaunch, Arm64MachBootstrap | Verify running ARM64 architecture, Mach-O `LC_UUID`, and Unity dependency hashes (`installed_source_hashes.json`). Detect cold-bootstrappable processes via `csops` (`CS_GET_TASK_ALLOW` set, `CS_ENFORCEMENT` clear). Launch uses Steam's normal run URL. |
| Startup | Shared `Arm64MachBootstrap` Mach-thread `dlopen`/`dlsym` loader + `RuntimeTargetSession.bootstrapMailbox` | `SocketDirectBootstrap` invokes `MGTCommandMailboxDirectEntry`, which verifies the loaded mailbox UUID and main image `LC_UUID` and dispatches `MGTDaveUnityStart` onto `dispatch_get_main_queue()` with a deadline. Warm reconnects reuse the existing mailbox socket without re-bootstrapping. |
| Transport | MailboxEndpoint, CommandMailbox, MailboxConsumer and MailboxRendezvous | Check the [packet contract](../worker/Live/DavePacket.swift), request echo and observed values before acknowledging a change. |
| Recovery | RuntimeTargetSession and RuntimeRecoveryJournal | After an unresolved bootstrap, or a lost write result that a new worker cannot settle from the game's kept receipt, require a new game lifetime. Restarting the worker alone is not enough. Never replay a request. Reacquire scene-specific controls only when eligible; never carry a numeric target into a different save instance. |

[Preparation](../worker/Live/DavePreparation.swift) uses the same
[backup, signing and restore code](../../../Sources/Backend/State/DebugSignaturePreparation.swift)
as Hades II: it refuses foreign debug-signed executables and originals whose
permissions cannot be read, and verifies backup SHA-256 and ARM64 `LC_UUID`
before every atomic replacement. Dave adds its memory entitlement and removes any
earlier [Unity plug-in](../worker/Live/DaveUnityPlugin.swift) installation.
Steam updates may require repeating debug-signature preparation. Never use
Steam verification as a substitute for validating a new build.

### First eligible metric owner

Core owns the pending metric, maximum/current/lock order, cancellation and
confirmation. The Worker only supplies positive scoped evidence via the shared
`MetricPreEntryAuthority`; no pending numeric value is stored in Dave. A stopped
grant requires one uniquely resolved compatible Steam installation, exact
supported image/dependency verification, and a clear recovery journal. It can
claim only the first verified process and lease, then the first nonzero native
save token and actual editable owner. The two fixed native domains are:

- Initialized local player/breath handler: oxygen current/maximum, drones,
  traps, swim speed, depth, hit grace and breath time (`DaveUnity.h:sampleDive`).
- Main restaurant operation and StaffDave: stamina, wasabi, serving and charm
  (`DaveRestaurant.h:readRestaurant`). The closed restaurant's profile fallback
  actor is not the Main service owner.

Weapon rounds/magazine, focused tool charge/uses, combat buffs, cargo/loot,
wallet/profile balances and selected service/report results still require their
current native readings; these controls do not acquire an ambiguous future
selection. A temporarily absent optional value in a proven fixed owner stays
unobserved; it can stage a local draft but cannot submit until actual readback.
A current editable sibling establishes the group's native generation; absence
of the whole group's evidence withdraws its owner. A save, owner, lease,
process, refusal, release or uncertainty retires the old grant.
The existing synthetic native Workbench and SetupPack journeys exercise these
routes, including maximum-before-current, zero native replay and the existing
recovery journal/independent preference boundary.

## Reusing the work for new builds and controls

1. Follow the [module checklist](../../../docs/development/game-module-standard.md#13-new-module-end-to-end-checklist)
   and [build update runbook](../../../docs/development/supported-game-build-update.md).
   Verify the runtime architecture and dependency hashes independently of the marketing version.
2. On a pristine installation, run the optional developer tool below. It uses
   a pinned UnityPy, prepares a candidate in memory and checks every unrelated
   serialized object for byte equality. Compare its JSON with the selected
   unity_plugin.json. A changed layout requires review before updating evidence.
3. Check activation on a fully initialized diver, outside surface, tutorial,
   entry protection and death. Verify weapon replacement separately. A missing
   optional getter or setter must never supply fabricated readback or authorize
   an unobserved native write. The shared first-owner draft contract above
   applies only to positively established fixed domains; explicit refusals
   remain unavailable.
   For other scenes, identify the owning service, profile and equipment.
   Reject stale inputs even when the new owner exposes the same property.
4. Trace a new edit through DaveMetric, the Unity getter and setter, DaveLive,
   DaveValue, both locales, the catalog and the Host fixture. Read the game
   value after each write. Distinguish that observation from a demonstrated
   gameplay effect. Prefer the game's own lock over periodic refills.
5. Exercise the real Swift worker and Host against the ARM64 fixture. Include
   replacement, out-of-range input, reset, disconnect, lost acknowledgment,
   worker restart and stopped-only file restoration. Record real-game results
   separately by build and revision.

Run from the repository root. The two scoped checks use fixtures and need no game.

```sh
python3 Modules/dave_the_diver/tools/verify_install.py
uv run --script Modules/dave_the_diver/tools/inspect_unity_plugin.py "$GAME/Contents/Resources/Data/globalgamemanagers"
bash Tools/run_linux_checks.sh --scope dave_the_diver
bash Tools/run_macos_checks.sh --scope dave_the_diver
```

Here GAME is the path to DaveTheDiver.app. Keep the original asset, save
data and any temporary experiments outside the repository.
