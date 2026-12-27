# Steam v1.0.6.790.mac, build 27054572, Apple Silicon

The [source hashes](installed_source_hashes.json) and [registration recipe](unity_plugin.json)
identify the tested installation. These notes separate observations from the
earlier game trials and verification of the expanded standalone module.

## Observations from earlier ARM64 game trials

- The original Steam installation matched the source hashes. Deep signature
  verification already reported missing DevQuickSaves resources on the stock
  installation and a copy. A matching hash set makes no claim about the
  signature of the entire game bundle.
- With the game stopped, the earlier trainer prepared the installed game.
  Launching the installed app externally connected to the open trainer.
  Restarting MGT with the game running offered Direct and manual connection
  succeeded. Launching via MGT's Steam URL also connected. The Steam library
  Play button was not separately exercised.
- After delaying breath access until the diver and initial items were ready,
  a dive started alive and oxygen decreased normally. This observation does
  not establish a single cause for the earlier deaths on entry.
- After swimming, the oxygen switch held 478/480 without refilling to 480.
  The damage and ammo switches reported enabled. Speed changed from 0.5×
  to 1.5×. After Disable All, oxygen dropped to 476. After locking again at
  475, disconnecting, swimming and reconnecting, the observation was 472
  and the switches were off. A separate test of ammo consumption on a
  copy showed 8 → 7 → 8. No actual damaging encounter was established.
- A separate, temporary game-side experiment changed the readings below,
  sampled them again and restored the inputs. In-game swim speed calculation
  went from 2.3 to 2.875 at 1.25×. Pressure tolerance, actual invulnerability
  duration, breathing cadence and use of story-locked items remain unverified.

| Parameter | Original | Edited |
| --- | --- | --- |
| Oxygen / capacity | 477 / 480 | 372 / 502 |
| Rounds / magazine | 8 / 8 | 6 / 12 |
| Salvage drone calls / crab traps | 0 / 0 | 3 / 2 |
| Swimming multiplier | 1 | 1.25 |
| Dive depth parameter | 0 | 220 |
| Hit protection duration | 2 | 3 |
| Breath interval multiplier | 1 | 1.2 |

Game file restoration was checked by comparing the original Unity settings
byte for byte and checking that the module plug-in was absent. Normal game
autosaves and Steam cache changes were retained. No user save was restored.

## ARM64 Direct cold-connection verification (Issue #1914)

- **Code & macOS fixture verified (`test_dave_the_diver_model.py`)**:
  - Debug-signature preparation (`DavePreparation`): stopped-only backup + ad-hoc Hardened Runtime signing with `get-task-allow`, `disable-library-validation`, and `disable-executable-page-protection` without touching `globalgamemanagers` or installing `MGTDaveUnity.bundle`; idempotent prepare/restore; corrupt-backup refusal; foreign debug-signed refusal; backward-compatible detection, restore, and upgrade of legacy Unity plug-in installations.
  - Real `Arm64MachBootstrap` cold connection against a running ARM64 `CFRunLoopRun` fixture process (`MGTCommandMailboxDirectEntry` + `fixtureDirectStart`): stock-signed running process detected as `verified` without injection or file changes (diagnostics/offline saves preserved); debug-signed running process discovered without injecting, cold-connected on `connect`, oxygen lock/release/disconnect verified, warm reconnect verified without re-bootstrapping, unresolved recovery journal persists across worker restart and blocks `connect` with `outcome_unknown`, and a replacement process retires the prior block and cold-connects cleanly.
- **Real game**: see [the 2026-12-22 session](#real-game-session-2026-12-22).

## Real-game session, 2026-12-22

Two evenings, one morning dive and the farm were played on the debug-signed
Steam game (build 27054572). The Swift worker launched the game, connected
through Direct at the title screen and stayed connected across loading, the
restaurant, a day change and a dive. Disable All and disconnect left the game
running. No crash report was written. The original saves were restored after.

The farm, item edits and first evening ran on `de4e5320`. Money Gain had no
effect there. `fc457301` fixed it and ran the second evening, the dive, the
values, Ignore Tank Density and the App window.

| Control | Observed |
| --- | --- |
| Money Gain 200% | One fish sold for 3 gave 6. An evening with 10,831 revenue paid 21,662. Running costs were not scaled. |
| Item Gain | 300%: farm harvests 14 → +42 and 7 → +21, one ore → 3. 250%: rice +13, which fits a harvest of 5 rounded up. 100×: one fish or ore → 100, with the same count in the banner. The dive's 206 fish and 203 ore reached storage unmultiplied. Harvest windows show the base count. |
| Keep Materials | A dish took nothing with the switch on and its normal ingredients with it off. |
| Perfect Service | Both evenings closed at 5.0. |
| Items | Counts matched the save, apart from five entries the save holds as -1. One edit each in ingredients, inventory and sea people items (seed 11110008) changed only that item and was restored. |
| Farm | Ripen changed 37 crops and then none. Breed added fish. With Ignore Tank Density a full farm kept accepting fish (336, then 339). Water found no dry crop. |
| Ignore Weight | At 163.6 of 155 kg the game's overload icon appeared with the switch off and disappeared with it on. The HUD keeps showing 155. |
| Dive switches | Oxygen, damage, ammo, drones, traps, weight, stealth, Perfect Catches, Freeze Fish and harpoon QTE became active by themselves. Oxygen held at 424, fish stopped, and knife catches had three stars. |
| Values | Gold, Bei, chef flames, followers and research read back each edit. An edit from an earlier scene was refused. |

The diagnostic App connected to the same game. Its item count matched storage,
and Money Gain, Ignore Tank Density, Breed and Disable All worked from its window.

Not observed: editing either jungle store, watering a dry crop, Item Gain on fish-farm deliveries, any
sea people village or jungle reward, Auto-Complete Harpoon QTEs, the effect of
the damage, ammo, drone, trap, battery and tool switches, numeric locks, typing
a number in the App window, and global shortcuts. The fixtures do not compile
the economy detours, so only a real game run exercises their arguments and call
sites. Two refusals were added after this session and have fixture evidence
only: Ripen Crops on a farm it cannot read, and an item edit from an earlier scene.

## Worker crash during a command, 2026-12-23

The unified App built from `304d2b66` launched the game on macOS 27.3 (`26C62`)
and connected at the title screen. On the boat, a script outside the trainer let
the game finish a command, then killed the worker with `SIGKILL` before it read
the result. To do so it paused the game for about 55 ms. What the game showed was
read from screenshots.

| Check | Observed |
| --- | --- |
| Keep Materials on | Reported active by the game. Its effect was not checked. |
| Worker killed during `set_feature` (Ignore Tank Density) | The outcome was proven from the game's kept receipt. That request was not sent again. The trainer reconnected by itself in about 2 s and applied the stored switches, so both being active does not show by itself that the crashed command took effect. |
| Worker killed during `set_lock` (gold) | Proven and reconnected the same way. The lock was not on afterwards: a new connection releases locks, and only switches, speed and rates are stored. |
| Gold | 163,622 in the App and the game before, and in the App after both crashes. |
| Disable All | Every switch went off, and the stored switches and speed were back to their defaults. |

Loading for more than 2 s ended the connection in this run. The local logs show
the same after a 2 s read on 2026-12-21 and 2026-12-22.
[#2100](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2100) fixed it.
With the App from `d1ccaf2c`, a commit of that PR, a scene read took the full 2 s
about 10 s after launch, the connection stayed up and the owned items were read
next. That this read was withdrawn is inferred from the 2 s. The PR's last commit
then changed how a refused edit is put back and was not run in the game.

Not covered: a crash before the game finishes the command, a crash during any
other command or during a dive, and, in the real game, an edit or a repeated item
read during a loading stall (fixture only).

## Dave session, 2026-12-26

The player used the earlier bundled App at `b3b66c4a`. All 111 requests
had successful replies. Of six recorded dive states, all six reported
Ignore Weight and Perfect Catches active, one reported Unlimited Battery,
and none reported Unlimited Tool Uses or a tool count. Unity logged three
`SensorBomb` loads from `InstallDeviceHandler`. The player reported a spent
mine and a two-star crab trap catch. The logs have no grade readback.
Keep Materials was active in all three restaurant observations after it
was selected. The player reported conserved ingredients during upgrading
and menu preparation, but decreasing portions after listing.

The following changes have **offline evidence only** on this build.
The installed ARM64 gameplay words matched the rule inputs. The adapter
fixture checks ownership, readback, mismatch handling and restoration.
The scene, worker and SwiftUI fixtures use simulated play.

- `LootBox.CheckOverloadedState` and `RefreshOverweight` take the ordinary
  under-limit paths. A separate capacity edit or lock still works. Releasing
  the rule refreshes overload for the same diver.
- Unlimited Tools uses one action (`infiniteItems`) for battery drain and
  six instant-use handlers, including the sensor mine. A stocked tool
  or charged battery enables the rule. Empty and unsupported slots wait.
  One use stays one. Remote triggers with installed-device counts are
  outside this change. Settings v6 combines both previous choices for the
  same trainer lifetime. A custom tools shortcut takes precedence over a
  custom battery shortcut. Packet 0xdc rejects the former battery bit's
  old interpretation before using that bit for the menu rule.
- `SushiBarMenuManager.Order` preserves a main-restaurant fixed portion
  after admission. Automatic dishes and branch orders retain their normal
  debit and refill decision. Ingredient costs still have their own toggle.
- `CrabTrapObject.CollectCrab` selects three stars before grouping the
  newly rolled catches. The species roll and existing inventory are unchanged.

Check these four effects with a fresh game process. No game pack migration
or post-change live play is claimed here.

## Expanded module verification

The earlier 28-value, 12-switch version had code-level checks of the slider,
layout, search and shortcut changes. The macOS fixture runs the Host, Swift
worker and native mailbox with synthetic game callbacks. It covers setup and
rollback on temporary files, guarded entry, weapon changes,
pause, external time changes, disconnect and loss of a write acknowledgment.
The fixture exercises a boat, a dive and a main restaurant service, including
a shortcut without focusing MGT and stale edits after replacing a profile,
tool or daily report. The portable contract checks worker behavior and
localized resources.

[DaveActivities.c](../../tests/fixtures/DaveActivities.c) runs the production
adapter against small in-memory objects. It checks the capacity offset and
threshold, camouflage signal, battery conversion, wallet, service deltas,
guest wait rates and the gameplay rules. Cases include an unchanged
overload threshold, refusal of an unexpected rule value, partial activation
and a second service or equipment owner. These checks do not load Unity. Class
resolution against Unity, game notifications and visible effects still need
manual checks.

### Fishing and launch-state regression checks

R2 requested Perfect Catches and Freeze Fish during a dive. Neither appeared
in the supported mask. The installed metadata gives the following contracts.

| Control | Required binding | Check |
| --- | --- | --- |
| Perfect Catches | Primary fish and carving drops, drone record | Check the loaded ARM64 game library and the original calculations before activation. |
| Freeze Fish | `SABaseFishSystem.get_OverlappedFlags()` returns `OverlappedFlag<FlagState>` | Call `GetCount(FlagState)` for `DisableMove`. A parameterless collection count cannot confirm this change. |
| Restaurant | `SushiBarContext.OperationData` and `SushiBarContext.WasabiGratersData` | Resolve both inside the context before reading the service and wasabi count. |

[DaveFishing.h](../../tests/fixtures/DaveFishing.h) covers the freeze and restaurant bindings with
synthetic metadata. The checks include repeated updates, a hooked fish and a
second movement stop added by the game. [The settings fixture](../../tests/test_dave_the_diver_settings.py)
checks legacy settings, worker restart, a new trainer launch, unknown future
versions and the boundary between fishing counters and numeric values.

The R3 session first reported a connection and later reported a disconnect
on a successful status request. It supplied no dive readback. That evidence
does not identify a failing control. R4 logs the stage of a lost status and
starts a new trainer launch with neutral settings. R4 reported the current frozen count and
two cumulative inventory correction counters. A switch can be active while no fish qualify.

### R5 gameplay and release checks

The R4 dive first reported 18 frozen fish, then reported zero while Freeze
Fish was still on. The user saw some fish remain stationary after switching
it off. The active object list cannot distinguish a hidden fish from a
destroyed one. The current adapter resolves every previously held instance
by Unity ID. It checks the flag collection identity, releases one movement
stop, and refreshes the current swim path only for an eligible free swimmer.
An off-screen guest's wait rate has the same independent release path.

The user also saw a two-star harpoon popup and a later three-star inventory
entry. R4 promoted 17 fish by the end of that dive. Its observations did
not identify the first fish. During a later entry Perfect Catches was
requested before the item list was available. The supported game's
`FishAISystem.OnLoseFromProjectile` reads the low bonus once before
`AddDropItem_Impl` passes it to both the loot box and the popup. R5 uses
the net bonus at that point and verifies it before reporting active.
It leaves the shared no-bonus value alone because materials use it too.

Packet 0xd8 adds two observations. `directThreeStar` counts recognized new
whole fish first seen at three stars, including natural perfect catches.
`promoted` counts confirmed cargo corrections. `skipped` counts ambiguous
increments. A missing list starts a new baseline. `removedStops` counts
verified decrements since the last activation in this dive. It can remain
positive after switching off and cannot prove a fish has moved on screen.

[The protection fixture](../../tests/fixtures/DaveGuards.h) covers the
player's two caller sets and an overlapping game reason. [The clock
fixture](../../tests/fixtures/DaveClock.h) checks the named time controller
during a pause, a scripted multiplier, expiry renewal and ownership loss.
It also covers edits and resets while a story lock owns the clock. The
worker receives no speed until the latest edit takes effect. Reset defers
removal until the lock clears and skips a replacement controller.
The new gameplay checks use in-memory objects and static game metadata.
The R5 popup, visible movement and effective speed still need game testing.

### Pickup and cooking rules after R7

The R6 session on 2026-12-20 recorded three whole fish first observed at
three stars and three inventory promotions. Those observations do not
identify a weapon or the grade shown on screen. During service Stamina
and Patient Customers were active. Wasabi remained requested but unavailable
even after toggling it off and on. The session did not log its count.

[DaveCatch.h](../../native/DaveCatch.h) checks the loaded ARM64 GameAssembly
UUID and original calculations for this build. The worker separately checks
the installed files. Switches apply only to this process, on the Unity main
queue. Each switch owns its changes until release. A mismatch blocks that
switch. No game bundle or save file is patched.

- FishAISystem and CarvingLootBody use the game's perfect net bonus for
  the primary drop before the inventory and popup paths separate. This
  covers ordinary dead-fish pickup, harpooning, netting and carving through
  those methods. It applies to the primary drop, without a per-item filter.
  The caller retains the original bonus for extra drops. The drone's
  separate card and queued display receive the perfect grade after that roll.
  Crab traps use their own final grade rule described above. Dedicated boss
  rewards and separate DLC acquisition code remain outside this coverage.
- The count limit uses `CookStar.MaxWasibiCount`. `WasabiAmount` is one
  grind. The two cooking calls debit zero in the main kitchen and one
  in the branch. The earlier implementation filled an empty main grater
  once on activation after the tutorial. #2272 removes that fill: a zero
  count is a valid reading even while the debit guard is active, and game
  eligibility and manual grinding are unchanged. This change has fixture
  coverage, not a new in-game acceptance result.
- Packet 0xd9 removes the three inventory counters. The service log
  distinguishes missing, empty and positive readings. The timer still
  services the mailbox, scene lifetime and unrelated controls. Neither
  rule scans cargo or periodically rewrites a supply.

In the 2026-12-20 13:39 UTC session (3bee7134), Perfect Catches stayed
requested during the dive but never appeared in the available or active
sets, including after toggling it at 13:52:39. The original fixture supplied
rule addresses directly. The real lookup checked `__TEXT,__text`, while
all seven calculations live in `__TEXT,il2cpp`. Both switches shared this
lookup. Replaying it on a read-only mapping of the installed ARM64 image
found zero matches before the fix and seven afterwards. The macOS fixture
now checks both a truncated section and the supported two-section layout.
Actual in-process activation, visible popups and kitchen behavior still
require game testing. Start with a fresh game process when changing helpers.

### Native supply debit guards (#2272)

The archived symbol table, IL2CPP index and ARM64 call graph identify the
same build (`GameAssembly.dylib` SHA-256 in [source hashes](installed_source_hashes.json),
ARM64 UUID `4A8F685D-78ED-3F9F-9D02-CA6F9823A2AC`). The index contains
16-byte method prologues, not full method bodies. The review independently
matched the following target ranges, fields and direct calls; the instruction
words in [DaveCatch.h](../../native/DaveCatch.h) are the candidate's expected
preimages, not independently read bytes from the archived binary.

| Rule | ARM64 offsets and corroborating evidence |
| --- | --- |
| Ammo | `0x1bd82a0` inside `GunWeaponHandler.DecreaseBullet` (`0x1bd825c`–`0x1bd8418`); `FireWeapon` calls it at `0x1bd93d8`. `m_CurrentAmmo` is `0x7c`; later calls include `IsPlayersHandler`, slot refresh and `ActionSwitchUI.SetBulletCount`. Expected `0x51000508` (`sub w8,w8,#1`) becomes `nop`, not a skip of the entire method. |
| Drones | `0x1e6e0c0`, `0x1e6ec5c`, `0x1e97048`, `0x216f480` are inside success closures owned by `NetGear`, `NetGearForTutorial`, `StickyNet` and `AttachBalloonCommand_SO`, respectively. Each captures `player: BaseCharacter` at `0x18`; `PlayerCharacter.AvailableLiftDroneCount` is at `0x278`, confirmed by getter/setter prologues. Expected `0x51000529` (`sub w9,w9,#1`) becomes `nop`. |
| Traps | `0x1d87844` in `CrabTrapZone` success closure (`0x1d87744`–`0x1d87868`), captures `player` at `0x18` and calls the native `SetUpCrabTrap` async builder. `AvailableCrabTrapCount` is at `0x27c`, confirmed by getter/setter prologues. The same `sub w9,w9,#1` preimage becomes `nop`. |
| Stamina | `0x1025d04`–`0x1025d18` inside `DaveMoveValue.Update` (`0x1025ba8`–`0x1025e00`). `stamina` is at `0x40`, `DaveMoveData.staminaMax` at `0x24`. The replacement's `fmaxnm`, `fminnm`, then `fmaxnm` implement a floor at the old value and the existing maximum/zero bounds for finite values if the preceding dataflow is as expected; `DaveMoveStaminaUI.OnStamina` remains downstream at `0x1025db8`. Direct callers include `StaffDave.Update`, `JungleSushiBarStaffDave.UpdateMovement` and `DaveMoveValue.Init`. |

The live adapter still requires the exact loaded UUID, `__TEXT,il2cpp` range,
and every expected original/owned word for the selected switch. A mismatch
withdraws availability; a partial install rolls back only owned changes.
These checks protect against an incorrect preimage, not incorrect semantics
or a different receiver inside a matching method. The raw supported binary
was not available for independent body disassembly in this review. In
particular, player-only ammo ownership, inlined drone/trap receiver and
late callback ownership, and the shared stamina method's initialization and
main restaurant/DLC boundaries still require supported-image and game
qualification. No additional debit path or DLC support is claimed.

Native [scene](../../tests/fixtures/DaveScenes.c) and
[activity](../../tests/fixtures/DaveActivities.c) fixtures passed on Linux:
115 normal C receipts, enabled zero balances, positive readings when a
rule is unavailable, ordinary gains/explicit edits, and release when the
only equipped-weapon rule loses its owner. The activity fixture exercises
patch-group install/release with simulated preimage words. A separate
portable check of the actual mounted `DaveGame.c` callbacks through the
native control policy produced nine receipts, including the initial zero
but available drone/trap readings and debit/release behavior. These are
source and fixture results, not execution of the loaded game instructions,
new macOS runtime acceptance, or E4 evidence.

### Scene changes

The [scene fixture](../../tests/fixtures/DaveScenes.c) supplies in-memory
frames for the boat, protected water entry, an active dive, a replacement
player, restaurant service, loading and another dive. The [settings
test](../../tests/test_dave_the_diver_settings.py) decodes the resulting
receipts with the Swift snapshot decoder. An armed switch can resume on
the first eligible update. #2272 separates guarded supply debits from
balances, including zero-count reads. An explicit battery recharge still
requires a matching read before its tool switch activates. Previous
balances and report locks must stay with their original owner. A failed
release stops the transition.

The mounted journey of the former built-in page (`DaveWorkbench.swift`,
removed with #2077) held a read in flight, kept the current draft through a
same-scene update, then checked that loading clears the old draft. It
exercised zero versus missing gold, waiting versus active oxygen, restaurant
controls, a second dive and stopping reads on disconnect and quit. The
[pack page journey](../../tests/fixtures/DavePackHost.swift) keeps a typed
value through a new reading of the same save and drops it together with its
reading, tool or save. The worker rejects stale numeric edits and locks
before dispatch. Scene reads do not scan saves.
The confirmed-snapshot model (#2183) refreshes on connection, eligible MGT
activation, manual refresh and command replies, not on periodic scene or
startup queries. Game-side maintenance still runs while MGT is in the
background. A displayed reading remains the last confirmed snapshot until
the next eligible observation; a scene change alone no longer pushes new
numbers to MGT.

For game acceptance, arm oxygen on the boat and travel without bringing
the trainer to the foreground. Check the first available dive, open the
restaurant, then return to the water. Compare the actual gauge and supply
counts with the observed state. The offline checks cannot establish the
timing of Unity updates or the visible game effects.

### Workbench checks

The [workbench fixture](../../tests/test_dave_the_diver_workbench.py) uses
the production SwiftUI sections, a command recorder and synthetic readings.
At the 760-point minimum with both languages, it checks all 29 numeric
inputs, row alignment, the 26 numeric-card locks, search navigation and
the diagnostics results. Seven locks share their feature row's action.
Tool charge and uses share a single padlock on the applicable card.
The other 19 locks hold exact numeric targets. Idle locks are neutral
gray, requested locks awaiting their live effect are orange, and
confirmed active locks use product purple.

[Percentage fields](../../workbench.json)
keep their existing command units. Speed, damage, swimming, breathing and
both price coefficients encode 150% as 1.5. Stamina encodes 50% as 0.5
and battery encodes 50% as 50. Both admit zero with their switch off.
Clearing Game Speed restores 100%. An absent live reading stays blank.
The fixture checks the recorded edits, successful speed replies, invalid
and stale input, and rapid shortcut changes. Effective game properties
still require manual confirmation.

The sidebar test measures the production SwiftUI card with the official
uppercase name, icon and status dot. Before the spacing change the card took
60 points at the standard width and 58 with extra space. The test now
requires the same height at both widths. The launch tests distinguish a
stock installation, a detected game with no live session and an external
compatible session. The last case must connect without a manual test action.

This is not a full real-game run of the final artifact. In particular, the
system-wide key chord did not produce a visible effect in the earlier
automated UI trial. Check physical shortcuts and the final sidebar layout
separately if doing manual acceptance.

## Feature selection

The [FLiNG trainer](https://flingtrainer.com/trainer/dave-the-diver-trainer/),
[WeMod feature list](https://community.wemod.com/t/dave-the-diver-cheats-and-trainer-for-steam/235998),
[public CT listing](https://vgtimes.com/games/dave-the-diver/files/82648-table-for-cheat-engine-upd-23-04-2025.html)
and [Super Dave diving mod](https://github.com/devopsdinosaur/dave-the-diver-mods/blob/7ed1a8c68f98003dc41137185749371027602ce6/super_dave/Diving.cs)
were used to compare features. Only public listings were used for the CT
comparison. No Windows table or third-party loader ships with this build.

The [trainer listing in Chinese](https://dl.3dmgame.com/patch/404757.html)
separates catch quality from harpoon QTEs. The [restaurant mod](https://github.com/devopsdinosaur/dave-the-diver-mods/blob/7ed1a8c68f98003dc41137185749371027602ce6/super_dave/SuperDavePlugin.cs#L131-L204)
and [console mod](https://github.com/starpoem17/DaveTheDiver_Console/blob/c8a99f9bf31fd36e2f1a8b8465f7cff2c0519ca0/ConsolePlugin.cs#L393-L510)
helped identify waiting states, wasabi and wallet properties. The adapter
resolves the installed ARM64 build’s own method and field types. All new
effects below have code-level evidence unless the
[2026-12-22 session](#real-game-session-2026-12-22) lists them.

| Owner | Observed inputs and edit behavior |
| --- | --- |
| Current save | Use the zone gold display when present. A mismatch with the wallet makes gold read-only. Bei, chef flames, research points and trust use player properties. Followers belong to SNS. The game decides when to save. |
| Live dive | Oxygen and damage register separate player protection reasons. Removing one keeps other game reasons intact. Ammo, drones and traps keep a positive floor. Unlimited Tools suppresses the cost on use. Each battery uses a percentage of its own duration. |
| Combat | The attack multiplier applies to the player's weapon categories. A harpoon fight can finish through its own QTE handler. Scripted losses stay unchanged. Freeze Fish excludes bosses, special fish and hooked fish. |
| Loot box | Ignore Weight preserves load and capacity. Manual capacity edits set the base and offset, refresh overload and verify the resulting capacity and threshold. The two price parameters still need a payout comparison. |
| Camouflage | Send the player camouflage signal with a sender and check its observed value. Release only that sender. A pre-existing disguise blocks activation. |
| Fish drops | Apply the net bonus to primary fish drops before the game creates slots and popup records. Give newly collected crab trap catches three stars. Leave old inventory, transfers and extra rolls alone. |
| Main restaurant during service | Keep Menu Portions preserves fixed portions on each accepted order. Wasabi edits use a delta within the rank limit. The switch changes cooking consumption. Stamina uses a floor expressed as a fraction of Dave’s maximum. Serving and charm are Dave’s base stats. Session likes and followers are independent edits. Staff tips and other sales change separate daily report totals by delta. They do not directly credit gold. |
| Main dining room | Pause individual wait rates for food and drink orders. Restore a rate when the wait ends or the switch goes off, unless the game has changed it. Branch and DLC services are outside this path. |
| Game clock | TimeManager combines the owned Cheat controller with QTE and story rates. A game lock defers edits. Only the owned controller is renewed or removed. |

## Single-session manual checks

1. Quit the game and prepare the debug signature. Start the supported ARM64
   game externally. Check discovery and enter a
   backed-up profile. Change gold and Bei by small amounts, reopen the shop
   and check both balances independently.
2. Dive and wait for entry protection to end. Edit capacity, turn Ignore
   Weight on and off, then compare the inventory and the actual overload
   behavior above the original limit. Check that the capacity remains
   unchanged unless edited. Switch from a battery tool to a sensor mine
   with one use left. Place two mines, then turn the switch off and
   use the last one. Check the original battery charge on switching back.
3. Check detection by ordinary aggressive fish with stealth on and off.
   Arm Perfect Catches before diving. Compare the first harpoon popup,
   knife kills, repeated catches, nets, both carving paths, drone pickup,
   inventory, cards and dive results. Collect a new crab trap catch and
   compare its grade on the card and in inventory. Compare extra drops
   and old inventory. Turn the switch off and check the next catch.
   Freeze ordinary fish, move out of view, then disable the switch and
   return. Check free swimming and independent net, sleep and hook states.
   Compare weapon damage at 1× and 2×.
   Test an ordinary harpoon fight separately from a scripted loss.
4. During main restaurant service, adjust wasabi, stamina, tips and other
   sales. Test a full, partly used and empty grater, manual grinding and
   staff cooking. Check that the branch still consumes wasabi. List a
   single fixed portion and an automatic dish. Check ingredient costs and
   portions independently, then disable Keep Menu Portions and sell the
   last portion. Check normal automatic refill, queue and branch sales.
   Check food and drink waits before and after Disable All. Compare
   the report with the wallet at settlement. Check that disconnect releases
   the live effects. Quit the trainer and confirm a fresh launch is neutral.

Completed catches and one-time edits may persist in later game saves. The
trainer does not edit save files through these controls. The held-item
editor, the gains and Keep Materials reach some sea people village and jungle
items. Other DLC controls remain outside this build.
