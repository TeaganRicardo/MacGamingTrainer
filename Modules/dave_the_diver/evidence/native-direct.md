# DAVE THE DIVER on Apple Silicon

The [manifest](../module.json) selects the exact [Steam build evidence](v1.0.6.790.mac-27054572/acceptance.md).
The sidebar opens the native Steam title with **启动游戏** (Launch Game).
Discovery and launch leave the game installation unchanged. An unmodified
running game is detected, but live controls remain unavailable. This module
does not provide a cold connection to a stock game.

For the existing plug-in mode, **游戏管理** (Game Management) offers
**安装 Unity 插件** (Install Unity Plug-in) while the game is stopped.
It changes the installed Unity settings and adds one native plug-in after
confirmation. A compatible, responding session can be discovered regardless
of whether Steam, Finder or MGT launched the game. Core decides when to
connect and respects a manual disconnect during the same game lifetime.

The current worker and native plug-in use packet version 0xd8. To update a
previously installed plug-in, quit the game and use **安装 Unity 插件** once
from this build. The installer recognizes an archived previous version.
An unrelated library or missing backup blocks replacement.

You can arm switches before starting the game. An orange switch is waiting for
the game to confirm activation. The worker can restore the same trainer's
choices after a worker restart. A new trainer launch starts with switches off
and speed at 1×. Settings from the earlier unscoped file stay inactive.

**全部关闭** (Disable All) clears the 15 switches, numeric locks and game speed
change still owned by this session. Disconnect releases the live effects but
retains the armed switches and target speed for a later connection in the
same trainer launch. Numeric locks never transfer to another scene.
One-time edits and promoted catches stay in the current game state. A later
game autosave can retain them. See the [scene checks and limits](v1.0.6.790.mac-27054572/acceptance.md#single-session-manual-checks). **还原游戏文件** (Restore Game Files) is separate, runs with the game
stopped and removes the plug-in after restoring the original Unity file.
Save backup and restore are separate Core Save operations.

## How this uses Direct

| Layer | Shared with other MGT modules | Dave-specific work |
| --- | --- | --- |
| Host | Target observation, connection policy, command admission and status, search, metric cards, shortcut settings and Time Warp slider | Expose ordinary launch independently of plug-in management. Detect external launches and wait for a compatible session during plug-in startup. Recheck an unavailable shortcut once after a scene change. |
| Worker | BackendTargetProbe, SteamBundleInstall and WorkerSteamLaunch | Check the running architecture, executable and Unity dependencies. Launch uses Steam's normal run URL. |
| Startup | Require a compatible target and a responding peer before offering a live session | Use [Unity native plug-in startup](https://docs.unity3d.com/cn/6000.0/Manual/plug-in-inspector.html). The player calls UnityPluginLoad. An ARM64 main-queue callback services the resident consumer. |
| Transport | MailboxEndpoint, CommandMailbox, MailboxConsumer and MailboxRendezvous | Allow only known toggles, bounded fields, status and reset. Match the request echo and observed values before acknowledging a change. |
| Recovery | RuntimeTargetSession and RuntimeRecoveryJournal | On a lost write result require a new game lifetime even after restarting the worker. Never replay a request or carry a lock into a new dive, service or profile. |

Hades II's cold bootstrap requires a debuggable executable. The original
Dave executable lacks that entitlement. Unity already has a native plug-in
lifecycle. Using it avoids changing the executable, entitlements or Steam
arguments and keeps game-specific startup inside this module. The tradeoff
is a persistent change to the game bundle. Unity reads it on every launch,
including while MGT is closed. Resource signature verification can be
affected. Steam repair or an update may require repeating preparation.
No additional loader, LLDB or Python is required at runtime.

[Preparation](../worker/Live/DaveUnityPlugin.swift) accepts only known
settings hashes and library bytes. It archives the original settings and
the current library under the module's data directory, rechecks the game is
stopped and compares the on-disk input before each atomic replacement. An
interrupted setup with recognized files is repairable. A foreign file or a
missing required backup blocks replacement. Never use Steam verification
as a substitute for validating a new build.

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
   optional getter or setter must leave the affected control unavailable.
   For other scenes, identify the owning service, profile and equipment.
   Reject stale inputs even when the new owner exposes the same property.
4. Trace a new edit through DaveMetric, the Unity getter and setter, DavePacket,
   DaveValue, both locales, the catalog and the Host fixture. Read the game
   value after each write. Distinguish that observation from a demonstrated
   gameplay effect. Prefer the game's own lock over periodic refills.
5. Verify the declaring type and complete signature of each required member.
   Use the enclosing class for nested types. For a generic return value, check
   its concrete type and argument list. Include method lookup in the fixture
   before exercising the effect. A pre-bound callback alone misses both
   failure modes. Check the supported mask before interpreting any active bit.
6. Exercise the real Swift worker and Host against the ARM64 fixture. Include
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
