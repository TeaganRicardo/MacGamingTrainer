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

## Expanded module verification

The final value protocol, slider, layout, search and shortcut changes were
verified at code level. The macOS fixture runs the Host, Swift worker and
native mailbox with synthetic game callbacks. It covers setup and rollback
on temporary files, all 28 edits, 12 toggles, guarded entry, weapon changes,
pause, external time changes, disconnect and loss of a write acknowledgment.
The fixture exercises a boat, a dive and a main restaurant service, including
a shortcut without focusing MGT and stale edits after replacing a profile,
tool or daily report. The portable contract checks worker behavior and
localized resources.

[DaveActivities.c](../../tests/fixtures/DaveActivities.c) runs the production
adapter against small in-memory objects. It checks the capacity offset and
threshold, camouflage signal, battery conversion, wallet, service deltas,
guest wait rates and catch stacks. Cases include an unchanged overload
threshold, a rejected inventory replacement, mismatched timestamps and a
second service or equipment owner. These checks do not load Unity. Class
resolution, game notifications and visible effects still need manual checks.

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
effects below have code-level evidence only.

| Owner | Observed inputs and edit behavior |
| --- | --- |
| Current save | Gold, Bei, chef flames, research points and trust use player properties. Followers belong to SNS. The adapter uses the declared value conversions. The game decides when to save. |
| Live dive | Oxygen and damage use separate game switches. Ammo, drones, traps and battery keep a positive floor. A different weapon or tool releases its lock. The selected battery uses a percentage of its own duration. |
| Loot box | A previous experiment changed only the weight offset and left capacity at 185. This version also sets base capacity, refreshes overload and checks both capacity and threshold. Ignore Weight temporarily sets 9,999 kg. The two price parameters still need a payout comparison. |
| Camouflage | Send the player camouflage signal with a sender and check its observed value. Release only that sender. A pre-existing disguise blocks activation. |
| New whole fish | Snapshot the initial stacks. Promote only a positive increase for a recognized whole fish, matching its transport type. Split or merge timestamps on detached copies before replacing entries. Skip ambiguous data. A capture and removal between samples can be missed. The QTE, bestiary and already collected fish stay unchanged. |
| Main restaurant during service | Wasabi uses the current rank limit and a delta. Stamina is a fraction of Dave’s maximum. Both support floors. Serving and charm are Dave’s base stats. Session likes and followers are independent edits. Staff tips and other sales change separate daily report totals by delta. They do not directly credit gold. |
| Main dining room | Pause individual wait rates for food and drink orders. Restore a rate when the wait ends or the switch goes off, unless the game has changed it. Branch and DLC services are outside this path. |
| Game clock | A pause or a script overriding time releases the slider. |

## Single-session manual checks

1. Quit the game and install or update the Unity plug-in from this build.
   Start the supported ARM64 game externally. Check discovery and enter a
   backed-up profile. Change gold and Bei by small amounts, reopen the shop
   and check both balances independently.
2. Dive and wait for entry protection to end. Edit capacity, turn Ignore
   Weight on and off, then compare the inventory and the actual overload
   behavior. Use a charged tool, switch tools and check the lock releases.
3. Check detection by ordinary aggressive fish with stealth on and off.
   Keep a low-grade whole fish, enable Perfect Catches, catch another of
   that species and compare the old and new counts at the dive results.
4. During main restaurant service, adjust wasabi, stamina, tips and other
   sales. Check food and drink waits before and after Disable All. Compare
   the report with the wallet at settlement. Check that disconnect releases
   switches and the next service starts with none enabled.

Completed catches and one-time edits may persist in later game saves. The
trainer does not edit save files through these controls. Damage multipliers,
freeze-fish effects, harpoon QTE automation and DLC controls remain outside
this build.
