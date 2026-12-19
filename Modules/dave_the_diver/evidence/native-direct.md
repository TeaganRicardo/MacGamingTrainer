# DAVE THE DIVER · ARM64 Direct

## Current boundary

The standalone app recognizes a native Steam process and verifies the executable,
GameAssembly, UnityPlayer and IL2CPP metadata against the [module](../module.json)
and its selected evidence. A verified build can still have no live session.
Only a responding, compatible game-side mailbox enables the Host connection
policy. Stock DAVE THE DIVER currently reaches **ARM64 verified · Direct
unavailable**. Save management and diagnostics stay available.

The missing part is the Unity game adapter. It must supply scene-safe,
main-thread reads and writes for [DaveRuntime](../native/DaveRuntime.h), start
the resident consumer and drive its update during gameplay and pause. Only
the cooperative test process currently supplies those callbacks. This branch
does not install a loader, start a debugger, modify a game binary or enable
a cold connection to a stock game.

## What carries over from Hades II

| Responsibility | Dave behavior |
| --- | --- |
| Host | Same process monitor, target ownership, typed command admission, connect/disconnect actions and shared toggle rows. A fresh game lifetime clears observations. User refresh and returning to the app refresh the scene. No idle status polling. |
| Swift worker | Core BackendTargetProbe identifies a unique matching executable and rechecks its process lifetime. PROC_PIDARCHINFO checks the running slice of the universal executable. |
| Direct | Core MailboxEndpoint verifies the peer and game/helper UUIDs. CommandMailbox owns the slot, sequence, response and acknowledgment. The native consumer uses the same MailboxConsumer and MailboxRendezvous headers. |
| Recovery | RuntimeTargetSession and RuntimeRecoveryJournal reserve a mutation before sending. A lost result blocks further writes for that game lifetime, including after the worker restarts. Nothing is replayed. |
| Game-specific work | Hades II's Lua scene and action implementation cannot supply Unity game objects. Dave uses a fixed set of actions with observed, scene-scoped state. It has no offline toggle intent or automatic restoration of prior locks. |

## Control semantics

The [FLiNG trainer](https://flingtrainer.com/trainer/dave-the-diver-trainer/),
[CT feature listing](https://vgtimes.com/games/dave-the-diver/files/82648-table-for-cheat-engine-upd-23-04-2025.html)
and [Super Dave diving module](https://github.com/devopsdinosaur/dave-the-diver-mods/blob/7ed1a8c68f98003dc41137185749371027602ce6/super_dave/Diving.cs)
informed feature selection. These references establish no Mac compatibility.

| Control | Behavior tested against synthetic frames | Still needs a real dive |
| --- | --- | --- |
| Oxygen | Refill a positive gauge up to the current capacity. Losing the diver or reaching zero releases the lock. | Verify normal breathing, hit costs, bonus capacity, scripted damage and death separately. |
| Ammo | Preserve the observed round count as a floor. Never reduce pickups or refill a new weapon. | Verify loaded weapon identity, magazine upgrades, special weapons and HUD synchronization. |
| Speed | Mutually exclusive 0.5× and 1.5×. Respect a pause or external rate change. Restore only a rate the session still owns. | Verify pause, cutscenes, QTE timing, restaurant transitions and audio. |

A dive or weapon identity must change on replacement even if a game object
is reused. Refills already applied remain in the gauge when a lock is disabled.
Weight, damage immunity, drone charges, equipment cooldowns, restaurant
time and currencies have no verified readback in this build. They have no
commands or active indicators.

## Verification

Run the scoped checks from the repository root.

```sh
python3 Modules/dave_the_diver/tools/verify_install.py
bash Tools/run_linux_checks.sh --scope dave_the_diver
bash Tools/run_macos_checks.sh --scope dave_the_diver
```

The macOS fixture compiles the production consumer for an ARM64 test
executable with its own UUID and evidence. Its main loop supplies synthetic
game values. The real Swift worker and Host exercise mailbox handshakes,
acknowledgments, disconnect, manual reconnect, scene replacement and a delayed
reply followed by a worker restart. No Steam account or game is required.

On this Mac an unmodified ARM64 copy of the reference build reached the title
screen. The worker returned verified identity and no live connection. Both
the Steam install and the copy reported missing DevQuickSaves resources in
deep signature verification. The reference hashes matched. This check
does not establish that the full bundle passed signature verification.
No game attachment, real dive, gameplay write or save restore was validated.
